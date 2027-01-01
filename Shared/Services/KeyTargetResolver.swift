import Foundation
import CoreGraphics

/// Probabilistic dynamic key-target resolver for high-speed thumb typing (60–100+ WPM).
///
/// Credits (see `THIRD_PARTY_NOTICES.md`):
/// - **AOSP LatinIME** `KeyDetector` / `PointerTracker` (Apache License 2.0) —
///   spatial proximity tolerance & multi-touch rollover architecture
/// - **Gunawardana, Paek & Meek** (*Usability Guided Key-Target Resizing for Soft Keyboards*,
///   ACM CHI 2010 / Microsoft Research) — Bayesian combination of spatial touch likelihood
///   and next-letter language model probability
///
/// Safety invariant: Dead-center taps **always** select the exact key the user aimed at.
/// Language priors only tip ambiguous taps landing near a key border toward valid next letters.
public enum KeyTargetResolver {
    /// Resolves the most probable letter key index in `rects` for a touch `point` given the active word `prefix`.
    /// Non-letter keys (Space, Backspace, Shift, Return, `,`, `.`, etc.) strictly use geometric hitboxes.
    public static func resolveKeyIndex(
        at point: CGPoint,
        hitRects: [CGRect],
        centers: [CGPoint],
        letterIndices: [Int], // -1 for non-letter, 0...25 for 'a'...'z'
        keyWidth: CGFloat,
        nextLetterPriors: @autoclosure () -> [Float]?
    ) -> Int? {
        guard !hitRects.isEmpty,
              hitRects.count == centers.count,
              hitRects.count == letterIndices.count else {
            return nil
        }

        // 1. Find geometric gapless cell hit first.
        var geometricIdx = 0
        var foundExact = false
        for i in 0..<hitRects.count where hitRects[i].contains(point) {
            geometricIdx = i
            foundExact = true
            break
        }
        if !foundExact {
            var bestD2 = CGFloat.greatestFiniteMagnitude
            for i in 0..<hitRects.count {
                let r = hitRects[i]
                let dx = max(r.minX - point.x, 0, point.x - r.maxX)
                let dy = max(r.minY - point.y, 0, point.y - r.maxY)
                let d2 = dx * dx + dy * dy
                if d2 < bestD2 {
                    bestD2 = d2
                    geometricIdx = i
                }
            }
        }

        // Non-letter keys always stay strictly geometric.
        guard letterIndices[geometricIdx] >= 0, keyWidth > 12 else { return geometricIdx }

        // 2. If the touch landed solidly inside the central 64% of the keycap, trust geometry 100%.
        //    Outer 18% border bands resize dynamically using next-letter language probabilities
        //    (CHI 2010 Gunawardana, Paek & Meek) so fast thumb drift still lands on the intended key.
        let cell = hitRects[geometricIdx]
        if cell.insetBy(dx: keyWidth * 0.18, dy: cell.height * 0.18).contains(point) {
            return geometricIdx
        }
        // Computing priors scans the compact CSR bucket, only called for ambiguous border taps.
        guard let priors = nextLetterPriors(), priors.count == 26 else { return geometricIdx }

        // 3. Ambiguous border tap: elliptical bivariate Gaussian touch model (wider horizontally
        //    to match natural thumb landing error, tighter vertically across rows) combined with
        //    log next-letter probability from the 25,000-word SymSpell dictionary.
        let sigmaX = max(11.0, Float(keyWidth) * 0.48)
        let sigmaY = max(10.0, Float(cell.height) * 0.40)
        let inv2SigmaX2 = 1.0 / (2.0 * sigmaX * sigmaX)
        let inv2SigmaY2 = 1.0 / (2.0 * sigmaY * sigmaY)
        let maxSearchDistSq = (keyWidth * 1.25) * (keyWidth * 1.25)
        let priorWeight: Float = 0.40

        var bestIdx = geometricIdx
        var bestScore: Float = -.greatestFiniteMagnitude

        for i in 0..<hitRects.count {
            let letter = letterIndices[i]
            guard letter >= 0 && letter < 26 else { continue }
            let c = centers[i]
            let dx = point.x - c.x
            let dy = point.y - c.y
            let d2 = dx * dx + dy * dy
            guard abs(dy) <= cell.height * 0.90, d2 <= maxSearchDistSq else { continue }

            let fx = Float(dx)
            let fy = Float(dy)
            let spatialLog = -(fx * fx * inv2SigmaX2 + fy * fy * inv2SigmaY2)
            let langLog = log(max(0.015, priors[letter])) * priorWeight
            let posterior = spatialLog + langLog

            if posterior > bestScore {
                bestScore = posterior
                bestIdx = i
            }
        }

        return bestIdx
    }
}
