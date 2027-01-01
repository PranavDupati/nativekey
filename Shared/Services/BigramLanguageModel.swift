import Foundation

/// Zero-copy, memory-mapped 150,000-entry English bigram language model packed from
/// Wolf Garbe's official SymSpell `frequency_bigramdictionary_en_243_342.txt` (MIT License).
///
/// Format (`Shared/Resources/bigrams_en.bin`, ~1.14 MB, little-endian):
/// - Header (20 bytes): `"NKBG"`, `version: UInt32 (1)`, `count: UInt32`, `minLog: Float`, `maxLog: Float`
/// - Records (`count * 8` bytes, sorted by `hash52`): `(hash52 << 12) | quantizedLog12`
///
/// Provides O(log N) allocation-free UTF-8 bigram lookups for BOTH context-aware autocorrect
/// and neural swipe beam reranking (~17 integer comparisons per lookup, < 0.001 ms).
public final class BigramLanguageModel: Sendable {
    public static let shared = BigramLanguageModel()

    private let data: Data?
    private let count: Int
    private let minLog: Float
    private let maxLog: Float
    private let headerBytes = 20

    public var loadedBigramCount: Int { count }

    private init() {
        let url = Self.findResourceURL()
        guard let url,
              let mapped = try? Data(contentsOf: url, options: .mappedIfSafe),
              mapped.count >= 20 else {
            self.data = nil
            self.count = 0
            self.minLog = 0
            self.maxLog = 0
            return
        }

        let validHeader: (Int, Float, Float)? = mapped.withUnsafeBytes { raw in
            guard raw.count >= 20 else { return nil }
            let m0 = raw[0], m1 = raw[1], m2 = raw[2], m3 = raw[3]
            guard m0 == 0x4E, m1 == 0x4B, m2 == 0x42, m3 == 0x47 else { return nil } // "NKBG"
            let version = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian
            let cnt = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian)
            guard version == 1, cnt > 0, raw.count >= 20 + cnt * 8 else { return nil }
            let lo = Float(bitPattern: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian)
            let hi = Float(bitPattern: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian)
            return (cnt, lo, hi)
        }

        if let (cnt, lo, hi) = validHeader {
            self.data = mapped
            self.count = cnt
            self.minLog = lo
            self.maxLog = hi
        } else {
            self.data = nil
            self.count = 0
            self.minLog = 0
            self.maxLog = 0
        }
    }

    public static func validateBytes(_ data: Data) -> Bool {
        guard data.count >= 20, data.count <= 16 * 1024 * 1024 else { return false }
        return data.withUnsafeBytes { raw in
            guard raw[0] == 0x4E, raw[1] == 0x4B, raw[2] == 0x42, raw[3] == 0x47 else { return false }
            let version = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian
            let cnt = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian)
            let (tableBytes, overflow) = cnt.multipliedReportingOverflow(by: 8)
            guard version == 1, cnt > 0, cnt <= 1_000_000, !overflow, raw.count == 20 + tableBytes else { return false }
            let lo = Float(bitPattern: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian)
            let hi = Float(bitPattern: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian)
            return lo.isFinite && hi.isFinite && hi >= lo
        }
    }

    private static func findResourceURL() -> URL? {
        if let url = Bundle.main.url(forResource: "bigrams_en", withExtension: "bin") {
            return url
        }
        #if DEBUG || !os(iOS)
        let localCandidates = [
            URL(fileURLWithPath: "Shared/Resources/bigrams_en.bin"),
            URL(fileURLWithPath: "bigrams_en.bin"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("bigrams_en.bin")
        ]
        return localCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
        #else
        return nil
        #endif
    }

    /// Returns normalized bigram strength in `0.0...1.0` (`0.0` if pair is unseen).
    @inline(__always)
    public func normalizedScore(previousWord: String, word: String) -> Float {
        let q = lookupQuantized(previousWord: previousWord, word: word)
        return q == 0 ? 0.0 : Float(q) / 4095.0
    }

    /// Returns approximate natural-log bigram count (`nil` if unseen).
    @inline(__always)
    public func logCount(previousWord: String, word: String) -> Float? {
        let q = lookupQuantized(previousWord: previousWord, word: word)
        guard q > 0 else { return nil }
        return minLog + (Float(q) / 4095.0) * (maxLog - minLog)
    }

    @inline(__always)
    private func lookupQuantized(previousWord: String, word: String) -> UInt16 {
        guard count > 0, let data,
              !previousWord.isEmpty, previousWord.utf8.count <= 64,
              !word.isEmpty, word.utf8.count <= 64 else { return 0 }
        let targetHash = Self.fnv52Pair(previousWord, word)
        return data.withUnsafeBytes { raw in
            var lo = 0
            var hi = count - 1
            while lo <= hi {
                let mid = (lo + hi) >> 1
                let entry = raw.loadUnaligned(fromByteOffset: headerBytes + mid * 8, as: UInt64.self).littleEndian
                let key = entry >> 12
                if key == targetHash {
                    return UInt16(entry & 0x0FFF)
                } else if key < targetHash {
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            return 0
        }
    }

    @inline(__always)
    private static func fnv52Pair(_ a: String, _ b: String) -> UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        for byte in a.utf8 {
            let lower = (byte >= 65 && byte <= 90) ? byte &+ 32 : byte
            h = (h ^ UInt64(lower)) &* prime
        }
        h = (h ^ 0) &* prime
        for byte in b.utf8 {
            let lower = (byte >= 65 && byte <= 90) ? byte &+ 32 : byte
            h = (h ^ UInt64(lower)) &* prime
        }
        h ^= (h >> 52)
        return h & ((1 << 52) - 1)
    }
}
