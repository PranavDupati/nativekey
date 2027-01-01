import Foundation
import os

/// High-accuracy, 100% offline SymSpell + QWERTY-weighted autocorrect engine.
///
/// Algorithm & English frequency dictionary credited to **SymSpell** by Wolf Garbe
/// (https://github.com/wolfgarbe/SymSpell, MIT License — see `THIRD_PARTY_NOTICES.md`).
/// Swift implementation design inspired by `gdetari/SymSpellSwift` (MIT License).
///
/// Engineered specifically for Apple silicon & iOS keyboard extensions:
/// - Memory-maps `symspell_en_25k.txt` (zero-copy UTF-8 byte parsing, no String churn)
/// - Stores all words in one contiguous `[UInt8]` arena + parallel `[UInt32]`/`[UInt8]`/`[Float]`
///   arrays for L1/LL cache locality (~4 MiB RSS delta vs ~18 MiB for nested String dictionaries)
/// - Uses packed 64-bit sorted hash tables (`(hash48 << 16) | wordIndex`) for exact lookup and
///   edit-distance-1 Symmetric Delete — zero per-bucket heap allocations
/// - Evaluates QWERTY-weighted Damerau-Levenshtein over ASCII bytes using a precomputed 26×26
///   distance table and a stack-local rolling row buffer (zero per-candidate heap allocations)
/// - Combines **SymSpell** Symmetric Delete (Wolf Garbe, MIT) with **SymSpell LookupCompound**
///   2-word missing-space splitting
/// - Protects session-ignored words with `OSAllocatedUnfairLock`
public final class AutocorrectEngine: Sendable {
    public static let shared = AutocorrectEngine()

    private let arena: [UInt8]
    private let offsets: [UInt32]
    private let lengths: [UInt8]
    private let freqBoosts: [Float]
    private let exactTable: [UInt64]
    private let deleteTable: [UInt64]
    private let bigramPriors: [Float] // 26×26 letter-transition weights (L1D-resident, 2.7 KiB)
    // Compact CSR frequency-ordered prefix indices (100% L1D/LL-friendly, zero linear 25k scans):
    private let firstByteOffsets: [UInt32]    // 27 entries (a..z) indexing `firstByteWords`
    private let firstByteWords: [UInt16]      // all valid words grouped by first byte in rank order
    private let top6kFirstOffsets: [UInt32]   // 27 entries indexing `top6kFirstWords` (rank < 6,000)
    private let top6kFirstWords: [UInt16]
    private let top3500BigramOffsets: [UInt16] // 677 entries (26×26+1) indexing `top3500BigramWords`
    private let top3500BigramWords: [UInt16]
    private let ignoredWordsInSession = OSAllocatedUnfairLock(initialState: Set<String>())
    private let learnedWords = OSAllocatedUnfairLock(initialState: SharedStore.shared.loadLearnedWords())

    /// Flat 26×26 QWERTY substitution cost table (fits in <3 KiB of L1D cache).
    private static let qwertyDist: [Float] = {
        let coords: [(Float, Float)] = [
            // a..z
            (0.5, 1), (5.5, 2), (3.5, 2), (2.5, 1), (2.0, 0), (3.5, 1), (4.5, 1), (5.5, 1), // a-h
            (7.0, 0), (6.5, 1), (7.5, 1), (8.5, 1), (7.5, 2), (6.5, 2), (8.0, 0), (9.0, 0), // i-p
            (0.0, 0), (3.0, 0), (1.5, 1), (4.0, 0), (6.0, 0), (4.5, 2), (1.0, 0), (2.5, 2), // q-x
            (5.0, 0), (1.5, 2)                                                               // y-z
        ]
        var table = [Float](repeating: 1.05, count: 26 * 26)
        for i in 0..<26 {
            for j in 0..<26 {
                if i == j {
                    table[i * 26 + j] = 0.0
                } else {
                    let dx = coords[i].0 - coords[j].0
                    let dy = coords[i].1 - coords[j].1
                    let d2 = dx * dx + dy * dy
                    if d2 <= 1.25 * 1.25 {
                        table[i * 26 + j] = 0.62
                    } else if d2 <= 1.85 * 1.85 {
                        table[i * 26 + j] = 0.85
                    }
                }
            }
        }
        return table
    }()

