import Foundation
import CoreGraphics
import simd

/// High-accuracy, 100% offline **Hybrid SHARK2 + Banded DTW + Direction Cosine** swipe typing decoder.
///
/// Architecture & credits (see `THIRD_PARTY_NOTICES.md`):
/// - **SHARK2** algorithm (*SHARK2: A Large Vocabulary Shorthand Writing System for Pen-based Computers*,
///   Per-Ola Kristensson & Shumin Zhai, ACM UIST 2004) — Shape Channel + Location Channel + Gaussian integration
/// - **OpenSwipe** (`https://github.com/cinnabar777/OpenSwipe`) — modified DTW + Euclidean (L2) hybrid scoring
/// - **drawSwipePredictor** (`https://github.com/ZimengXiong/drawSwipePredictor`) — DTW alignment with
///   directional/heading vector features and normalized trajectory matching
/// - **CleverKeys** (`https://github.com/tribixbite/CleverKeys`) — layout-agnostic geometric decoding reference
/// - **FlorisBoard** (`https://github.com/florisboard/florisboard`, Apache-2.0) — conceptual reference for
///   `StatisticalGlideTypingClassifier` pruning, endpoint weighting, and spatial normalization
/// - **SymSpell** (`https://github.com/wolfgarbe/SymSpell`, MIT) — top 16,500 real English frequency priors
///   from the already-bundled `Shared/Resources/symspell_en_25k.txt` (zero extra disk bloat!)
///
/// Two-stage pipeline engineered for Apple silicon & iOS keyboard extensions:
/// 1. **Stage 1 (SIMD4 SHARK2 filter)**: fast L1D-resident screening down to the top 48 candidates
/// 2. **Stage 2 (Banded Sakoe-Chiba DTW + Unit-Direction Cosine + Reverse Key Coverage)**:
///    absorbs curved corners, lingering, and thumb overshoots while separating opposite-direction words
///    and weighting by calibrated log-frequency priors (~0.25–0.40 ms/swipe across 16,500 words)
public final class SwipeTypingEngine: Sendable {
    public static let shared = SwipeTypingEngine()

    private static let sampleCount = 32
    private static let canonicalScale: Float = 100.0

    /// Endpoint-emphasized SHARK2 point weights (sums to 1.0).
    /// Start & end letters receive higher attention weight, mirroring user visual targeting.
    private static let pointWeights: [Float] = {
        let n = sampleCount
        var w = [Float](repeating: 1.0, count: n)
        // Smooth U-shaped emphasis on beginning & end of gesture.
        for i in 0..<n {
            let t = Float(i) / Float(n - 1) // 0...1
            let edge = max(0.0, 1.0 - min(t, 1.0 - t) * 5.0) // ramps near 0..0.2 and 0.8..1.0
            w[i] = 1.0 + edge * 1.45
        }
        let sum = w.reduce(0, +)
        return w.map { $0 / sum }
    }()

    private struct Entry: Sendable {
        let word: String
        let letterOffset: UInt32
        let letterLen: UInt8
        let first: UInt8
        let last: UInt8
        let freqPrior: Float       // normalized log-frequency prior (~0...1)
    }

    private let letterArena: [UInt8]   // contiguous 0...25 indices for all entries (zero per-word alloc)
    private let entriesByFirst: [[Entry]] // 26 buckets (a...z)

    /// Deduplicated lowercase-unique curated lexicon shared with `SuggestionEngine` and `AutocorrectEngine`.
    public static let uniqueLexiconWords: [String] = {
        var seen = Set<String>()
        seen.reserveCapacity(lexiconWords.count)
        var out: [String] = []
        out.reserveCapacity(lexiconWords.count)
        for word in lexiconWords {
            let lower = word.lowercased()
            if seen.insert(lower).inserted {
                out.append(word)
            }
        }
        return out
    }()

