import Foundation
import CoreGraphics

/// Context-aware noisy-channel autocorrect engine combining:
/// 1. **Apple `UITextChecker`** (zero-MB native 100k+ English dictionary, morphology & proper nouns)
/// 2. **SymSpell 150k English Bigrams** (`BigramLanguageModel`, MIT, Wolf Garbe) — `P(word | prevWord)`
/// 3. **AOSP LatinIME Gaussian Spatial Proximity** — `P(touches | candidate)` using real tap coordinates
/// 4. Fast fallback & candidate generation via `AutocorrectEngine.shared` (SymSpell Symmetric Delete)
///
/// Scoring model:
/// `Score(c) = P_prior(c) + w_bigram * P_bigram(prevWord, c) + w_touch * logP_touch(c) - w_edit * editCost(typed, c)`
public final class ContextAutocorrectEngine: Sendable {
    public static let shared = ContextAutocorrectEngine()

    public struct TouchTap: Sendable {
        public let char: Character
        public let point: CGPoint

        public init(char: Character, point: CGPoint) {
            self.char = char
            self.point = point
        }
    }

    private init() {}

    /// Evaluates the best context-aware autocorrection for `word`.
    /// - Parameters:
    ///   - word: Raw typed word token.
    ///   - previousWord: Word immediately preceding `word` (used for bigram context scoring).
    ///   - intensity: User-selected autocorrect intensity (`.off`, `.light`, `.balanced`, `.aggressive`).
    ///   - touches: Optional exact tap locations corresponding 1:1 with `word` characters (for LatinIME spatial scoring).
    ///   - keyCenters: Live letter key centers (same coordinate space as `touches`).
    ///   - keyWidth: Average letter key width (used as Gaussian sigma scale).
    ///   - systemGuesses: Optional guesses from Apple's `UITextChecker` (injected by UIKit layer so CLI tests stay UIKit-free).
    ///   - isSystemValid: Optional predicate from `UITextChecker` confirming `word` is spelled correctly.
    public func correction(
        for word: String,
        previousWord: String? = nil,
        intensity: AutocorrectIntensity = .balanced,
        touches: [TouchTap] = [],
        keyCenters: [Character: CGPoint] = [:],
        keyWidth: CGFloat = 0,
        systemGuesses: [String] = [],
        isSystemValid: Bool? = nil
    ) -> String? {
        guard intensity != .off,
              word.count >= 1, word.count <= 40,
              !word.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        let safePreviousWord: String? = {
            guard let previousWord, previousWord.count <= 40,
                  !previousWord.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
            return previousWord
        }()
        let boundedGuesses = systemGuesses.prefix(12)

        // 1. Primary SymSpell + contraction + context-cue engine handles exact known rules & safety guards.
        let primary = AutocorrectEngine.shared.correction(
            for: word,
            intensity: intensity,
            previousWord: safePreviousWord,
            isProtected: { candidate in
                if let valid = isSystemValid, valid {
                    let lower = candidate.lowercased()
                    // Still allow well-known missing-apostrophe / context contractions (e.g. "ill", "dont").
                    if ["ill", "lets", "id", "dont", "cant", "wont", "im", "ive", "youre", "theyre", "were", "thats", "didnt", "isnt", "wasnt", "arent", "hasnt", "havent", "couldnt", "wouldnt", "shouldnt", "doesnt"].contains(lower) {
                        return false
                    }
                    return true
                }
                return false
            }
        )

        // Short-circuit obvious contractions/known exact typos when primary matched immediately.
        let lower = word.lowercased()
        let prevLower = safePreviousWord?.lowercased()
        let hasBigramContext = (prevLower?.isEmpty == false)

        // If the word is already confirmed valid by UITextChecker and primary found nothing, trust it.
        if isSystemValid == true && primary == nil {
            return nil
        }

        // 2. Build unified candidate pool (SymSpell primary + bounded Apple UITextChecker guesses).
        //    Never let fuzzy UITextChecker guesses rewrite 1–2 letter words (e.g. "is" -> "are").
        var candidates: [String] = []
        candidates.reserveCapacity(boundedGuesses.count + 2)
        if let primary { candidates.append(primary) }
        if word.count >= 3 && isSystemValid != true {
            for g in boundedGuesses {
                if !g.isEmpty, g.lowercased() != lower, !candidates.contains(where: { $0.caseInsensitiveCompare(g) == .orderedSame }) {
                    candidates.append(g)
                }
            }
        }

        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 && intensity == .light {
            return candidates[0]
        }

        // 3. Noisy-channel ranking: Bigram context + LatinIME Gaussian touch-likelihood + Edit penalty.
        let useSpatial = (touches.count == word.count && !keyCenters.isEmpty && keyWidth > 8)
        let sigma = Float(max(12.0, keyWidth * 0.56))
        let invTwoSigmaSq: Float = 1.0 / (2.0 * sigma * sigma)

        // Intensity-calibrated weights
        let bigramWeight: Float = {
            switch intensity {
            case .off: return 0
            case .light: return 1.1
            case .balanced: return 1.85
            case .aggressive: return 2.35
            }
        }()
        let spatialWeight: Float = (intensity == .light) ? 0.8 : 1.15

        // Compute typed word's baseline spatial score when available
        let typedSpatial: Float = useSpatial ? spatialScore(word: lower, touches: touches, keyCenters: keyCenters, invTwoSigmaSq: invTwoSigmaSq) : 0

        var bestCandidate: String?
        var bestScore: Float = -Float.greatestFiniteMagnitude

        for (idx, cand) in candidates.enumerated() {
            let candLower = cand.lowercased()
            var score: Float = 0

            // Base rank preference (primary SymSpell match & top UITextChecker guesses start ahead)
            if cand == primary {
                score += 1.25
            } else {
                score += max(0.0, 1.0 - Float(idx) * 0.18)
            }

            // 150k English Bigram context bonus P(cand | previousWord)
            if hasBigramContext, let prev = prevLower {
                let bg = BigramLanguageModel.shared.normalizedScore(previousWord: prev, word: candLower)
                if bg > 0 {
                    score += bigramWeight * bg
                }
            }

            // AOSP LatinIME Gaussian touch-likelihood delta P(touches | cand) - P(touches | typed)
            if useSpatial && candLower.count == lower.count {
                let candSpatial = spatialScore(word: candLower, touches: touches, keyCenters: keyCenters, invTwoSigmaSq: invTwoSigmaSq)
                let delta = candSpatial - typedSpatial
                // Clamp extreme outlier jumps from palm brushes or off-key hits
                score += spatialWeight * max(-3.0, min(3.0, delta))
            }

            // Mild length difference penalty (favor matching intended tap count unless bigram strongly agrees)
            let lenDiff = abs(candLower.count - lower.count)
            score -= Float(lenDiff) * 0.45

            // Reject weak guesses in Light/Balanced modes when word looks like an intentional name/slug
            let minThreshold: Float = {
                switch intensity {
                case .off: return Float.greatestFiniteMagnitude
                case .light: return 0.95
                case .balanced: return 0.35
                case .aggressive: return -0.15
                }
            }()

            if score >= minThreshold && score > bestScore {
                bestScore = score
                bestCandidate = cand
            }
        }

        guard let chosen = bestCandidate else { return nil }
        return Self.matchCapitalization(of: word, onto: chosen)
    }

    /// Computes normalized average Gaussian log-likelihood of exact taps matching `word`.
    @inline(__always)
    private func spatialScore(
        word: String,
        touches: [TouchTap],
        keyCenters: [Character: CGPoint],
        invTwoSigmaSq: Float
    ) -> Float {
        var total: Float = 0
        var count: Float = 0
        var idx = touches.startIndex
        for ch in word {
            guard idx < touches.endIndex, let center = keyCenters[ch] else {
                total -= 2.2
                count += 1
                idx = touches.index(after: idx)
                continue
            }
            let dx = Float(touches[idx].point.x - center.x)
            let dy = Float(touches[idx].point.y - center.y)
            total -= (dx * dx + dy * dy) * invTwoSigmaSq
            count += 1
            idx = touches.index(after: idx)
        }
        return count > 0 ? total / count : 0
    }

    private static func matchCapitalization(of typed: String, onto replacement: String) -> String {
        if typed.count > 1 && typed == typed.uppercased() && typed != typed.lowercased() {
            return replacement.uppercased()
        }
        if let first = typed.first, first.isUppercase, let rFirst = replacement.first, rFirst.isLowercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }
}