    private init() {
        var arenaBuf: [UInt8] = []
        arenaBuf.reserveCapacity(240_000)
        var offsetBuf: [UInt32] = []
        offsetBuf.reserveCapacity(26_000)
        var lengthBuf: [UInt8] = []
        lengthBuf.reserveCapacity(26_000)
        var boostBuf: [Float] = []
        boostBuf.reserveCapacity(26_000)
        var exactBuf: [UInt64] = []
        exactBuf.reserveCapacity(26_000)

        var firstIndexByHash: [UInt64: Int] = [:]
        firstIndexByHash.reserveCapacity(26_000)

        @inline(__always)
        func appendWord(bytes: UnsafeBufferPointer<UInt8>, count: UInt64) {
            let len = bytes.count
            guard len >= 1 && len <= 255, offsetBuf.count < Int(UInt16.max) else { return }

            let hash = Self.fnv1a48(bytes)
            // Compare bytes too, so a hash collision never drops a real word.
            if let seen = firstIndexByHash[hash] {
                let start = Int(offsetBuf[seen])
                if arenaBuf[start..<(start + Int(lengthBuf[seen]))].elementsEqual(bytes) { return }
            } else {
                firstIndexByHash[hash] = offsetBuf.count
            }

            let wordIdx = UInt16(offsetBuf.count)
            let start = UInt32(arenaBuf.count)
            arenaBuf.append(contentsOf: bytes)
            offsetBuf.append(start)
            lengthBuf.append(UInt8(len))
            let boost = min(0.45, Float(log10(Double(max(1, count)))) * 0.042)
            boostBuf.append(boost)
            exactBuf.append((hash << 16) | UInt64(wordIdx))
        }

        // 1. Memory-map bundled SymSpell 25k English frequency dictionary (MIT, Wolf Garbe).
        var lowerWord = [UInt8]()
        lowerWord.reserveCapacity(32)
        SymSpellDictionary.forEachEntry { bytes, freq in
            lowerWord.removeAll(keepingCapacity: true)
            for b in bytes {
                lowerWord.append((b >= 0x41 && b <= 0x5A) ? (b &+ 32) : b)
            }
            lowerWord.withUnsafeBufferPointer { ptr in
                appendWord(bytes: ptr, count: max(1, freq))
            }
        }

        // 2. Ensure core SwipeTypingEngine + tech/slang words are always valid.
        var lowerScratch = [UInt8]()
        lowerScratch.reserveCapacity(32)
        for word in SwipeTypingEngine.uniqueLexiconWords + Self.extraValidWords {
            lowerScratch.removeAll(keepingCapacity: true)
            for b in word.utf8 {
                lowerScratch.append((b >= 0x41 && b <= 0x5A) ? (b &+ 32) : b)
            }
            guard !lowerScratch.isEmpty else { continue }
            lowerScratch.withUnsafeBufferPointer { ptr in
                appendWord(bytes: ptr, count: 500_000)
            }
        }

        // These words stay valid when typed on purpose, but are never offered. A negative boost marks them.
        for word in Self.neverSuggested {
            let hash = Array(word.utf8).withUnsafeBufferPointer { Self.fnv1a48($0) }
            if let index = firstIndexByHash[hash] { boostBuf[index] = -1 }
        }

        // 3. Sort exact lookup table for binary search.
        exactBuf.sort()

        // 4. Build compact SymSpell edit-distance-1 Symmetric Delete index over every word.
        //    Each entry packs `(fnv1a48(deleteWord) << 16) | wordIdx` into a single UInt64 (8 bytes).
        var deleteBuf: [UInt64] = []
        deleteBuf.reserveCapacity(200_000)
        arenaBuf.withUnsafeBufferPointer { arenaPtr in
            guard let base = arenaPtr.baseAddress else { return }
            for i in 0..<offsetBuf.count {
                let start = Int(offsetBuf[i])
                let len = Int(lengthBuf[i])
                guard len >= 2 && len <= 16 else { continue }
                let wordIdx = UInt64(i)
                var prevHash: UInt64 = .max
                for skip in 0..<len {
                    // Removing either letter of a repeated pair produces the same key.
                    if skip > 0 && base[start + skip] == base[start + skip - 1] { continue }
                    let h = Self.fnv1a48(base: base + start, length: len, skip1: skip)
                    if h != prevHash {
                        deleteBuf.append((h << 16) | wordIdx)
                        prevHash = h
                    }
                }
            }
        }
        deleteBuf.sort()

        // Deduplicate identical (hash48, wordIdx) pairs (e.g. non-adjacent identical deletes).
        if deleteBuf.count > 1 {
            var write = 1
            for read in 1..<deleteBuf.count {
                if deleteBuf[read] != deleteBuf[write - 1] {
                    deleteBuf[write] = deleteBuf[read]
                    write += 1
                }
            }
            deleteBuf.removeSubrange(write..<deleteBuf.count)
        }

        self.arena = arenaBuf
        self.offsets = offsetBuf
        self.lengths = lengthBuf
        self.freqBoosts = boostBuf
        self.exactTable = exactBuf
        self.deleteTable = deleteBuf

        // 5. Build compact 26×26 letter-bigram table (2.7 KiB, L1D-resident) for dynamic key-target resizing.
        var bigrams = [Float](repeating: 0.0, count: 26 * 26)
        let bigramLimit = min(offsetBuf.count, 10_000)
        for i in 0..<bigramLimit {
            let start = Int(offsetBuf[i])
            let len = Int(lengthBuf[i])
            guard len >= 2 else { continue }
            let weight = max(0.05, boostBuf[i] * 2.2)
            var prev = Int(arenaBuf[start]) - 97
            for k in 1..<len {
                let curr = Int(arenaBuf[start + k]) - 97
                if prev >= 0 && prev < 26 && curr >= 0 && curr < 26 {
                    bigrams[prev * 26 + curr] += weight
                }
                prev = curr
            }
        }
        // Row-normalize into [0, 1] probabilities.
        for r in 0..<26 {
            let base = r * 26
            var rowSum: Float = 0
            for c in 0..<26 { rowSum += bigrams[base + c] }
            if rowSum > 0 {
                let inv = 1.0 / rowSum
                for c in 0..<26 { bigrams[base + c] *= inv }
            }
        }
        self.bigramPriors = bigrams

        // 6. Build compact CSR frequency-ordered prefix indices so completions(), nextLetterPriors(),
        //    and the top-6k fuzzy fallback scan only matching-letter words instead of the full arena.
        let wordCount = offsetBuf.count
        var fbCounts = [Int](repeating: 0, count: 26)
        var t6Counts = [Int](repeating: 0, count: 26)
        var bgCounts = [Int](repeating: 0, count: 26 * 26)
        let t6Limit = min(wordCount, 6_000)
        let t35Limit = min(wordCount, 3_500)

        for i in 0..<wordCount where boostBuf[i] >= 0 {
            let start = Int(offsetBuf[i])
            let len = Int(lengthBuf[i])
            guard len >= 1 else { continue }
            let c0 = Int(arenaBuf[start]) - 97
            guard c0 >= 0 && c0 < 26 else { continue }
            fbCounts[c0] += 1
            if i < t6Limit {
                t6Counts[c0] += 1
            }
            if i < t35Limit && len >= 2 {
                let c1 = Int(arenaBuf[start + 1]) - 97
                if c1 >= 0 && c1 < 26 {
                    bgCounts[c0 * 26 + c1] += 1
                }
            }
        }

        var fbOffsets = [UInt32](repeating: 0, count: 27)
        var t6Offsets = [UInt32](repeating: 0, count: 27)
        for c in 0..<26 {
            fbOffsets[c + 1] = fbOffsets[c] + UInt32(fbCounts[c])
            t6Offsets[c + 1] = t6Offsets[c] + UInt32(t6Counts[c])
        }
        var bgOffsets = [UInt16](repeating: 0, count: 26 * 26 + 1)
        for b in 0..<(26 * 26) {
            bgOffsets[b + 1] = bgOffsets[b] + UInt16(bgCounts[b])
        }

        var fbWords = [UInt16](repeating: 0, count: Int(fbOffsets[26]))
        var t6Words = [UInt16](repeating: 0, count: Int(t6Offsets[26]))
        var bgWords = [UInt16](repeating: 0, count: Int(bgOffsets[26 * 26]))
        var fbCursor = fbOffsets
        var t6Cursor = t6Offsets
        var bgCursor = bgOffsets

        for i in 0..<wordCount where boostBuf[i] >= 0 {
            let start = Int(offsetBuf[i])
            let len = Int(lengthBuf[i])
            guard len >= 1 else { continue }
            let c0 = Int(arenaBuf[start]) - 97
            guard c0 >= 0 && c0 < 26 else { continue }
            let idx16 = UInt16(i)
            fbWords[Int(fbCursor[c0])] = idx16
            fbCursor[c0] &+= 1
            if i < t6Limit {
                t6Words[Int(t6Cursor[c0])] = idx16
                t6Cursor[c0] &+= 1
            }
            if i < t35Limit && len >= 2 {
                let c1 = Int(arenaBuf[start + 1]) - 97
                if c1 >= 0 && c1 < 26 {
                    let b = c0 * 26 + c1
                    bgWords[Int(bgCursor[b])] = idx16
                    bgCursor[b] &+= 1
                }
            }
        }

        self.firstByteOffsets = fbOffsets
        self.firstByteWords = fbWords
        self.top6kFirstOffsets = t6Offsets
        self.top6kFirstWords = t6Words
        self.top3500BigramOffsets = bgOffsets
        self.top3500BigramWords = bgWords
    }