    private init() {
        var buckets = Array(repeating: [Entry](), count: 26)
        var arenaBuf: [UInt8] = []
        arenaBuf.reserveCapacity(140_000)
        var seenSwipeKey = Set<String>()
        seenSwipeKey.reserveCapacity(18_000)

        @inline(__always)
        func register(word: String, freqPrior: Float) {
            let lower = word.lowercased()
            // "i'm" and friends always take a capital I, even mid-sentence.
            let word = lower.hasPrefix("i'") ? "I" + word.dropFirst() : word
            let freqPrior = AutocorrectEngine.neverSuggested.contains(lower) ? 0 : freqPrior
            guard seenSwipeKey.insert(lower).inserted else { return }

            let startOffset = arenaBuf.count
            var first = -1
            var last = -1
            for b in lower.utf8 where b >= 97 && b <= 122 {
                let idx = b - 97
                if first < 0 { first = Int(idx) }
                last = Int(idx)
                arenaBuf.append(idx)
            }
            let letterCount = arenaBuf.count - startOffset
            guard letterCount >= 2, letterCount <= 255 else {
                arenaBuf.removeSubrange(startOffset..<arenaBuf.count)
                return
            }

            buckets[first].append(Entry(
                word: word,
                letterOffset: UInt32(startOffset),
                letterLen: UInt8(letterCount),
                first: UInt8(first),
                last: UInt8(last),
                freqPrior: freqPrior
            ))
        }

        // 1. Top 16,500 real English words from the bundled SymSpell dictionary (MIT), plus any curated word
        //    ranked lower. Curated words use their real frequency too, or "shout" would beat "shot".
        let curated = Self.uniqueLexiconWords
        let curatedForms = Dictionary(curated.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var maxFreqLog: Float = 0
        var loadedCount = 0
        let limit = 16_500
        var wordBytes: [UInt8] = []
        wordBytes.reserveCapacity(24)
        SymSpellDictionary.forEachEntry { bytes, freq in
            guard bytes.count >= 2 else { return }
            wordBytes.removeAll(keepingCapacity: true)
            for b in bytes {
                if b >= 0x41 && b <= 0x5A {
                    wordBytes.append(b + 32)
                } else if b >= 0x61 && b <= 0x7A {
                    wordBytes.append(b)
                } else {
                    return
                }
            }

            let logF = Float(log10(Double(max(1, freq))))
            if maxFreqLog == 0 { maxFreqLog = max(1.0, logF) }
            // Preserve true log-frequency dynamic range across [10^5.5 .. 10^10.36] so common
            // everyday words ("for", "his", "the") cleanly outrank rare noise ("fir", "hugs", "tyre").
            let floorLog: Float = 5.5
            let logRange = max(1.0, maxFreqLog - floorLog)
            let normPrior = max(0.0, min(1.0, (logF - floorLog) / logRange))
            let word = String(decoding: wordBytes, as: UTF8.self)
            let curatedForm = curatedForms[word]
            if loadedCount < limit || curatedForm != nil {
                register(word: curatedForm ?? word, freqPrior: normPrior)
            }
            loadedCount += 1
        }

        // 2. Curated words missing from the file: contractions and names such as "don't" and "nativekey".
        //    Keep their prior moderate so "we'll"/"wasn't" don't crowd out "well"/"want".
        for (rank, raw) in curated.enumerated() {
            register(word: raw, freqPrior: 0.52 - Float(rank) / Float(max(1, curated.count)) * 0.22)
        }

        self.letterArena = arenaBuf
        self.entriesByFirst = buckets
    }

    /// Returns up to `maxResults` candidate words matching the swipe trace using SHARK2 two-channel scoring.
    public func decode(
        path: [CGPoint],
        keyCenters: [Character: CGPoint],
        keyWidth: CGFloat,
        maxResults: Int = 3
    ) -> [String] {
        guard maxResults > 0, path.count >= 3, !keyCenters.isEmpty, keyWidth > 8 else { return [] }

        // Build flat 26-slot SIMD2<Float> key table (zero Dictionary lookups inside candidate loop).
        var keyPos = [SIMD2<Float>](repeating: .zero, count: 26)
        var hasKey = [Bool](repeating: false, count: 26)
        var validKeyCount = 0
        for (ch, pt) in keyCenters {
            guard let ascii = ch.asciiValue else { continue }
            let lower = (ascii >= 65 && ascii <= 90) ? ascii + 32 : ascii
            if lower >= 97 && lower <= 122 {
                let idx = Int(lower - 97)
                keyPos[idx] = SIMD2<Float>(Float(pt.x), Float(pt.y))
                if !hasKey[idx] {
                    hasKey[idx] = true
                    validKeyCount += 1
                }
            }
        }
        guard validKeyCount >= 2 else { return [] }

        let kw = max(Float(18.0), Float(keyWidth))
        let n = Self.sampleCount

        // Convert raw touch path to SIMD2<Float> & collapse zero-length jitter.
        var rawPts: [SIMD2<Float>] = []
        rawPts.reserveCapacity(path.count)
        for cg in path {
            let p = SIMD2<Float>(Float(cg.x), Float(cg.y))
            if let last = rawPts.last, simd_distance_squared(last, p) < 0.5 {
                continue
            }
            rawPts.append(p)
        }
        guard rawPts.count >= 2 else { return [] }

        // Resample user gesture to N = 32 equidistant points (SHARK2 Sampling stage).
        var userSampled = [SIMD2<Float>](repeating: .zero, count: n)
        let userLen = resampleEquidistant(rawPts, count: n, into: &userSampled)
        guard userLen > kw * 0.65 else { return [] }

        // Normalized Shape-Channel copy of user trace.
        var userShape = userSampled
        normalizeShape(&userShape, minSpan: kw * 0.65)

        let startPt = userSampled[0]
        let endPt = userSampled[n - 1]

        // SHARK2 Pruning: top nearby start & end letters.
        let startCandidates = nearestKeyIndices(to: startPt, keyPos: keyPos, hasKey: hasKey, maxCount: 4, maxDist: kw * 1.65)
        let endCandidates = nearestKeyIndices(to: endPt, keyPos: keyPos, hasKey: hasKey, maxCount: 5, maxDist: kw * 1.75)
        guard !startCandidates.isEmpty, !endCandidates.isEmpty else { return [] }

        var isEndCandidate = [Bool](repeating: false, count: 26)
        for e in endCandidates { isEndCandidate[e] = true }

        // Extract sharp turning points (corners) from user gesture for anchor matching bonus.
        var corners: [SIMD2<Float>] = []
        corners.reserveCapacity(8)
        extractCorners(from: rawPts, minSegment: kw * 0.35, into: &corners)

        // Reusable scratch buffers (zero heap allocation inside candidate loop!).
        var idealRaw: [SIMD2<Float>] = []
        idealRaw.reserveCapacity(20)
        var idealSampled = [SIMD2<Float>](repeating: .zero, count: n)
        var scored: [(word: String, score: Float, freqPrior: Float, letterOffset: UInt32, letterLen: UInt8)] = []
        scored.reserveCapacity(64)

        // Adaptive SHARK2 channel blend: longer swipes rely slightly more on Shape Channel.
        let isLongSwipe = userLen > kw * 4.2
        let shapeWeight: Float = isLongSwipe ? 1.05 : 0.72
        let locWeight: Float = isLongSwipe ? 1.25 : 1.55
        let sigmaShape: Float = 26.0
        let sigmaLoc: Float = 1.15
        let invKW = 1.0 / kw
        let weights = Self.pointWeights
        let maxStartErrSq = (1.55 * kw) * (1.55 * kw)
        let maxEndErrSq = (1.65 * kw) * (1.65 * kw)

        // SoA (Structure of Arrays) packs 32 points into 2×64B cache lines per axis for SIMD4 NEON.
        var userSX = [Float](repeating: 0, count: n)
        var userSY = [Float](repeating: 0, count: n)
        var userShX = [Float](repeating: 0, count: n)
        var userShY = [Float](repeating: 0, count: n)
        for i in 0..<n {
            userSX[i] = userSampled[i].x
            userSY[i] = userSampled[i].y
            userShX[i] = userShape[i].x
            userShY[i] = userShape[i].y
        }
        var idealSX = [Float](repeating: 0, count: n)
        var idealSY = [Float](repeating: 0, count: n)

        letterArena.withUnsafeBufferPointer { lPtr in
            guard let lBase = lPtr.baseAddress else { return }
            for sIdx in startCandidates {
                let bucket = entriesByFirst[sIdx]
                for entry in bucket where isEndCandidate[Int(entry.last)] {
                    // Build ideal polyline from contiguous letter arena (zero UTF-8 parsing!).
                    idealRaw.removeAll(keepingCapacity: true)
                    let lStart = Int(entry.letterOffset)
                    let lCount = Int(entry.letterLen)
                    var valid = true
                    for offset in 0..<lCount {
                        let k = Int(lBase[lStart + offset])
                        guard hasKey[k] else { valid = false; break }
                        let p = keyPos[k]
                        if let prev = idealRaw.last, simd_distance_squared(prev, p) < 1.0 {
                            continue
                        }
                        idealRaw.append(p)
                    }
                    guard valid, idealRaw.count >= 2 else { continue }

                    // Cheap squared endpoint prune before any sqrt or resampling.
                    let startErrSq = simd_distance_squared(startPt, idealRaw[0])
                    if startErrSq > maxStartErrSq { continue }
                    let endErrSq = simd_distance_squared(endPt, idealRaw[idealRaw.count - 1])
                    if endErrSq > maxEndErrSq { continue }

                    let idealLen = resampleEquidistant(idealRaw, count: n, into: &idealSampled)
                    let maxLen = max(userLen, idealLen)
                    let lenRatioErr = abs(userLen - idealLen) / max(1.0, maxLen)
                    // Hard reject wildly mismatched lengths (e.g. short 2-letter swipe matching a 9-letter path).
                    if lenRatioErr > 0.70 { continue }

                    // Load SoA coordinates & compute SIMD4 Location Channel (8×4 = 32 points).
                    var minX = idealSampled[0].x, maxX = idealSampled[0].x
                    var minY = idealSampled[0].y, maxY = idealSampled[0].y
                    var sumX: Float = 0, sumY: Float = 0
                    for i in 0..<n {
                        let px = idealSampled[i].x
                        let py = idealSampled[i].y
                        idealSX[i] = px
                        idealSY[i] = py
                        if px < minX { minX = px }
                        if px > maxX { maxX = px }
                        if py < minY { minY = py }
                        if py > maxY { maxY = py }
                        sumX += px
                        sumY += py
                    }

                    var locAcc = SIMD4<Float>.zero
                    for i in Swift.stride(from: 0, to: n, by: 4) {
                        let ux = SIMD4<Float>(userSX[i], userSX[i+1], userSX[i+2], userSX[i+3])
                        let uy = SIMD4<Float>(userSY[i], userSY[i+1], userSY[i+2], userSY[i+3])
                        let ix = SIMD4<Float>(idealSX[i], idealSX[i+1], idealSX[i+2], idealSX[i+3])
                        let iy = SIMD4<Float>(idealSY[i], idealSY[i+1], idealSY[i+2], idealSY[i+3])
                        let w  = SIMD4<Float>(weights[i], weights[i+1], weights[i+2], weights[i+3])
                        let dx = ux - ix
                        let dy = uy - iy
                        locAcc += w * (dx * dx + dy * dy).squareRoot()
                    }
                    let locDist = (locAcc.x + locAcc.y + locAcc.z + locAcc.w) * invKW
                    if locDist > 1.85 { continue }

                    // Vectorized SIMD4 Shape Channel (center + uniform scale inline — zero extra copy!).
                    let invN: Float = 1.0 / Float(n)
                    let cx = SIMD4<Float>(repeating: sumX * invN)
                    let cy = SIMD4<Float>(repeating: sumY * invN)
                    let span = max(kw * 0.65, max(maxX - minX, maxY - minY))
                    let sc = SIMD4<Float>(repeating: Self.canonicalScale / span)
                    var shapeAcc = SIMD4<Float>.zero
                    for i in Swift.stride(from: 0, to: n, by: 4) {
                        let ux = SIMD4<Float>(userShX[i], userShX[i+1], userShX[i+2], userShX[i+3])
                        let uy = SIMD4<Float>(userShY[i], userShY[i+1], userShY[i+2], userShY[i+3])
                        let ix = (SIMD4<Float>(idealSX[i], idealSX[i+1], idealSX[i+2], idealSX[i+3]) - cx) * sc
                        let iy = (SIMD4<Float>(idealSY[i], idealSY[i+1], idealSY[i+2], idealSY[i+3]) - cy) * sc
                        let dx = ux - ix
                        let dy = uy - iy
                        shapeAcc += (dx * dx + dy * dy).squareRoot()
                    }
                    let shapeDist = (shapeAcc.x + shapeAcc.y + shapeAcc.z + shapeAcc.w) * invN

                    // Corner / turning-point penalty: reward words whose letters cover user's pivot points.
                    var cornerPenalty: Float = 0
                    if !corners.isEmpty {
                        var sumMin: Float = 0
                        for corner in corners {
                            var bestD2: Float = .greatestFiniteMagnitude
                            for p in idealRaw {
                                let d2 = simd_distance_squared(corner, p)
                                if d2 < bestD2 { bestD2 = d2 }
                            }
                            sumMin += sqrt(bestD2) * invKW
                        }
                        cornerPenalty = sumMin / Float(corners.count)
                    }

                    // Stage 1 SHARK2 Gaussian score + calibrated log-frequency prior (lower = better match).
                    let startErr = sqrt(startErrSq) * invKW
                    let endErr = sqrt(endErrSq) * invKW
                    let normS = shapeDist / sigmaShape
                    let normL = locDist / sigmaLoc
                    let totalScore = shapeWeight * (normS * normS)
                        + locWeight * (normL * normL)
                        + (startErr * 0.42)
                        + (endErr * 0.50)
                        + (cornerPenalty * 0.34)
                        + (lenRatioErr * 0.48)
                        - (entry.freqPrior * 0.28)

                    scored.append((entry.word, totalScore, entry.freqPrior, entry.letterOffset, entry.letterLen))
                }
            }

            guard !scored.isEmpty else { return }
            scored.sort { $0.score < $1.score }

            // Stage 2: Banded Sakoe-Chiba DTW (spatial + unit-direction cosine) + reverse key coverage
            // over the top 48 candidates to absorb rounded corners, lingering, and thumb overshoots.
            let rerankCount = min(scored.count, 48)
            let dtwN = 20
            let band = 4
            var userDTW = [SIMD2<Float>](repeating: .zero, count: dtwN)
            let _ = resampleEquidistant(rawPts, count: dtwN, into: &userDTW)
            var userTan = [SIMD2<Float>](repeating: .zero, count: dtwN)
            Self.computeTangents(userDTW, into: &userTan)

            var idealDTW = [SIMD2<Float>](repeating: .zero, count: dtwN)
            var idealTan = [SIMD2<Float>](repeating: .zero, count: dtwN)
            var dpPrev = [Float](repeating: .greatestFiniteMagnitude, count: dtwN)
            var dpCurr = [Float](repeating: .greatestFiniteMagnitude, count: dtwN)

            // Subsample user trace slightly for fast reverse key-coverage checks.
            let covStep = max(1, rawPts.count / 24)

            for idx in 0..<rerankCount {
                let cand = scored[idx]
                idealRaw.removeAll(keepingCapacity: true)
                let lStart = Int(cand.letterOffset)
                let lCount = Int(cand.letterLen)
                for off in 0..<lCount {
                    let p = keyPos[Int(lBase[lStart + off])]
                    if let prev = idealRaw.last, simd_distance_squared(prev, p) < 1.0 { continue }
                    idealRaw.append(p)
                }
                guard idealRaw.count >= 2 else { continue }

                let _ = resampleEquidistant(idealRaw, count: dtwN, into: &idealDTW)
                Self.computeTangents(idealDTW, into: &idealTan)

                // Banded Sakoe-Chiba DTW with local cost = spatial/kw + 0.35 * (1 - cos(angle)).
                for j in 0..<dtwN { dpPrev[j] = .greatestFiniteMagnitude }
                for i in 0..<dtwN {
                    for j in 0..<dtwN { dpCurr[j] = .greatestFiniteMagnitude }
                    let jLo = max(0, i - band)
                    let jHi = min(dtwN - 1, i + band)
                    let uPt = userDTW[i]
                    let uDir = userTan[i]
                    for j in jLo...jHi {
                        let spatial = simd_distance(uPt, idealDTW[j]) * invKW
                        let cosSim = simd_dot(uDir, idealTan[j])
                        let dirCost = max(0.0, 1.0 - cosSim) * 0.35
                        let localCost = spatial + dirCost
                        if i == 0 && j == 0 {
                            dpCurr[0] = localCost
                        } else {
                            var bestPrev = Float.greatestFiniteMagnitude
                            if i > 0 && dpPrev[j] < bestPrev { bestPrev = dpPrev[j] }
                            if j > 0 && dpCurr[j - 1] < bestPrev { bestPrev = dpCurr[j - 1] }
                            if i > 0 && j > 0 && dpPrev[j - 1] < bestPrev { bestPrev = dpPrev[j - 1] }
                            dpCurr[j] = bestPrev + localCost
                        }
                    }
                    swap(&dpPrev, &dpCurr)
                }
                let dtwCost = dpPrev[dtwN - 1] / Float(dtwN)

                // Reverse key coverage: every ideal key should sit close to some point along the user's trace.
                var covSum: Float = 0
                for kp in idealRaw {
                    var bestD2 = Float.greatestFiniteMagnitude
                    var pIdx = 0
                    while pIdx < rawPts.count {
                        let d2 = simd_distance_squared(kp, rawPts[pIdx])
                        if d2 < bestD2 { bestD2 = d2 }
                        pIdx += covStep
                    }
                    let lastD2 = simd_distance_squared(kp, rawPts[rawPts.count - 1])
                    if lastD2 < bestD2 { bestD2 = lastD2 }
                    covSum += min(1.8, sqrt(bestD2) * invKW)
                }
                let keyCoveragePenalty = covSum / Float(idealRaw.count)

                // Blend Stage 1 SHARK2 score with Stage 2 DTW + direction + coverage.
                scored[idx].score = cand.score * 0.42
                    + dtwCost * 0.85
                    + keyCoveragePenalty * 0.30
                    - cand.freqPrior * 0.46
            }

            // Re-sort the reranked head (exact order preserved for top results).
            if rerankCount > 1 {
                scored[0..<rerankCount].sort { $0.score < $1.score }
            }
        }

        guard !scored.isEmpty else { return [] }

        var results: [String] = []
        results.reserveCapacity(maxResults)
        for item in scored {
            if !results.contains(where: { $0.caseInsensitiveCompare(item.word) == .orderedSame }) {
                results.append(item.word)
                if results.count >= maxResults { break }
            }
        }
        return results
    }

    // MARK: - DTW & SHARK2 Geometry Helpers
    private static func computeTangents(_ pts: [SIMD2<Float>], into out: inout [SIMD2<Float>]) {
        let count = pts.count
        guard count >= 2 else { return }
        for i in 0..<count {
            let prev = pts[max(0, i - 1)]
            let next = pts[min(count - 1, i + 1)]
            let v = next - prev
            let len = simd_length(v)
            out[i] = len > 0.001 ? (v / len) : SIMD2<Float>(0, 0)
        }
    }

    private func nearestKeyIndices(
        to point: SIMD2<Float>,
        keyPos: [SIMD2<Float>],
        hasKey: [Bool],
        maxCount: Int,
        maxDist: Float
    ) -> [Int] {
        let maxD2 = maxDist * maxDist
        var bestIdx: [Int] = []
        var bestD2: [Float] = []
        bestIdx.reserveCapacity(maxCount)
        bestD2.reserveCapacity(maxCount)

        for k in 0..<26 where hasKey[k] {
            let d2 = simd_distance_squared(point, keyPos[k])
            guard d2 <= maxD2 else { continue }
            if bestIdx.count < maxCount {
                bestIdx.append(k)
                bestD2.append(d2)
                var i = bestIdx.count - 1
                while i > 0 && bestD2[i] < bestD2[i - 1] {
                    bestD2.swapAt(i, i - 1)
                    bestIdx.swapAt(i, i - 1)
                    i -= 1
                }
            } else if d2 < bestD2[maxCount - 1] {
                bestIdx[maxCount - 1] = k
                bestD2[maxCount - 1] = d2
                var i = maxCount - 1
                while i > 0 && bestD2[i] < bestD2[i - 1] {
                    bestD2.swapAt(i, i - 1)
                    bestIdx.swapAt(i, i - 1)
                    i -= 1
                }
            }
        }
        return bestIdx
    }

    /// Resamples polyline to `count` equidistant points and returns total polyline arc length.
    @discardableResult
    private func resampleEquidistant(_ pts: [SIMD2<Float>], count: Int, into out: inout [SIMD2<Float>]) -> Float {
        var totalLen: Float = 0
        for i in 1..<pts.count {
            totalLen += simd_distance(pts[i - 1], pts[i])
        }
        guard totalLen > 0.001 else {
            for i in 0..<count { out[i] = pts[0] }
            return 0
        }

        let interval = totalLen / Float(count - 1)
        out[0] = pts[0]
        var written = 1
        var accumulated: Float = 0
        var prev = pts[0]
        var idx = 1

        while idx < pts.count && written < count - 1 {
            let curr = pts[idx]
            let seg = simd_distance(prev, curr)
            if seg > 0.0001 && accumulated + seg >= interval {
                let t = (interval - accumulated) / seg
                let nextPt = prev + (curr - prev) * t
                out[written] = nextPt
                written += 1
                prev = nextPt
                accumulated = 0
            } else {
                accumulated += seg
                prev = curr
                idx += 1
            }
        }

        let lastPt = pts[pts.count - 1]
        while written < count {
            out[written] = lastPt
            written += 1
        }
        return totalLen
    }

    /// SHARK2 Shape Channel normalization: center at centroid and uniformly scale by max bounding-box side
    /// (floored at `minSpan` so flat single-row words like "we"/"pot" don't blow up noise).
    private func normalizeShape(_ pts: inout [SIMD2<Float>], minSpan: Float) {
        var minX = pts[0].x, maxX = pts[0].x
        var minY = pts[0].y, maxY = pts[0].y
        var sum = SIMD2<Float>.zero

        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
            sum += p
        }

        let invN = 1.0 / Float(pts.count)
        let centroid = sum * invN
        let span = max(minSpan, max(maxX - minX, maxY - minY))
        let scale = Self.canonicalScale / span

        for i in 0..<pts.count {
            pts[i] = (pts[i] - centroid) * scale
        }
    }