    /// Returns 26 next-letter probabilities (a...z) for dynamic key-target resizing.
    /// Uses L1D-resident 26×26 CSR prefix bucket for `prefix.count >= 2` blended with the bigram matrix.
    public func nextLetterPriors(after prefix: String) -> [Float]? {
        let pLen = prefix.utf8.count
        guard pLen > 0 else { return nil }
        var pBytes = SIMD16<UInt8>()
        var lastByte: UInt8 = 0
        for (i, byte) in prefix.utf8.enumerated() {
            let lower = byte | 0x20
            guard lower >= 97 && lower <= 122 else { return nil }
            if pLen <= 12 { pBytes[i] = lower }
            lastByte = lower
        }

        let rowBase = Int(lastByte - 97) * 26
        var out = Array(bigramPriors[rowBase..<(rowBase + 26)])
        if pLen >= 2 && pLen <= 12 {
            let c0 = Int(pBytes[0] - 97)
            let c1 = Int(pBytes[1] - 97)
            let bucket = c0 * 26 + c1
            let lo = Int(top3500BigramOffsets[bucket])
            let hi = Int(top3500BigramOffsets[bucket + 1])
            guard lo < hi else { return out }

            var prefixHits = SIMD32<Float>()
            var totalHits: Float = 0
            arena.withUnsafeBufferPointer { arenaPtr in
                guard let base = arenaPtr.baseAddress else { return }
                for pos in lo..<hi {
                    let i = Int(top3500BigramWords[pos])
                    let wLen = Int(lengths[i])
                    guard wLen > pLen else { continue }
                    let start = Int(offsets[i])
                    var matched = true
                    for k in 2..<pLen where base[start + k] != pBytes[k] {
                        matched = false
                        break
                    }
                    if matched {
                        let nextIdx = Int(base[start + pLen]) - 97
                        if nextIdx >= 0 && nextIdx < 26 {
                            let w = max(0.1, freqBoosts[i] * 2.5)
                            prefixHits[nextIdx] += w
                            totalHits += w
                        }
                    }
                }
            }
            if totalHits > 0 {
                let inv = 1.0 / totalHits
                for c in 0..<26 {
                    out[c] = (prefixHits[c] * inv) * 0.85 + out[c] * 0.15
                }
            }
        }
        return out
    }

    public var loadedVocabularyCount: Int {
        offsets.count
    }

    public func ignoreForSession(_ word: String) {
        let lower = word.lowercased()
        guard !lower.isEmpty else { return }
        ignoredWordsInSession.withLock { _ = $0.insert(lower) }
    }

    /// Keeps a word the user chose by tapping it in quotes, on this device and across sessions.
    public func rememberWord(_ word: String) {
        let lower = word.lowercased()
        guard lower.count >= 2 && lower.count <= 24,
              lower.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return }
        ignoredWordsInSession.withLock { _ = $0.insert(lower) }
        let snapshot = learnedWords.withLock { set -> Set<String>? in
            guard set.insert(lower).inserted else { return nil }
            return set
        }
        if let snapshot {
            SharedStore.shared.saveLearnedWords(snapshot)
        }
    }

    public func clearSessionIgnores() {
        ignoredWordsInSession.withLock { $0.removeAll() }
    }

    /// Inspect the complete token before stripping punctuation. Otherwise an email
    /// or URL ending in a typo looks like an ordinary word to the spelling engine.
    public static func candidate(in context: String) -> String? {
        guard let last = context.last, last.isLetter else { return nil }
        let token = context.reversed().prefix { !$0.isWhitespace }
        guard !token.contains(where: { "@#./_:\\-".contains($0) || $0.isNumber }) else { return nil }
        let word = SuggestionEngine.extractCurrentWord(from: context)
        return word.isEmpty ? nil : word
    }

    /// Returns a frequency-ranked, QWERTY-weighted correction if `rawWord` appears misspelled.
    /// - Parameters:
    ///   - intensity: Controls aggressiveness (`off`, `light`, `balanced`, `aggressive`).
    ///   - isProtected: Asked once, only before returning a guess (known fixes skip it). Return `true` to
    ///     keep the typed word, e.g. because the system spell checker knows it and this 25k list does not.
    public func correction(
        for rawWord: String,
        intensity: AutocorrectIntensity = .balanced,
        previousWord: String? = nil,
        isProtected: (String) -> Bool = { _ in false }
    ) -> String? {
        // Index entries have at most 16 letters. Bound deletion work for long tokens.
        guard intensity != .off, !rawWord.isEmpty, rawWord.utf8.count <= 17 else { return nil }

        // Fast reject for numbers, URLs, paths, emails, handles, underscores, or non-ASCII text.
        var allASCII = true
        var hasUpper = false
        var allUpper = true
        var letterCount = 0
        for b in rawWord.utf8 {
            if b >= 0x80 {
                allASCII = false
                break
            }
            if (b >= 0x30 && b <= 0x39) || b == 0x2E || b == 0x2F || b == 0x40 || b == 0x5F {
                return nil
            }
            if b >= 0x41 && b <= 0x5A {
                hasUpper = true
                letterCount += 1
            } else if b >= 0x61 && b <= 0x7A {
                allUpper = false
                letterCount += 1
            } else {
                allUpper = false
            }
        }
        guard allASCII else { return nil }

        let lower = rawWord.lowercased()
        let isIgnored = Self.protectedSlang.contains(lower) ||
            ignoredWordsInSession.withLock { $0.contains(lower) } ||
            learnedWords.withLock { $0.contains(lower) }
        if isIgnored { return nil }

        // Skip ALL-CAPS acronyms unless it's a known typo like "TEH".
        // Ambiguous contraction/word pairs ("ID", "ILL", "LETS") always stay intact in ALL CAPS.
        if rawWord.count >= 2 && hasUpper && allUpper && letterCount == rawWord.utf8.count {
            if Self.literalWords.contains(lower) { return nil }
            if let mapped = Self.commonFixes[lower] {
                return mapped.uppercased()
            }
            return nil
        }

        // Context-aware contractions that are also real words ("ill"/"I'll", "id"/"I'd", "lets"/"let's").
        // Light mode leaves them untouched; Balanced/Aggressive fix them unless the preceding word signals literal use.
        if Self.literalWords.contains(lower) {
            guard intensity == .balanced || intensity == .aggressive else { return nil }
            if let prev = previousWord?.lowercased(),
               Self.literalContextBefore[lower]?.contains(prev) == true {
                return nil
            }
        }

        // Leave mixed-case names and non-English words intact.
        guard rawWord.dropFirst().allSatisfy({ !$0.isUppercase }),
              rawWord.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) else { return nil }

        // 1. Exact high-confidence typo & contraction fixes (including `i` → `I`, `im` → `I'm`, `dont` → `don't`).
        if let mapped = Self.commonFixes[lower] {
            let preserved = applyCase(of: rawWord, to: mapped)
            return preserved == rawWord ? nil : preserved
        }

        let byteCount = lower.utf8.count
        // Leave apostrophes and short abbreviations intact after exact contraction fixes.
        guard byteCount >= 3, !lower.utf8.contains(39) else { return nil }
        // Three identical letters at the end are deliberate stretching ("sooo"), not a typo of "solo".
        if Set(lower.utf8.suffix(3)).count == 1 { return nil }

        // Stack-copy lowercase bytes once for zero-allocation hashing & edit-distance scoring.
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(24, byteCount)) { (inputBuf) -> String? in
            var len = 0
            for b in lower.utf8 {
                inputBuf[len] = b
                len += 1
            }
            guard let inputBase = inputBuf.baseAddress else { return nil }
            let inputPtr = UnsafeBufferPointer(start: inputBase, count: len)

            // 2. Pin arena & scratch buffers once for zero-allocation lookups + DP scoring.
            return arena.withUnsafeBufferPointer { (arenaPtr) -> String? in
                guard let arenaBase = arenaPtr.baseAddress else { return nil }

                if findExactIndex(hash: Self.fnv1a48(inputPtr), base: inputBase, length: len, arenaBase: arenaBase) != nil {
                    return nil
                }

                // 3. SymSpell Symmetric Delete candidate lookup using zero-allocation binary search.
                var bestIdx: Int = -1
                var bestScore: Float = .greatestFiniteMagnitude
                let maxAllowedCost: Float
                let allowEdit2: Bool
                switch intensity {
                case .off:
                    return nil
                case .light:
                    maxAllowedCost = len <= 4 ? 0.88 : 1.15
                    allowEdit2 = false
                case .balanced:
                    maxAllowedCost = len <= 4 ? 1.04 : 1.65 // Just under swapping in a far key (1.05).
                    allowEdit2 = false
                case .aggressive:
                    // Keep edit-2 off short words (len <= 6) so names/usernames aren't rewritten (e.g. "sankew" -> "snake").
                    maxAllowedCost = len <= 4 ? 1.35 : (len <= 6 ? 1.55 : 2.05)
                    allowEdit2 = len >= 7 && len <= 15
                }

                let seenCap = allowEdit2 ? 128 : 64
                return withUnsafeTemporaryAllocation(of: Int32.self, capacity: seenCap) { seenBuf in
                    guard let seenBase = seenBuf.baseAddress else { return nil }
                    var seenCount = 0

                    return withUnsafeTemporaryAllocation(of: Float.self, capacity: 28 * 3) { dlScratch in
                        guard let dlBase = dlScratch.baseAddress else { return nil }

                        @inline(__always)
                        func hasSeen(_ cand: Int32) -> Bool {
                            for k in 0..<seenCount where seenBase[k] == cand { return true }
                            return false
                        }

                        @inline(__always)
                        func markSeen(_ cand: Int32) {
                            if seenCount < seenCap {
                                seenBase[seenCount] = cand
                                seenCount += 1
                            }
                        }

                        @inline(__always)
                        func evaluateCandidate(_ idx: Int, maxRank: Int = Int.max) {
                            guard idx < maxRank, freqBoosts[idx] >= 0 else { return }
                            let candStart = Int(offsets[idx])
                            let candLen = Int(lengths[idx])
                            // Cheap length-diff filter before computing edit distance.
                            let lenDiff = abs(len - candLen)
                            if lenDiff > (allowEdit2 ? 2 : 1) && !(intensity == .balanced && lenDiff == 2) { return }
                            let cost = Self.damerauLevenshteinBytes(
                                a: inputPtr.baseAddress!, aLen: len,
                                b: arenaBase + candStart, bLen: candLen,
                                maxCost: maxAllowedCost,
                                scratch: dlBase
                            )
                            guard cost <= maxAllowedCost else { return }
                            let score = cost - freqBoosts[idx] * 3
                            if score < bestScore {
                                bestScore = score
                                bestIdx = idx
                            }
                        }

                        // Helper to probe deleteTable for a 48-bit hash (caps hits per bucket to keep latency bounded).
                        @inline(__always)
                        func probeDeletes(hash: UInt64, maxHits: Int = 10, maxRank: Int = Int.max) {
                            let lowerBoundKey = hash << 16
                            var i = Self.lowerBound(in: deleteTable, key: lowerBoundKey)
                            let upperKey = lowerBoundKey | 0xFFFF
                            var checked = 0
                            while i < deleteTable.count && deleteTable[i] <= upperKey && checked < maxHits {
                                let candIdx = Int32(deleteTable[i] & 0xFFFF)
                                if !hasSeen(candIdx) {
                                    markSeen(candIdx)
                                    evaluateCandidate(Int(candIdx), maxRank: maxRank)
                                }
                                checked += 1
                                i += 1
                            }
                        }

                        // (a) input == delete(dictWord) (missing character in input)
                        probeDeletes(hash: Self.fnv1a48(inputPtr), maxHits: intensity == .aggressive ? 16 : 10)

                        // (b) delete(input) == dictWord (extra character) & delete(input) == delete(dictWord) (sub/transpose)
                        var prevDelHash: UInt64 = .max
                        for skip in 0..<len {
                            let delHash = Self.fnv1a48(base: inputBase, length: len, skip1: skip)
                            if delHash == prevDelHash { continue }
                            prevDelHash = delHash

                            if let exactIdx = findExactIndex(hash: delHash, base: inputBase, length: len, skip1: skip, arenaBase: arenaBase) {
                                let candIdx = Int32(exactIdx)
                                if !hasSeen(candIdx) {
                                    markSeen(candIdx)
                                    evaluateCandidate(exactIdx)
                                }
                            }
                            probeDeletes(hash: delHash, maxHits: intensity == .aggressive ? 16 : 10)
                        }

                        // (c) SymSpell LookupCompound-style missing-space splitting for lowercase words only when
                        //     no single-word correction was found (keeps proper nouns and typos intact).
                        //     Runs before the distance-2 sweep, which would delete one of the two words.
                        if bestIdx < 0 && !hasUpper && len >= 4 && len <= 16 && intensity != .light {
                            if let split = findCompoundSplit(bytes: inputBase, length: len, arenaBase: arenaBase) {
                                return split == rawWord || isProtected(rawWord) ? nil : split
                            }
                        }

                        // (d) Aggressive mode only: zero-extra-RAM edit-distance-2 sweep via 2-char input deletes
                        //     against our existing exact + delete-1 tables (restricted to top 10,000 common English words).
                        if allowEdit2 && (bestIdx < 0 || bestScore > 1.15) {
                            for s1 in 0..<(len - 1) {
                                for s2 in (s1 + 1)..<len {
                                    let h2 = Self.fnv1a48(base: inputBase, length: len, skip1: s1, skip2: s2)
                                    if let exact2 = findExactIndex(hash: h2, base: inputBase, length: len, skip1: s1, skip2: s2, arenaBase: arenaBase) {
                                        let candIdx = Int32(exact2)
                                        if !hasSeen(candIdx) {
                                            markSeen(candIdx)
                                            evaluateCandidate(exact2, maxRank: 10_000)
                                        }
                                    }
                                    probeDeletes(hash: h2, maxHits: 8, maxRank: 10_000)
                                }
                            }
                        }

                        // (e) Compact top-6,000 QWERTY-adjacent multi-typo fallback using first-byte CSR bucket
                        //     (10x–20x fewer cache misses than scanning all 6,000 words) for lowercase longer words.
                        //     Skips capitalized proper names so words like "Sanand" or "Pranav" are never mangled.
                        if bestIdx < 0, len >= 6, len <= 16, (intensity == .balanced || intensity == .aggressive),
                           rawWord.first?.isUppercase != true,
                           let firstByte = inputPtr.baseAddress?[0] {
                            let c0 = Int(firstByte) - 97
                            if c0 >= 0 && c0 < 26 {
                                let lo = Int(top6kFirstOffsets[c0])
                                let hi = Int(top6kFirstOffsets[c0 + 1])
                                // Below 2.1 in balanced mode, so two far keys never pass: "sanjay" is not "santa".
                                let fuzzyCap: Float = intensity == .aggressive ? min(2.35, Float(len) * 0.30) : min(2.0, Float(len) * 0.28)
                                for pos in lo..<hi {
                                    let idx = Int(top6kFirstWords[pos])
                                    let candLen = Int(lengths[idx])
                                    guard abs(len - candLen) <= 1 else { continue }
                                    let candStart = Int(offsets[idx])
                                    let cost = Self.damerauLevenshteinBytes(
                                        a: inputBase, aLen: len,
                                        b: arenaBase + candStart, bLen: candLen,
                                        maxCost: fuzzyCap,
                                        scratch: dlBase
                                    )
                                    guard cost <= fuzzyCap else { continue }
                                    let score = cost - freqBoosts[idx] * 2.2
                                    if score < bestScore {
                                        bestScore = score
                                        bestIdx = idx
                                    }
                                }
                            }
                        }

                        guard bestIdx >= 0 else { return nil }
                        let start = Int(offsets[bestIdx])
                        let count = Int(lengths[bestIdx])
                        var bestWord = String(decoding: arenaPtr[start..<(start + count)], as: UTF8.self)
                        // The list holds bare "cant" and "whats", so finish the job for typos of contractions.
                        if !Self.literalWords.contains(bestWord) { bestWord = Self.commonFixes[bestWord] ?? bestWord }
                        let preserved = applyCase(of: rawWord, to: bestWord)
                        return preserved == rawWord || isProtected(rawWord) ? nil : preserved
                    }
                }
            }
        }
    }

    // MARK: - Lookup Helpers
    /// SymSpell LookupCompound-style 2-word split for missed spaces (e.g. "fromthe" -> "from the").
    /// Requires both halves to be very common words (`idx < 1,200`, sum `< 700`) so compounds stay intact.
    private func findCompoundSplit(bytes: UnsafePointer<UInt8>, length: Int, arenaBase: UnsafePointer<UInt8>) -> String? {
        guard length >= 4 else { return nil }
        var bestScore = Int.max
        var bestLeft: Int = -1
        var bestRight: Int = -1
        let maxRank = 1_200

        for split in 2...(length - 2) {
            let leftBuf = UnsafeBufferPointer(start: bytes, count: split)
            let rightBuf = UnsafeBufferPointer(start: bytes + split, count: length - split)
            guard let lIdx = findExactIndex(hash: Self.fnv1a48(leftBuf), base: bytes, length: split, arenaBase: arenaBase),
                  lIdx < maxRank, freqBoosts[lIdx] >= 0,
                  let rIdx = findExactIndex(hash: Self.fnv1a48(rightBuf), base: bytes + split, length: length - split, arenaBase: arenaBase),
                  rIdx < maxRank, freqBoosts[rIdx] >= 0 else {
                continue
            }
            // Prefer splits where BOTH halves are very common (lower combined rank).
            let combined = lIdx + rIdx
            if combined < bestScore {
                bestScore = combined
                bestLeft = lIdx
                bestRight = rIdx
            }
        }
        guard bestLeft >= 0, bestRight >= 0, bestScore < 700 else { return nil }
        let lStart = Int(offsets[bestLeft])
        let lLen = Int(lengths[bestLeft])
        let rStart = Int(offsets[bestRight])
        let rLen = Int(lengths[bestRight])
        let leftStr = String(decoding: UnsafeBufferPointer(start: arenaBase + lStart, count: lLen), as: UTF8.self)
        let rightStr = String(decoding: UnsafeBufferPointer(start: arenaBase + rStart, count: rLen), as: UTF8.self)
        return "\(leftStr) \(rightStr)"
    }

    @inline(__always)
    private func findExactIndex(
        hash: UInt64,
        base: UnsafePointer<UInt8>,
        length: Int,
        skip1: Int = -1,
        skip2: Int = -1,
        arenaBase: UnsafePointer<UInt8>
    ) -> Int? {
        let targetLen = length - (skip1 >= 0 ? 1 : 0) - (skip2 >= 0 ? 1 : 0)
        guard targetLen > 0 else { return nil }
        let loKey = hash << 16
        let hiKey = loKey | 0xFFFF
        var i = Self.lowerBound(in: exactTable, key: loKey)
        while i < exactTable.count && exactTable[i] <= hiKey {
            let idx = Int(exactTable[i] & 0xFFFF)
            if Int(lengths[idx]) == targetLen {
                let start = Int(offsets[idx])
                var matched = true
                var src = 0
                for dst in 0..<targetLen {
                    while src == skip1 || src == skip2 { src += 1 }
                    if arenaBase[start + dst] != base[src] {
                        matched = false
                        break
                    }
                    src += 1
                }
                if matched { return idx }
            }
            i += 1
        }
        return nil
    }

    @inline(__always)
    private static func lowerBound(in sorted: [UInt64], key: UInt64) -> Int {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = lo &+ ((hi &- lo) >> 1)
            if sorted[mid] < key {
                lo = mid &+ 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    // MARK: - 48-bit FNV-1a Hash (Zero Allocation)
    @inline(__always)
    private static func fnv1a48(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        guard let base = bytes.baseAddress else { return 0xcbf29ce484222325 & 0x0000_FFFF_FFFF_FFFF }
        return fnv1a48(base: base, length: bytes.count)
    }

    @inline(__always)
    private static func fnv1a48(base: UnsafePointer<UInt8>, length: Int, skip1: Int = -1, skip2: Int = -1) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        var i = 0
        while i < length {
            if i != skip1 && i != skip2 {
                h ^= UInt64(base[i])
                h = h &* prime
            }
            i += 1
        }
        return h & 0x0000_FFFF_FFFF_FFFF
    }

    private func applyCase(of original: String, to replacement: String) -> String {
        if original.count >= 2 && original == original.uppercased() {
            return replacement.uppercased()
        }
        if replacement == "I" || replacement.hasPrefix("I'") || replacement.hasPrefix("I ") {
            return replacement
        }
        if let first = original.first, first.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    // MARK: - Zero-Allocation QWERTY-Weighted Damerau-Levenshtein (3 Rolling Rows + Row-Min Early Exit)
    @inline(__always)
    private static func damerauLevenshteinBytes(
        a: UnsafePointer<UInt8>, aLen: Int,
        b: UnsafePointer<UInt8>, bLen: Int,
        maxCost: Float,
        scratch: UnsafeMutablePointer<Float>
    ) -> Float {
        if aLen == 0 { return Float(bLen) }
        if bLen == 0 { return Float(aLen) }

        let stride = bLen + 1
        var rowPrev2 = scratch
        var rowPrev1 = scratch + stride
        var rowCurr = scratch + stride * 2

        for j in 0...bLen { rowPrev1[j] = Float(j) }
        var prevRowMin: Float = 0

        return qwertyDist.withUnsafeBufferPointer { qPtr in
            guard let qBase = qPtr.baseAddress else { return Float(max(aLen, bLen)) }
            for i in 1...aLen {
                let ai = a[i - 1]
                let aiPrev = i > 1 ? a[i - 2] : 0
                let ia = Int(ai) - 97
                let rowIsLetter = ia >= 0 && ia < 26
                let aiRow = rowIsLetter ? (qBase + ia * 26) : qBase
                let insertDup = (i > 1 && ai == aiPrev) ? Float(0.5) : Float(0.8)

                let row0 = Float(i)
                rowCurr[0] = row0
                var currRowMin = row0

                for j in 1...bLen {
                    let bj = b[j - 1]
                    let subCost: Float
                    if ai == bj {
                        subCost = 0.0
                    } else if rowIsLetter {
                        let ib = Int(bj) - 97
                        subCost = (ib >= 0 && ib < 26) ? aiRow[ib] : 1.0
                    } else {
                        subCost = 1.0
                    }
                    let delCost: Float = (j > 1 && bj == b[j - 2]) ? 0.5 : 0.65
                    var best = min(
                        // Extra letter, then missing letter. Doubling slips are the cheapest of each.
                        rowPrev1[j] + insertDup,
                        rowCurr[j - 1] + delCost,
                        rowPrev1[j - 1] + subCost
                    )
                    if i > 1 && j > 1 && ai == b[j - 2] && aiPrev == bj {
                        let trans = rowPrev2[j - 2] + 0.5
                        if trans < best { best = trans }
                    }
                    rowCurr[j] = best
                    if best < currRowMin { currRowMin = best }
                }

                // Mathematically safe early exit: future rows only read rowPrev1 & rowCurr,
                // and every edit cost is non-negative.
                if prevRowMin > maxCost && currRowMin > maxCost {
                    return maxCost + 1.0
                }
                prevRowMin = currRowMin

                // Rotate row pointers with zero copying.
                let tmp = rowPrev2
                rowPrev2 = rowPrev1
                rowPrev1 = rowCurr
                rowCurr = tmp
            }
            return rowPrev1[bLen]
        }
    }

    /// Completes `prefix` from the full list, most frequent first, using first-byte CSR bucket.
    public func completions(of prefix: String, limit: Int) -> [String] {
        let pLen = prefix.utf8.count
        guard limit > 0, pLen >= 2, pLen <= 16 else { return [] }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: pLen) { buf in
            var k = 0
            for b in prefix.utf8 {
                buf[k] = b
                k += 1
            }
            let c0 = Int(buf[0]) - 97
            guard c0 >= 0 && c0 < 26 else { return [] }
            let lo = Int(firstByteOffsets[c0])
            let hi = Int(firstByteOffsets[c0 + 1])
            var out: [String] = []
            out.reserveCapacity(limit)
            arena.withUnsafeBufferPointer { arenaPtr in
                guard let arenaBase = arenaPtr.baseAddress else { return }
                for pos in lo..<hi {
                    let i = Int(firstByteWords[pos])
                    let wLen = Int(lengths[i])
                    guard wLen > pLen else { continue }
                    let start = Int(offsets[i])
                    var matched = true
                    for j in 1..<pLen where arenaBase[start + j] != buf[j] {
                        matched = false
                        break
                    }
                    guard matched else { continue }
                    let word = String(decoding: arenaPtr[start..<(start + wLen)], as: UTF8.self)
                    // "didn" and "dont" are in the list, but should be offered as "didn't" and "don't".
                    out.append(Self.commonFixes[word] ?? word)
                    if out.count == limit { break }
                }
            }
            return out
        }
    }

    // MARK: - Contractions & High-Frequency Typos
    /// Common texting abbreviations & slang that must never be mangled by autocorrect.
    private static let protectedSlang: Set<String> = [
        "idk", "btw", "tbh", "fyi", "imo", "imho", "rn", "omg", "brb", "gtg",
        "plz", "pls", "ngl", "smh", "irl", "thx", "tysm", "lmk", "ttyl", "wya",
        "wyd", "hru", "tmr", "hmu", "abt", "bcs", "tbf", "idgaf", "highkey"
    ]

    /// Contractions without their apostrophe that are also ordinary words.
    private static let literalWords: Set<String> = ["id", "ill", "lets"]

    /// Preceding words that indicate literal usage of `literalWords` rather than a contraction.
    private static let literalContextBefore: [String: Set<String>] = [
        "ill": [
            "feel", "felt", "feels", "feeling", "was", "am", "is", "are", "were", "be", "been",
            "being", "very", "so", "too", "look", "looks", "looked", "seem", "seems", "seemed",
            "got", "get", "getting", "fall", "fell", "fallen", "taken", "mentally", "physically",
            "terminally", "seriously", "critically", "severely", "chronically", "gravely", "badly",
            "deathly", "violently"
        ],
        "id": [
            "my", "your", "his", "her", "our", "their", "the", "a", "an", "this", "that", "no",
            "any", "some", "each", "every", "photo", "user", "apple", "face", "touch", "caller",
            "student", "valid", "state", "fake", "new", "old", "same", "other", "unique", "order",
            "device", "session", "driver", "national", "tax", "gov", "government", "login", "email",
            "team", "bundle", "app", "doc", "document", "message", "client", "project", "account",
            "member", "customer", "employee", "transaction", "card", "number", "tag", "name"
        ],
        "lets": [
            "he", "she", "it", "who", "that", "this", "which", "someone", "anyone", "everyone",
            "nobody", "mom", "dad", "boss", "system", "ios", "app", "apple", "always", "never",
            "still", "just", "also", "only", "usually", "often", "sometimes", "rarely"
        ]
    ]

    /// Explicit, abusive or sensitive words that must not replace what someone typed.
    /// Typing them on purpose still works, and a swipe only yields them when no other word fits.
    static let neverSuggested: Set<String> = [
        "anal", "anus", "arse", "ass", "asses", "asshole", "assholes", "bastard", "bastards", "bitch", "bitches",
        "bitching", "blowjob", "blowjobs", "boner", "boob", "boobs", "bullshit", "chink", "clit", "clitoris", "cock",
        "cocks", "cocksucker", "coon", "crap", "cum", "cumming", "cums", "cumshot", "cumshots", "cunt", "cunts",
        "damn", "dick", "dickhead", "dicks", "dildo", "dildos", "dyke", "ejaculation", "erection", "erections", "fag", "faggot", "fags",
        "fuck", "fucked", "fucker", "fuckers", "fuckin", "fucking", "fucks", "gangbang", "gay", "genitals", "gook",
        "goddamn", "handjob", "handjobs", "hell", "hentai", "homo", "hooker", "hookers", "horny", "incest", "jizz", "kike",
        "masturbate", "masturbating", "masturbation", "milf", "milfs", "molest", "motherfucker", "motherfucking", "negro",
        "nigga", "niggas", "nigger", "niggers", "nipple", "nipples", "nude", "nudes", "orgasm", "orgasms", "orgies", "orgy", "paki",
        "pedo", "pedophile", "penis", "piss", "pissed", "pissing", "porn", "porno", "pornographic", "pornography", "prick", "pubic",
        "pussies", "pussy", "rape", "raped", "rapes", "raping", "rapist", "retard", "retarded", "rectum", "scrotum", "semen", "sex",
        "sexual", "sexy", "shit", "shits", "shitty", "slut", "sluts", "slutty", "sodomy", "spic", "sperm", "suicide", "testicles", "threesome",
        "threesomes", "tit", "tits", "titties", "titty", "tranny", "twat", "upskirt", "vagina", "vaginal", "viagra", "voyeur",
        "vulva", "wank", "wanker", "whore", "whores", "xxx"
    ]

    private static let commonFixes: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've", "ill": "I'll", "id": "I'd",
        "dont": "don't", "didnt": "didn't", "doesnt": "doesn't",
        "cant": "can't", "wont": "won't", "wouldnt": "wouldn't",
        "couldnt": "couldn't", "shouldnt": "shouldn't",
        "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't", "werent": "weren't",
        "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't",
        "youre": "you're", "theyre": "they're", "weve": "we've", "youve": "you've",
        "theyve": "they've", "whats": "what's", "thats": "that's", "theres": "there's",
        "whos": "who's", "lets": "let's", "hes": "he's", "shes": "she's",
        "teh": "the", "hte": "the", "adn": "and", "taht": "that", "wiht": "with",
        "waht": "what", "whcih": "which", "wich": "which", "yuor": "your", "thier": "their",
        "jsut": "just", "becuase": "because", "becasue": "because", "recieve": "receive",
        "beleive": "believe", "freind": "friend", "definately": "definitely", "definatly": "definitely",
        "seperate": "separate", "occured": "occurred", "tommorrow": "tomorrow", "tomorow": "tomorrow",
        "alwyas": "always", "proably": "probably", "probally": "probably", "probly": "probably",
        "definitly": "definitely", "literaly": "literally", "basicaly": "basically",
        "normaly": "normally", "usualy": "usually", "finaly": "finally", "diffrently": "differently",
        "relaly": "really",
        "realy": "really", "acutally": "actually", "actualy": "actually", "untill": "until",
        "thnaks": "thanks", "thansk": "thanks", "tpying": "typing", "keybord": "keyboard",
        "keybaord": "keyboard", "swpie": "swipe", "mesage": "message", "somthing": "something",
        "diffrent": "different", "improtant": "important", "intersting": "interesting",
        "adress": "address", "buisness": "business", "calender": "calendar", "completly": "completely",
        "enviroment": "environment", "experiance": "experience", "goverment": "government",
        "happned": "happened", "immediatly": "immediately", "independant": "independent",
        "knowlege": "knowledge", "neccessary": "necessary", "noticable": "noticeable",
        "occassion": "occasion", "orginal": "original", "peice": "piece", "posible": "possible",
        "prefered": "preferred", "reccomend": "recommend", "recomend": "recommend",
        "refrence": "reference", "remeber": "remember", "schedual": "schedule", "succesful": "successful",
        "suprise": "surprise", "truely": "truly", "useing": "using", "wierd": "weird", "writting": "writing",
        "bueatiful": "beautiful", "alot": "a lot", "ofcourse": "of course", "thankyou": "thank you",
        "inthe": "in the", "onthe": "on the", "tothe": "to the", "cantwait": "can't wait",
        "idont": "I don't", "didntknow": "didn't know",
        "i'm": "I'm", "i've": "I've", "i'll": "I'll", "i'd": "I'd", "icant": "I can't",
        "itll": "it'll", "thatll": "that'll", "theyll": "they'll", "youll": "you'll", "youd": "you'd",
        "theyd": "they'd", "hed": "he'd", "whod": "who'd", "wheres": "where's", "whens": "when's",
        "hows": "how's", "whys": "why's", "heres": "here's", "aint": "ain't", "yall": "y'all", "mustnt": "mustn't",
        "whatd": "what'd", "whered": "where'd", "howd": "how'd", "whenll": "when'll",
        "wherell": "where'll", "whatll": "what'll", "wholl": "who'll",
        "neednt": "needn't", "mightnt": "mightn't", "couldve": "could've", "wouldve": "would've",
        "shouldve": "should've", "mightve": "might've", "mustve": "must've", "didn": "didn't",
        "oclock": "o'clock", "maam": "ma'am", "dosent": "doesn't", "dosnt": "doesn't",
        "forthe": "for the", "bythe": "by the", "onmy": "on my", "inmy": "in my", "tobe": "to be",
        "itis": "it is", "willbe": "will be", "canyou": "can you", "allof": "all of", "howare": "how are",
        "infact": "in fact", "aswell": "as well", "aslong": "as long", "ihave": "I have", "iwill": "I will",
        "ithink": "I think", "iwas": "I was", "alittle": "a little", "afew": "a few", "noone": "no one",
        "tommorow": "tomorrow", "tommorro": "tomorrow", "definetly": "definitely", "defiantely": "definitely",
        "neccesary": "necessary", "basicly": "basically", "becuz": "because", "dissapear": "disappear",
        "dissapoint": "disappoint", "dissapointed": "disappointed", "restaraunt": "restaurant",
        "wensday": "Wednesday", "accidently": "accidentally", "camoflage": "camouflage", "mispell": "misspell",
        "occurance": "occurrence", "beggining": "beginning", "reccomended": "recommended",
        "maintainance": "maintenance", "happend": "happened", "prolly": "probably", "fourty": "forty",
        "collegue": "colleague"
    ]

    private static let extraValidWords: [String] = [
        "cannot", "nativekey", "apple", "iphone", "ipad", "ipados", "ios", "macos", "watchos", "icloud",
        "xcode", "swift", "swiftui", "kotlin", "github", "gitlab", "openai", "facebook", "macbook", "airplay",
        "airpods", "linkedin", "whatsapp", "instagram", "reddit", "discord", "youtube", "spotify", "netflix",
        "tiktok", "snapchat", "paypal", "gmail", "uber", "obsidian", "gemini", "testflight",
        "backend", "frontend", "readme", "fallback", "hotkey", "texting", "dataset", "onboard", "passcode",
        "roadmap", "runtime", "signup", "login", "logout", "testcase", "wellbeing", "whitespace", "worktree",
        "trackpad", "keycap", "toolbar", "tooltip", "checkbox", "dropdown", "sidebar", "endpoint", "filename",
        "username", "autofill", "popup", "podcast", "clipboard", "autocorrect", "symspell",
        "api", "cpu", "gpu", "css", "html", "sql", "json", "jpeg", "url", "urls", "yaml", "xml", "sdk",
        "cli", "vpn", "http", "https", "usb", "pdf", "tcp", "udp",
        "ok", "okay", "yeah", "yep", "nope", "nah", "lol", "lmao", "brb", "tbh", "imo", "idk",
        "omg", "bro", "brother", "dude", "yo", "hey", "hi", "hiya", "vibecoded", "vibe", "repo",
        "commit", "push", "pull", "branch", "merge", "fork", "pr", "screenshots", "wifi", "bluetooth",
        "emoji", "emojis", "spacebar", "backspace", "unpinned",
        // The bundled list has mostly British spellings, so add the common American ones.
        "mom", "moms", "math", "favorite", "favorites", "favorited", "theater", "theaters", "traveled", "traveling",
        "traveler", "travelers", "canceled", "canceling", "analyze", "analyzed", "analyzing", "offense", "defense",
        "aluminum", "cozy", "plow", "airplane", "airplanes", "donut", "donuts", "jewelry", "pajamas", "mustache",
        "neighbor", "neighbors", "neighborhood", "labeled", "modeling", "fulfill", "skeptical", "maneuver", "esophagus",
        "embarrass", "harass", "exaggerate", "misspelled", "misspell", "pastime", "occurrence", "camouflage",
        // Chat words the list lacks.
        "yay", "aww", "ugh", "hmm", "haha", "btw", "fyi", "aws", "yass", "lil", "whoops", "covid", "meme", "memes",
        "taco", "tacos", "pizzas", "cringe", "vibes", "selfie", "selfies", "texted", "hugged", "vlog", "vlogs",
        "gif", "gifs", "lmfao", "rofl", "smh", "ngl", "nvm", "irl", "dms", "fomo", "yolo", "sus", "bff", "bae", "meh",
        "cuz", "bruh", "vibing", "pls", "ppl", "msg", "vid", "vids", "omfg", "idc", "ily", "hbu", "hmu", "imho", "afk",
        "ofc", "obv", "rly", "okey", "geez", "jeez", "phew", "imma", "finna", "tryna", "lotta", "coulda", "woulda",
        "shoulda", "bougie", "crypto", "stoked", "hyped", "wifey", "haha", "yikes", "argh", "grr", "shh", "psst",
        "fiance", "fiancee", "vlogger", "vlog", "airpod", "ebike", "tshirt", "tshirts"
    ]
}