    /// Detects sharp curvature changes (turning points) where the user pivoted on an interior letter.
    private func extractCorners(from pts: [SIMD2<Float>], minSegment: Float, into out: inout [SIMD2<Float>]) {
        guard pts.count >= 3 else { return }
        // Simplify slightly so micro-jitter doesn't produce fake corners.
        var simplified: [SIMD2<Float>] = [pts[0]]
        for i in 1..<(pts.count - 1) {
            if let last = simplified.last, simd_distance(last, pts[i]) >= minSegment {
                simplified.append(pts[i])
            }
        }
        simplified.append(pts[pts.count - 1])
        guard simplified.count >= 3 else { return }

        for i in 1..<(simplified.count - 1) {
            let v1 = simplified[i] - simplified[i - 1]
            let v2 = simplified[i + 1] - simplified[i]
            let l1 = simd_length(v1)
            let l2 = simd_length(v2)
            guard l1 > 0.01 && l2 > 0.01 else { continue }
            let cosAngle = simd_dot(v1, v2) / (l1 * l2)
            // Turn sharper than ~55° counts as a pivot corner (cos < 0.57).
            if cosAngle < 0.57 {
                out.append(simplified[i])
                if out.count >= 8 { break }
            }
        }
    }

    // Curated high-frequency offline English lexicon (~1,150 everyday words + contractions + tech words)
    public static let lexiconWords: [String] = [
        "the", "to", "and", "of", "in", "is", "it", "you", "that", "he", "was", "for", "on", "are",
        "with", "as", "his", "they", "be", "at", "one", "have", "this", "from", "or", "had", "by",
        "not", "word", "but", "what", "some", "we", "can", "out", "other", "were", "all", "there",
        "when", "up", "use", "your", "how", "said", "an", "each", "she", "which", "do", "their",
        "time", "if", "will", "way", "about", "many", "then", "them", "write", "would", "like", "so",
        "these", "her", "long", "make", "thing", "see", "him", "two", "has", "look", "more", "day",
        "could", "go", "come", "did", "number", "sound", "no", "most", "people", "my", "over", "know",
        "water", "than", "call", "first", "who", "may", "down", "side", "been", "now", "find", "any",
        "new", "work", "part", "take", "get", "place", "made", "live", "where", "after", "back",
        "little", "only", "round", "man", "year", "came", "show", "every", "good", "me", "give",
        "our", "under", "name", "very", "through", "just", "form", "sentence", "great", "think",
        "say", "help", "low", "line", "differ", "turn", "cause", "much", "mean", "before", "move",
        "right", "boy", "old", "too", "same", "tell", "does", "set", "three", "want", "air", "well",
        "also", "play", "small", "end", "put", "home", "read", "hand", "port", "large", "spell",
        "add", "even", "land", "here", "must", "big", "high", "such", "follow", "act", "why", "ask",
        "men", "change", "went", "light", "kind", "off", "need", "house", "picture", "try", "us",
        "again", "animal", "point", "mother", "world", "near", "build", "self", "earth", "father",
        "head", "stand", "own", "page", "should", "country", "found", "answer", "school", "grow",
        "study", "still", "learn", "plant", "cover", "food", "sun", "four", "between", "state",
        "keep", "eye", "never", "last", "let", "thought", "city", "tree", "cross", "farm", "hard",
        "start", "might", "story", "saw", "far", "sea", "draw", "left", "late", "run", "while",
        "press", "close", "night", "real", "life", "few", "north", "open", "seem", "together", "next",
        "white", "children", "begin", "got", "walk", "example", "ease", "paper", "group", "always",
        "music", "those", "both", "mark", "often", "letter", "until", "mile", "river", "car", "feet",
        "care", "second", "book", "carry", "took", "science", "eat", "room", "friend", "began",
        "idea", "fish", "mountain", "stop", "once", "base", "hear", "horse", "cut", "sure", "watch",
        "color", "face", "wood", "main", "enough", "plain", "girl", "usual", "young", "ready",
        "above", "ever", "red", "list", "though", "feel", "talk", "bird", "soon", "body", "dog",
        "family", "direct", "pose", "leave", "song", "measure", "door", "product", "black", "short",
        "numeral", "class", "wind", "question", "happen", "complete", "ship", "area", "half", "rock",
        "order", "fire", "south", "problem", "piece", "told", "knew", "pass", "since", "top", "whole",
        "king", "space", "heard", "best", "hour", "better", "true", "during", "hundred", "five",
        "remember", "step", "early", "hold", "west", "ground", "interest", "reach", "fast", "verb",
        "sing", "listen", "six", "table", "travel", "less", "morning", "ten", "simple", "several",
        "vowel", "toward", "war", "lay", "against", "pattern", "slow", "center", "love", "person",
        "money", "serve", "appear", "road", "map", "rain", "rule", "govern", "pull", "cold", "notice",
        "voice", "unit", "power", "town", "fine", "certain", "fly", "fall", "lead", "cry", "dark",
        "machine", "note", "wait", "plan", "figure", "star", "box", "noun", "field", "rest",
        "correct", "able", "pound", "done", "beauty", "drive", "stood", "contain", "front", "teach",
        "week", "final", "gave", "green", "oh", "quick", "develop", "ocean", "warm", "free",
        "minute", "strong", "special", "mind", "behind", "clear", "tail", "produce", "fact", "street",
        "inch", "multiply", "nothing", "course", "stay", "wheel", "full", "force", "blue", "object",
        "decide", "surface", "deep", "moon", "island", "foot", "system", "busy", "test", "record",
        "boat", "common", "gold", "possible", "plane", "stead", "dry", "wonder", "laugh", "thousand",
        "ago", "ran", "check", "game", "shape", "equate", "hot", "miss", "brought", "heat", "snow",
        "tire", "bring", "yes", "distant", "fill", "east", "paint", "language", "among", "grand",
        "ball", "yet", "wave", "drop", "heart", "am", "present", "heavy", "dance", "engine",
        "position", "arm", "wide", "sail", "material", "size", "vary", "settle", "speak", "weight",
        "general", "ice", "matter", "circle", "pair", "include", "divide", "syllable", "felt",
        "perhaps", "pick", "sudden", "count", "square", "reason", "length", "represent", "art",
        "subject", "region", "energy", "hunt", "probable", "bed", "brother", "egg", "ride", "cell",
        "believe", "fraction", "forest", "sit", "race", "window", "store", "summer", "train", "sleep",
        "prove", "lone", "leg", "exercise", "wall", "catch", "mount", "wish", "sky", "board", "joy",
        "winter", "sat", "written", "wild", "instrument", "kept", "glass", "grass", "cow", "job",
        "edge", "sign", "visit", "past", "soft", "fun", "bright", "gas", "weather", "month", "million",
        "bear", "finish", "happy", "hope", "flower", "clothe", "strange", "gone", "jump", "baby",
        "eight", "village", "meet", "root", "buy", "raise", "solve", "metal", "whether", "push",
        "seven", "paragraph", "third", "shall", "held", "hair", "describe", "cook", "floor", "either",
        "result", "burn", "hill", "safe", "cat", "century", "consider", "type", "law", "bit", "coast",
        "copy", "phrase", "silent", "tall", "sand", "soil", "roll", "temperature", "finger", "industry",
        "value", "fight", "lie", "beat", "excite", "natural", "view", "sense", "ear", "else", "quite",
        "broke", "case", "middle", "kill", "son", "lake", "moment", "scale", "loud", "spring",
        "observe", "child", "straight", "consonant", "nation", "dictionary", "milk", "speed", "method",
        "organ", "pay", "age", "section", "dress", "cloud", "surprise", "quiet", "stone", "tiny",
        "climb", "cool", "design", "poor", "lot", "experiment", "bottom", "key", "iron", "single",
        "stick", "flat", "twenty", "skin", "smile", "crease", "hole", "trade", "melody", "trip",
        "office", "receive", "row", "mouth", "exact", "symbol", "die", "least", "trouble", "shout",
        "except", "wrote", "seed", "tone", "join", "suggest", "clean", "break", "lady", "yard",
        "rise", "bad", "blow", "oil", "blood", "touch", "grew", "cent", "mix", "team", "wire", "cost",
        "lost", "brown", "wear", "garden", "equal", "sent", "choose", "fell", "fit", "flow", "fair",
        "bank", "collect", "save", "control", "decimal", "gentle", "woman", "captain", "practice",
        "separate", "difficult", "doctor", "please", "protect", "noon", "whose", "locate", "ring",
        "character", "insect", "caught", "period", "indicate", "radio", "spoke", "atom", "human",
        "history", "effect", "electric", "expect", "crop", "modern", "element", "hit", "student",
        "corner", "party", "supply", "bone", "rail", "imagine", "provide", "agree", "thus", "capital",
        "chair", "danger", "fruit", "rich", "thick", "soldier", "process", "operate", "guess",
        "necessary", "sharp", "wing", "create", "neighbor", "wash", "bat", "rather", "crowd", "corn",
        "compare", "poem", "string", "bell", "depend", "meat", "rub", "tube", "famous", "dollar",
        "stream", "fear", "sight", "thin", "triangle", "planet", "hurry", "chief", "colony", "clock",
        "mine", "tie", "enter", "major", "fresh", "search", "send", "yellow", "gun", "allow", "print",
        "dead", "spot", "desert", "suit", "current", "lift", "rose", "continue", "block", "chart",
        "hat", "sell", "success", "company", "subtract", "event", "particular", "deal", "swim",
        "term", "opposite", "wife", "shoe", "shoulder", "spread", "arrange", "camp", "invent",
        "cotton", "born", "determine", "quart", "nine", "truck", "noise", "level", "chance", "gather",
        "shop", "stretch", "throw", "shine", "property", "column", "molecule", "select", "wrong",
        "gray", "repeat", "require", "broad", "prepare", "salt", "nose", "plural", "anger", "claim",
        "continent", "hello", "hey", "hi", "thanks", "thank", "please", "sorry", "awesome", "nice",
        "amazing", "perfect", "cool", "great", "today", "tomorrow", "yesterday", "tonight", "later",
        "soon", "maybe", "probably", "definitely", "actually", "literally", "really", "super",
        "pretty", "totally", "exactly", "basically", "already", "almost", "everything", "something",
        "anything", "everyone", "someone", "anyone", "nobody", "because", "although", "however",
        "without", "within", "around", "before", "behind", "beside", "beyond", "between", "going",
        "doing", "being", "having", "making", "getting", "coming", "looking", "working", "trying",
        "saying", "talking", "thinking", "feeling", "running", "typing", "swipe", "swiping", "flick",
        "keyboard", "screen", "phone", "message", "text", "reply", "email", "friend", "friends",
        "weekend", "dinner", "lunch", "breakfast", "coffee", "movie", "music", "video", "photo",
        "picture", "camera", "app", "apps", "apple", "iphone", "ipad", "mac", "xcode", "swift",
        "code", "coding", "build", "feature", "update", "version", "install", "bug", "bugs", "fix",
        "fixed", "testing", "test", "works", "working", "broken", "awful", "better", "worse", "fast",
        "faster", "slow", "slower", "smooth", "clean", "blank", "empty", "margin", "padding",
        "settings", "clipboard", "paste", "undo", "redo", "delete", "space", "enter", "return",
        "shift", "comma", "hello", "world", "good", "morning", "evening", "afternoon", "sleep",
        "tired", "hungry", "busy", "free", "okay", "ok", "yeah", "yep", "nope", "nah", "sure",
        "alright", "wait", "waiting", "minute", "minutes", "second", "seconds", "hours", "days",
        "weeks", "months", "years", "love", "hate", "hated", "always", "never", "sometimes", "usually",
        "especially", "literally", "seriously", "honestly", "definitely", "probably", "actually",
        "anyway", "anyways", "though", "stuff", "things", "thing", "going", "gonna", "wanna", "gotta",
        "kinda", "sorta", "don't", "didn't", "doesn't", "can't", "won't", "wouldn't", "couldn't",
        "shouldn't", "isn't", "aren't", "wasn't", "weren't", "haven't", "hasn't", "hadn't", "i'm",
        "you're", "we're", "they're", "he's", "she's", "it's", "that's", "there's", "what's", "who's",
        "i've", "you've", "we've", "they've", "i'll", "you'll", "he'll", "she'll", "we'll", "they'll",
        "i'd", "you'd", "he'd", "she'd", "we'd", "they'd", "let's", "quality", "typing", "native",
        "custom", "offline", "privacy", "free", "transparent", "floating", "gesture", "preview"
    ]
}
