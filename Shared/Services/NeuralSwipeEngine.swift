import Foundation
import CoreGraphics
import Accelerate
import CryptoKit

/// Pure-Swift + Apple Accelerate (`cblas_sgemm` / `vDSP` / `vForce`) neural swipe-typing decoder running
/// Destin Moss's **MIT-licensed `youcoded/swipe-typing`** (`SKNN` v1, `swipe-model.bin`, 2.0 MB).
///
/// Credits (see `THIRD_PARTY_NOTICES.md` & `Shared/Resources/Licenses/`):
/// - **Model & architecture**: *swipe-typing* / *OpenSwipe* by **Destin Moss**
///   (`https://huggingface.co/youcoded/swipe-typing`, `https://github.com/itsdestin/openswipe`, MIT License)
/// - **Training data**: **FUTO** public `swipe.futo.org` human swipe dataset (MIT License, Copyright 2025 FUTO)
/// - **Vocabulary & bigram reranking**: **SymSpell** by **Wolf Garbe** (MIT License)
///
/// Pipeline:
/// 1. Validates SHA-256 integrity, checked integer dimensions, and finite float weights on load.
/// 2. Arc-length resamples live touch trajectory `(x, y, t_ms)` to `T = 64` steps × 8 features
///    normalized over the live 26-key letter area (`0..1` coordinates, isotropic key-width units).
/// 3. Runs 2× Conv1D (96 ch, k=5, ReLU) → 2-layer BiGRU (128 hidden) → layout-agnostic Pointer Head
///    using reusable zero-allocation workspace buffers + vectorized `cblas_sgemm`, `vDSP`, `vvtanhf`, `vvexpf`.
/// 4. Decodes via collapsed-key trie CTC prefix beam search with partial top-K pruning and
///    150k bigram context reranking (`BigramLanguageModel`).
public final class NeuralSwipeEngine: @unchecked Sendable {
    public static let shared = NeuralSwipeEngine()
    public static let expectedSHA256 = "941272a7017229a73e07d1c0bd766757e739174db3a42fb622c26256b8c46110"
    private static let maxTraceSamples = 2048

    public struct TouchSample: Sendable {
        public let point: CGPoint
        public let timeMs: Double

        public init(point: CGPoint, timeMs: Double) {
            self.point = point
            self.timeMs = timeMs
        }
    }

    // MARK: - Model weights (SKNN v1)
    private struct ConvLayer {
        let cin: Int
        let cout: Int
        let w: [Float] // [k][cin][cout]
        let b: [Float] // [cout]
    }

    private struct GRUDir {
        let inDim: Int
        let wih: [Float] // [inDim][3H]
        let whh: [Float] // [H][3H]
        let bih: [Float] // [3H]
        let bhh: [Float] // [3H]
    }

    private let steps: Int
    private let kernel: Int
    private let hidden: Int
    private let layers: Int
    private let pointer: Int
    private let convs: [ConvLayer]
    private let dirs: [GRUDir]
    private let ptrA: [Float]      // [2H][P]
    private let ptrAb: [Float]     // [P]
    private let ptrB: [Float]      // [4][P]
    private let ptrBb: [Float]     // [P]
    private let ptrW: [Float]      // [P]
    private let ptrWb: Float
    private let blankW: [Float]    // [2H]
    private let blankB: Float

    public var isReady: Bool { steps > 0 }

    // MARK: - Flat-array collapsed-key trie lexicon (26 keys: a=0..z=25)
    private struct TrieNode {
        var firstChild: Int32 = -1
        var nextSibling: Int32 = -1
        var wordBegin: UInt32 = 0
        var wordEnd: UInt32 = 0
        var key: UInt8 = 0
        var bestFreq: UInt8 = 0
    }

    private struct LexWord {
        let text: String
        let lower: String
        let freq: UInt8
    }

    private let trieNodes: [TrieNode]
    private let lexWords: [LexWord]
    private let keyCount = 26

    // Reusable zero-allocation decode workspace (serialized under `decodeLock`).
    private let decodeLock = NSLock()
    private var stamp: [UInt32] = []
    private var slot: [Int32] = []
    private var generation: UInt32 = 0
    private var xsBuf: [Double] = []
    private var ysBuf: [Double] = []
    private var tsBuf: [Double] = []
    private var arcBuf: [Double] = []
    private var pxBuf: [Double] = []
    private var pyBuf: [Double] = []
    private var ptBuf: [Double] = []
    private var featsBuf: [Float] = []
    private var posXYBuf: [Float] = []
    private var keyFeatsBuf: [Float] = []
    private var convBufA: [Float] = []
    private var convBufB: [Float] = []
    private var giBuf: [Float] = []
    private var ghBuf: [Float] = []
    private var hBuf: [Float] = []
    private var layerOutBufA: [Float] = []
    private var layerOutBufB: [Float] = []
    private var projABuf: [Float] = []
    private var abBuf: [Float] = []
    private var keyBiasBuf: [Float] = []
    private var stepBiasBuf: [Float] = []
    private var gruNegRBuf: [Float] = []
    private var gruNegZBuf: [Float] = []
    private var gruRBuf: [Float] = []
    private var gruZBuf: [Float] = []
    private var gruNArgBuf: [Float] = []
    private var gruNBuf: [Float] = []
    private var gruTmpBuf: [Float] = []
    private var ptrArgBuf: [Float] = []
    private var ptrTanhBuf: [Float] = []
    private var ptrDotBuf: [Float] = []
    private var logProbsBuf: [Float] = []
    private var expRowBuf: [Float] = []
    private var beamsBuf: [Beam] = []
    private var nextBeamsBuf: [Beam] = []
    private var allowedBuf: [Bool] = []
    private var topIdxBuf: [Int] = []
    private var topValBuf: [Float] = []
    private var beamScoresBuf: [(score: Float, index: Int)] = []
    private var resultsBuf: [(word: String, score: Float)] = []

    private struct Beam {
        var node: Int32
        var pb: Float
        var pnb: Float
    }

    private init() {
        let loaded: (ParsedModel, [TrieNode], [LexWord])? = autoreleasepool {
            guard let url = Self.findModelURL(),
                  let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
                  Self.verifySHA256(bytes),
                  let parsed = Self.parseSKNN(bytes) else {
                return nil
            }
            let (nodes, words) = Self.buildLexicon()
            return (parsed, nodes, words)
        }
        guard let (parsed, nodes, words) = loaded else {
            self.steps = 0
            self.kernel = 0
            self.hidden = 0
            self.layers = 0
            self.pointer = 0
            self.convs = []
            self.dirs = []
            self.ptrA = []
            self.ptrAb = []
            self.ptrB = []
            self.ptrBb = []
            self.ptrW = []
            self.ptrWb = 0
            self.blankW = []
            self.blankB = 0
            self.trieNodes = []
            self.lexWords = []
            return
        }

        self.steps = parsed.steps
        self.kernel = parsed.kernel
        self.hidden = parsed.hidden
        self.layers = parsed.layers
        self.pointer = parsed.pointer
        self.convs = parsed.convs
        self.dirs = parsed.dirs
        self.ptrA = parsed.ptrA
        self.ptrAb = parsed.ptrAb
        self.ptrB = parsed.ptrB
        self.ptrBb = parsed.ptrBb
        self.ptrW = parsed.ptrW
        self.ptrWb = parsed.ptrWb
        self.blankW = parsed.blankW
        self.blankB = parsed.blankB

        self.trieNodes = nodes
        self.lexWords = words
        self.stamp = [UInt32](repeating: 0, count: nodes.count)
        self.slot = [Int32](repeating: 0, count: nodes.count)

        // Pre-allocate scratch buffers once so swipes allocate zero heap memory.
        let T = parsed.steps
        let H = parsed.hidden
        let P = parsed.pointer
        let K = 26
        let maxConvOut = parsed.convs.map(\.cout).max() ?? 96
        self.pxBuf = [Double](repeating: 0, count: T)
        self.pyBuf = [Double](repeating: 0, count: T)
        self.ptBuf = [Double](repeating: 0, count: T)
        self.featsBuf = [Float](repeating: 0, count: T * 8)
        self.posXYBuf = [Float](repeating: 0, count: T * 2)
        self.keyFeatsBuf = [Float](repeating: 0, count: K * 4)
        self.convBufA = [Float](repeating: 0, count: T * max(maxConvOut, 8))
        self.convBufB = [Float](repeating: 0, count: T * max(maxConvOut, 8))
        self.giBuf = [Float](repeating: 0, count: T * 3 * H)
        self.ghBuf = [Float](repeating: 0, count: 3 * H)
        self.hBuf = [Float](repeating: 0, count: H)
        self.layerOutBufA = [Float](repeating: 0, count: T * max(2 * H, maxConvOut))
        self.layerOutBufB = [Float](repeating: 0, count: T * max(2 * H, maxConvOut))
        self.projABuf = [Float](repeating: 0, count: T * P)
        self.abBuf = [Float](repeating: 0, count: P)
        self.keyBiasBuf = [Float](repeating: 0, count: K * P)
        self.stepBiasBuf = [Float](repeating: 0, count: P)
        self.gruNegRBuf = [Float](repeating: 0, count: H)
        self.gruNegZBuf = [Float](repeating: 0, count: H)
        self.gruRBuf = [Float](repeating: 0, count: H)
        self.gruZBuf = [Float](repeating: 0, count: H)
        self.gruNArgBuf = [Float](repeating: 0, count: H)
        self.gruNBuf = [Float](repeating: 0, count: H)
        self.gruTmpBuf = [Float](repeating: 0, count: H)
        self.ptrArgBuf = [Float](repeating: 0, count: K * P)
        self.ptrTanhBuf = [Float](repeating: 0, count: K * P)
        self.ptrDotBuf = [Float](repeating: 0, count: K)
        self.logProbsBuf = [Float](repeating: 0, count: T * (K + 1))
        self.expRowBuf = [Float](repeating: 0, count: K + 1)
        self.allowedBuf = [Bool](repeating: false, count: K)
        self.topIdxBuf = [Int](repeating: 0, count: 8)
        self.topValBuf = [Float](repeating: 0, count: 8)
        self.xsBuf.reserveCapacity(256)
        self.ysBuf.reserveCapacity(256)
        self.tsBuf.reserveCapacity(256)
        self.arcBuf.reserveCapacity(256)
        self.beamsBuf.reserveCapacity(96)
        self.nextBeamsBuf.reserveCapacity(384)
        self.beamScoresBuf.reserveCapacity(384)
        self.resultsBuf.reserveCapacity(96)
    }

    private static func findModelURL() -> URL? {
        if let url = Bundle.main.url(forResource: "swipe-model", withExtension: "bin") {
            return url
        }
        #if DEBUG || !os(iOS)
        let localCandidates = [
            URL(fileURLWithPath: "Shared/Resources/swipe-model.bin"),
            URL(fileURLWithPath: "swipe-model.bin"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("swipe-model.bin")
        ]
        return localCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
        #else
        return nil
        #endif
    }

    private static func verifySHA256(_ data: Data) -> Bool {
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return hex == expectedSHA256
    }

    /// Validates an arbitrary `SKNN` v1 model blob without crashing or throwing (used by security tests).
    public static func validateModelBytes(_ data: Data, verifyHash: Bool = false) -> Bool {
        if verifyHash && !verifySHA256(data) { return false }
        return parseSKNN(data) != nil
    }

    // MARK: - SKNN v1 Binary Parser (overflow-safe & finite-weight checked)
    private struct ParsedModel {
        let steps: Int, kernel: Int, hidden: Int, layers: Int, pointer: Int
        let convs: [ConvLayer]
        let dirs: [GRUDir]
        let ptrA: [Float], ptrAb: [Float], ptrB: [Float], ptrBb: [Float], ptrW: [Float], ptrWb: Float
        let blankW: [Float], blankB: Float
    }

    private static func checkedMul(_ a: Int, _ b: Int) -> Int? {
        let (res, overflow) = a.multipliedReportingOverflow(by: b)
        return (overflow || res < 0) ? nil : res
    }

    private static func parseSKNN(_ data: Data) -> ParsedModel? {
        guard data.count >= 44, data.count <= 32 * 1024 * 1024 else { return nil }
        return data.withUnsafeBytes { raw in
            guard raw[0] == 0x53, raw[1] == 0x4B, raw[2] == 0x4E, raw[3] == 0x4E else { return nil } // "SKNN"
            var pos = 4
            func readU32() -> UInt32? {
                guard pos + 4 <= raw.count else { return nil }
                let v = raw.loadUnaligned(fromByteOffset: pos, as: UInt32.self).littleEndian
                pos += 4
                return v
            }
            guard let version = readU32(), let dtype = readU32(), let steps = readU32(),
                  let fin = readU32(), let kf = readU32(), let nconv = readU32(),
                  let kernel = readU32(), let hidden = readU32(), let layers = readU32(),
                  let pointer = readU32() else { return nil }
            guard version == 1, dtype == 0, fin == 8, kf == 4,
                  steps >= 2 && steps <= 512, nconv <= 8,
                  kernel >= 1 && kernel <= 15 && kernel % 2 == 1,
                  hidden >= 1 && hidden <= 512, layers >= 1 && layers <= 4,
                  pointer >= 1 && pointer <= 256 else { return nil }

            func readFloats(_ count: Int) -> [Float]? {
                guard count >= 0, let byteCount = checkedMul(count, 4), pos <= raw.count - byteCount else { return nil }
                var out = [Float](repeating: 0, count: count)
                if byteCount > 0 {
                    let copied: Bool = out.withUnsafeMutableBytes { dst in
                        guard let base = raw.baseAddress, let dbase = dst.baseAddress else { return false }
                        memcpy(dbase, base.advanced(by: pos), byteCount)
                        return true
                    }
                    guard copied else { return nil }
                }
                // Reject poisoned NaN / Inf weights.
                for val in out where !val.isFinite { return nil }
                pos += byteCount
                return out
            }

            func transpose(_ m: [Float], rows: Int, cols: Int) -> [Float] {
                var t = [Float](repeating: 0, count: m.count)
                for r in 0..<rows {
                    let rowOff = r * cols
                    for c in 0..<cols {
                        t[c * rows + r] = m[rowOff + c]
                    }
                }
                return t
            }

            var chans: [Int] = []
            for _ in 0..<nconv {
                guard let ch = readU32(), ch > 0 && ch <= 1024 else { return nil }
                chans.append(Int(ch))
            }

            var convs: [ConvLayer] = []
            var cin = Int(fin)
            let kInt = Int(kernel)
            for cout in chans {
                guard let cc = checkedMul(cout, cin),
                      let wCount = checkedMul(cc, kInt),
                      let rawW = readFloats(wCount),
                      let b = readFloats(cout) else { return nil }
                var w = [Float](repeating: 0, count: rawW.count)
                for co in 0..<cout {
                    for ci in 0..<cin {
                        let srcBase = (co * cin + ci) * kInt
                        for k in 0..<kInt {
                            w[(k * cin + ci) * cout + co] = rawW[srcBase + k]
                        }
                    }
                }
                convs.append(ConvLayer(cin: cin, cout: cout, w: w, b: b))
                cin = cout
            }

            let hInt = Int(hidden)
            guard let h3 = checkedMul(3, hInt),
                  let h2 = checkedMul(2, hInt),
                  let whhCount = checkedMul(h3, hInt) else { return nil }
            var dirs: [GRUDir] = []
            var inDim = cin
            for _ in 0..<layers {
                guard let wihCount = checkedMul(h3, inDim) else { return nil }
                for _ in 0..<2 {
                    guard let wihRaw = readFloats(wihCount),
                          let whhRaw = readFloats(whhCount),
                          let bih = readFloats(h3),
                          let bhh = readFloats(h3) else { return nil }
                    dirs.append(GRUDir(
                        inDim: inDim,
                        wih: transpose(wihRaw, rows: h3, cols: inDim),
                        whh: transpose(whhRaw, rows: h3, cols: hInt),
                        bih: bih,
                        bhh: bhh
                    ))
                }
                inDim = h2
            }

            let pInt = Int(pointer)
            guard let aCount = checkedMul(pInt, h2),
                  let bCount = checkedMul(pInt, 4),
                  let aRaw = readFloats(aCount),
                  let ab = readFloats(pInt),
                  let bRaw = readFloats(bCount),
                  let bb = readFloats(pInt),
                  let w = readFloats(pInt),
                  let wb = readFloats(1),
                  let bw = readFloats(h2),
                  let bBias = readFloats(1),
                  pos == raw.count else { return nil }

            return ParsedModel(
                steps: Int(steps),
                kernel: kInt,
                hidden: hInt,
                layers: Int(layers),
                pointer: pInt,
                convs: convs,
                dirs: dirs,
                ptrA: transpose(aRaw, rows: pInt, cols: h2),
                ptrAb: ab,
                ptrB: transpose(bRaw, rows: pInt, cols: 4),
                ptrBb: bb,
                ptrW: w,
                ptrWb: wb[0],
                blankW: bw,
                blankB: bBias[0]
            )
        }
    }

    // MARK: - Collapsed-key Trie Lexicon (from SymSpell 25k + curated everyday words)
    private static func buildLexicon() -> ([TrieNode], [LexWord]) {
        struct Pending {
            let keys: [UInt8]
            let lower: String
            let text: String
            let freq: UInt8
        }

        let logMin: Float = 5.5
        let logMax: Float = 10.36
        let logSpan = logMax - logMin

        var pending: [Pending] = []
        pending.reserveCapacity(26_000)

        var seenWords = Set<String>()
        seenWords.reserveCapacity(26_000)

        SymSpellDictionary.forEachEntry { wordBuf, count in
            guard wordBuf.count >= 1, wordBuf.count <= 40 else { return }
            var keys: [UInt8] = []
            keys.reserveCapacity(wordBuf.count)
            for byte in wordBuf {
                let c: UInt8
                if byte >= 97 && byte <= 122 { c = byte - 97 }
                else if byte >= 65 && byte <= 90 { c = byte - 65 }
                else if byte == 39 || byte == 45 { continue }
                else { return }
                if keys.last != c { keys.append(c) }
            }
            guard !keys.isEmpty, let rawWord = String(bytes: wordBuf, encoding: .utf8) else { return }
            let lower = rawWord.lowercased()
            guard seenWords.insert(lower).inserted else { return }
            let logF = log10(max(1.0, Float(count)))
            let norm = max(0.0, min(1.0, (logF - logMin) / logSpan))
            let q = UInt8(max(1, min(255, Int(round(norm * 255.0)))))
            pending.append(Pending(keys: keys, lower: lower, text: lower, freq: q))
        }

        let contractionBoosts: [(String, UInt8)] = [
            ("i'm", 238), ("i'll", 218), ("i've", 215), ("i'd", 205),
            ("don't", 236), ("can't", 228), ("won't", 215), ("didn't", 220),
            ("isn't", 212), ("aren't", 198), ("wasn't", 206), ("weren't", 188),
            ("haven't", 200), ("hasn't", 190), ("couldn't", 204), ("wouldn't", 204),
            ("shouldn't", 192), ("that's", 226), ("it's", 238), ("he's", 210),
            ("she's", 208), ("we're", 216), ("they're", 218), ("you're", 226),
            ("you'll", 206), ("you've", 202), ("we'll", 204), ("let's", 212),
            ("what's", 206), ("there's", 212), ("here's", 195), ("who's", 185),
            ("doesn't", 214), ("ain't", 155)
        ]
        for (word, freq) in contractionBoosts {
            let keys = Self.collapsedKeys(word)
            if !keys.isEmpty, seenWords.insert(word).inserted {
                pending.append(Pending(keys: keys, lower: word, text: word, freq: freq))
            }
        }

        for word in SwipeTypingEngine.uniqueLexiconWords {
            let lower = word.lowercased()
            let keys = Self.collapsedKeys(lower)
            guard !keys.isEmpty, seenWords.insert(lower).inserted else { continue }
            pending.append(Pending(keys: keys, lower: lower, text: lower, freq: 115))
        }

        pending.sort { a, b in
            if a.keys != b.keys { return a.keys.lexicographicallyPrecedes(b.keys) }
            if a.freq != b.freq { return a.freq > b.freq }
            return a.lower < b.lower
        }

        var nodes: [TrieNode] = [TrieNode()]
        nodes.reserveCapacity(pending.count * 2)
        var words: [LexWord] = []
        words.reserveCapacity(pending.count)

        var path: [Int32] = [0]
        var lastChild: [Int32] = [-1]
        var prevKeys: [UInt8] = []

        for p in pending {
            var shared = 0
            let lim = min(prevKeys.count, p.keys.count)
            while shared < lim && prevKeys[shared] == p.keys[shared] { shared += 1 }
            path.removeSubrange((shared + 1)...)
            lastChild.removeSubrange((shared + 1)...)

            for d in shared..<p.keys.count {
                let id = Int32(nodes.count)
                var n = TrieNode()
                n.key = p.keys[d]
                nodes.append(n)
                let parent = Int(path[path.count - 1])
                if lastChild[lastChild.count - 1] < 0 {
                    nodes[parent].firstChild = id
                } else {
                    nodes[Int(lastChild[lastChild.count - 1])].nextSibling = id
                }
                lastChild[lastChild.count - 1] = id
                path.append(id)
                lastChild.append(-1)
            }

            let wordIdx = UInt32(words.count)
            words.append(LexWord(text: p.text, lower: p.lower, freq: p.freq))
            let termIdx = Int(path[path.count - 1])
            if nodes[termIdx].wordBegin == nodes[termIdx].wordEnd {
                nodes[termIdx].wordBegin = wordIdx
            }
            nodes[termIdx].wordEnd = wordIdx + 1
            for id in path {
                let ii = Int(id)
                if p.freq > nodes[ii].bestFreq { nodes[ii].bestFreq = p.freq }
            }
            prevKeys = p.keys
        }

        return (nodes, words)
    }

    @inline(__always)
    private static func collapsedKeys(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        for byte in s.utf8 {
            let c: UInt8
            if byte >= 97 && byte <= 122 { c = byte - 97 }
            else if byte >= 65 && byte <= 90 { c = byte - 65 }
            else if byte == 39 || byte == 45 { continue }
            else { return [] }
            if out.last != c { out.append(c) }
        }
        return out.count <= 40 ? out : []
    }

    // MARK: - Fast inline math
    @inline(__always)
    private static func fastExp(_ xIn: Float) -> Float {
        let x = xIn < -87.0 ? -87.0 : (xIn > 87.0 ? 87.0 : xIn)
        let t = x * 1.44269504089
        let n = (t + 12_582_912.0) - 12_582_912.0
        let r = (t - n) * 0.69314718056
        var p: Float = 1.0 / 720.0
        p = p * r + 1.0 / 120.0
        p = p * r + 1.0 / 24.0
        p = p * r + 1.0 / 6.0
        p = p * r + 0.5
        p = p * r + 1.0
        p = p * r + 1.0
        let bits = (Int32(n) + 127) << 23
        return p * Float(bitPattern: UInt32(bitPattern: bits))
    }

    @inline(__always)
    private static func sigmoid(_ x: Float) -> Float {
        1.0 / (1.0 + fastExp(-x))
    }

    @inline(__always)
    private static func fastTanh(_ x: Float) -> Float {
        1.0 - 2.0 / (fastExp(2.0 * x) + 1.0)
    }

    @inline(__always)
    private static func logAddExp(_ a: Float, _ b: Float) -> Float {
        let hi = max(a, b)
        let lo = min(a, b)
        let diff = lo - hi
        if diff < -16.0 { return hi }
        // Fast log1p(exp(diff)) for diff in [-16, 0] avoiding libm log1p call overhead.
        let e = fastExp(diff)
        let e2 = e * e
        return hi + (e - e2 * (0.5 - e * (0.33333334 - e * 0.25)))
    }

    // MARK: - Public Neural Decode API (zero per-swipe allocations)
    public func decode(
        samples: [TouchSample],
        keyFrames: [Character: CGRect],
        previousWord: String? = nil,
        maxResults: Int = 3
    ) -> [String] {
        guard isReady, samples.count >= 2, keyFrames.count >= 26, maxResults > 0 else { return [] }

        // Guard against adversarial oversized traces while preserving shape.
        let strideStep = max(1, (samples.count + Self.maxTraceSamples - 1) / Self.maxTraceSamples)

        // Compute tight letter-area bounding box (0..1 space matching training normalization).
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        var cxArr = [Float](repeating: 0, count: 26)
        var cyArr = [Float](repeating: 0, count: 26)
        var hwArr = [Float](repeating: 0, count: 26)
        var hhArr = [Float](repeating: 0, count: 26)

        for code in 97...122 {
            let ch = Character(UnicodeScalar(code)!)
            guard let rect = keyFrames[ch],
                  rect.minX.isFinite, rect.minY.isFinite, rect.width > 0, rect.height > 0 else { return [] }
            minX = min(minX, rect.minX)
            minY = min(minY, rect.minY)
            maxX = max(maxX, rect.maxX)
            maxY = max(maxY, rect.maxY)
        }
        let areaW = max(1.0, maxX - minX)
        let areaH = max(1.0, maxY - minY)
        let aspect = Float(areaH / areaW)
        guard aspect.isFinite, aspect > 0.05, aspect < 10.0 else { return [] }

        for i in 0..<26 {
            let ch = Character(UnicodeScalar(97 + i)!)
            guard let rect = keyFrames[ch] else { return [] }
            cxArr[i] = Float((rect.midX - minX) / areaW)
            cyArr[i] = Float((rect.midY - minY) / areaH)
            hwArr[i] = Float((rect.width * 0.5) / areaW)
            hhArr[i] = Float((rect.height * 0.5) / areaH)
        }

        // Median nearest-center distance (stack-sorted copy without allocation).
        var nearest = [Float](repeating: 0, count: 26)
        for i in 0..<26 {
            var best: Float = 1e9
            let cxi = cxArr[i], cyi = cyArr[i]
            for j in 0..<26 where i != j {
                let d = hypot(cxi - cxArr[j], cyi - cyArr[j])
                if d < best { best = d }
            }
            nearest[i] = best
        }
        nearest.sort()
        let u = 1.0 / max(1e-3, nearest[13])

        decodeLock.lock()
        defer { decodeLock.unlock() }

        xsBuf.removeAll(keepingCapacity: true)
        ysBuf.removeAll(keepingCapacity: true)
        tsBuf.removeAll(keepingCapacity: true)
        arcBuf.removeAll(keepingCapacity: true)

        let t0 = samples[0].timeMs
        let uD = Double(u)
        let aspectD = Double(aspect)
        var i = 0
        while i < samples.count {
            let s = samples[i]
            guard s.point.x.isFinite, s.point.y.isFinite, s.timeMs.isFinite else { return [] }
            let x = Double((s.point.x - minX) / areaW) * uD
            let y = Double((s.point.y - minY) / areaH) * uD * aspectD
            let t = max(0.0, s.timeMs - t0)
            xsBuf.append(x)
            ysBuf.append(y)
            tsBuf.append(t)
            if arcBuf.isEmpty {
                arcBuf.append(0)
            } else {
                let prevIdx = arcBuf.count - 1
                arcBuf.append(arcBuf[prevIdx] + hypot(x - xsBuf[prevIdx], y - ysBuf[prevIdx]))
            }
            i += strideStep
        }
        let n = xsBuf.count
        guard n >= 2 else { return [] }
        let totalLen = arcBuf[n - 1]
        if !totalLen.isFinite || totalLen < 0.35 { return [] }

        let T = steps
        var cursor = 1
        for j in 0..<T {
            let target = totalLen * Double(j) / Double(T - 1)
            while cursor < n - 1 && arcBuf[cursor] < target { cursor += 1 }
            let d = arcBuf[cursor] - arcBuf[cursor - 1]
            let f = d > 0 ? max(0.0, min(1.0, (target - arcBuf[cursor - 1]) / d)) : 1.0
            pxBuf[j] = xsBuf[cursor - 1] + f * (xsBuf[cursor] - xsBuf[cursor - 1])
            pyBuf[j] = ysBuf[cursor - 1] + f * (ysBuf[cursor] - ysBuf[cursor - 1])
            ptBuf[j] = tsBuf[cursor - 1] + f * (tsBuf[cursor] - tsBuf[cursor - 1])
        }

        let globLen = Float(log1p(totalLen) / 3.0)
        let invTM1 = 1.0 / Double(T - 1)
        for j in 0..<T {
            let dx = j > 0 ? pxBuf[j] - pxBuf[j - 1] : 0.0
            let dy = j > 0 ? pyBuf[j] - pyBuf[j - 1] : 0.0
            let dt = j > 0 ? max(0.0, ptBuf[j] - ptBuf[j - 1]) : 0.0
            let base = j * 8
            featsBuf[base + 0] = Float(pxBuf[j] / uD)
            featsBuf[base + 1] = Float(pyBuf[j] / (uD * aspectD))
            featsBuf[base + 2] = Float(dx)
            featsBuf[base + 3] = Float(dy)
            featsBuf[base + 4] = Float(log1p(dt) / 4.0)
            featsBuf[base + 5] = Float(Double(j) * invTM1)
            featsBuf[base + 6] = Float(hypot(dx, dy) * 0.5)
            featsBuf[base + 7] = globLen
            posXYBuf[j * 2 + 0] = Float(pxBuf[j])
            posXYBuf[j * 2 + 1] = Float(pyBuf[j])
        }

        for k in 0..<keyCount {
            keyFeatsBuf[k * 4 + 0] = cxArr[k] * u
            keyFeatsBuf[k * 4 + 1] = cyArr[k] * u * aspect
            keyFeatsBuf[k * 4 + 2] = 2.0 * hwArr[k] * u
            keyFeatsBuf[k * 4 + 3] = 2.0 * hhArr[k] * u * aspect
        }

        forwardLocked()
        return beamDecodeLocked(previousWord: previousWord, maxResults: min(maxResults, 10))
    }

    // MARK: - Zero-Allocation Vectorized Forward Pass (Accelerate)
    private func forwardLocked() {
        let T = steps
        let H = hidden
        let H2 = 2 * H
        let H3 = 3 * H
        let P = pointer
        let K = keyCount
        let pad = kernel / 2

        // Copy initial 8-channel features into convBufA.
        _ = convBufA.withUnsafeMutableBytes { dst in
            featsBuf.withUnsafeBytes { src in
                guard let d = dst.baseAddress, let s = src.baseAddress else { return 0 }
                memcpy(d, s, T * 8 * 4)
                return T * 8 * 4
            }
        }

        // 1. Conv1D stack (same padding, ReLU) alternating convBufA <-> convBufB.
        var useA = true
        var curCh = 8
        for conv in convs {
            let cout = conv.cout
            if useA {
                runConvLayer(conv, src: &convBufA, dst: &convBufB, T: T, curCh: curCh, cout: cout, pad: pad)
            } else {
                runConvLayer(conv, src: &convBufB, dst: &convBufA, T: T, curCh: curCh, cout: cout, pad: pad)
            }
            useA.toggle()
            curCh = cout
        }

        // Copy conv output into layerOutBufA as initial GRU input.
        let convOutCount = T * curCh
        _ = layerOutBufA.withUnsafeMutableBytes { dst in
            let copyFn: (UnsafeRawBufferPointer) -> Int = { src in
                guard let d = dst.baseAddress, let s = src.baseAddress else { return 0 }
                memcpy(d, s, convOutCount * 4)
                return convOutCount * 4
            }
            return useA ? convBufA.withUnsafeBytes(copyFn) : convBufB.withUnsafeBytes(copyFn)
        }

        // 2. Bidirectional GRU layers alternating layerOutBufA <-> layerOutBufB.
        var gruUseA = true
        for l in 0..<layers {
            if gruUseA {
                runBiGRULayer(l, src: &layerOutBufA, dst: &layerOutBufB, T: T, H: H, H2: H2, H3: H3)
            } else {
                runBiGRULayer(l, src: &layerOutBufB, dst: &layerOutBufA, T: T, H: H, H2: H2, H3: H3)
            }
            gruUseA.toggle()
        }

        // 3. Vectorized Pointer Head + vForce vvtanhf + vDSP log-softmax.
        if gruUseA {
            runPointerHead(src: &layerOutBufA, T: T, H2: H2, P: P, K: K)
        } else {
            runPointerHead(src: &layerOutBufB, T: T, H2: H2, P: P, K: K)
        }
    }

    private func runConvLayer(_ conv: ConvLayer, src: inout [Float], dst: inout [Float], T: Int, curCh: Int, cout: Int, pad: Int) {
        dst.withUnsafeMutableBufferPointer { dstBuf in
            conv.b.withUnsafeBufferPointer { bBuf in
                guard let dBase = dstBuf.baseAddress, let bBase = bBuf.baseAddress else { return }
                let rowBytes = cout * 4
                for t in 0..<T {
                    memcpy(dBase.advanced(by: t * cout), bBase, rowBytes)
                }
            }
            src.withUnsafeBufferPointer { srcBuf in
                conv.w.withUnsafeBufferPointer { wBuf in
                    guard let sBase = srcBuf.baseAddress, let wBase = wBuf.baseAddress, let dBase = dstBuf.baseAddress else { return }
                    for k in 0..<kernel {
                        let tDstStart = max(0, pad - k)
                        let tDstEnd = min(T, T + pad - k)
                        let m = tDstEnd - tDstStart
                        guard m > 0 else { continue }
                        let tSrcStart = tDstStart + k - pad
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasNoTrans,
                            Int32(m), Int32(cout), Int32(curCh),
                            1.0,
                            sBase.advanced(by: tSrcStart * curCh), Int32(curCh),
                            wBase.advanced(by: k * curCh * cout), Int32(cout),
                            1.0,
                            dBase.advanced(by: tDstStart * cout), Int32(cout)
                        )
                    }
                    var zero: Float = 0.0
                    vDSP_vthr(dBase, 1, &zero, dBase, 1, vDSP_Length(T * cout))
                }
            }
        }
    }

    private func runBiGRULayer(_ layerIdx: Int, src: inout [Float], dst: inout [Float], T: Int, H: Int, H2: Int, H3: Int) {
        var hInt32 = Int32(H)
        var one: Float = 1.0
        var negOne: Float = -1.0
        var zero: Float = 0.0
        let lenH = vDSP_Length(H)
        let h3Bytes = H3 * 4

        for d in 0..<2 {
            let dir = dirs[layerIdx * 2 + d]
            giBuf.withUnsafeMutableBufferPointer { giPtr in
                guard let gBase = giPtr.baseAddress else { return }
                dir.bih.withUnsafeBufferPointer { bPtr in
                    guard let bBase = bPtr.baseAddress else { return }
                    for t in 0..<T {
                        memcpy(gBase.advanced(by: t * H3), bBase, h3Bytes)
                    }
                }
                src.withUnsafeBufferPointer { aPtr in
                    dir.wih.withUnsafeBufferPointer { wPtr in
                        guard let aBase = aPtr.baseAddress, let wBase = wPtr.baseAddress else { return }
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasNoTrans,
                            Int32(T), Int32(H3), Int32(dir.inDim),
                            1.0, aBase, Int32(dir.inDim),
                            wBase, Int32(H3),
                            1.0, gBase, Int32(H3)
                        )
                    }
                }

                // Hoist ALL buffer locks outside the T=64 recurrence loop (eliminates ~1,280 exclusivity checks/swipe).
                dir.bhh.withUnsafeBufferPointer { bhhPtr in
                    dir.whh.withUnsafeBufferPointer { whhPtr in
                        hBuf.withUnsafeMutableBufferPointer { hPtr in
                            ghBuf.withUnsafeMutableBufferPointer { ghPtr in
                                dst.withUnsafeMutableBufferPointer { dstPtr in
                                    guard let bhhB = bhhPtr.baseAddress,
                                          let whhB = whhPtr.baseAddress,
                                          let hB = hPtr.baseAddress,
                                          let ghB = ghPtr.baseAddress,
                                          let dstB = dstPtr.baseAddress else { return }
                                    vDSP_vfill(&zero, hB, 1, lenH)

                                    for s in 0..<T {
                                        let t = d == 0 ? s : (T - 1 - s)
                                        memcpy(ghB, bhhB, h3Bytes)
                                        cblas_sgemv(
                                            CblasRowMajor, CblasTrans,
                                            Int32(H), Int32(H3),
                                            1.0, whhB, Int32(H3),
                                            hB, 1,
                                            1.0, ghB, 1
                                        )

                                        let giRow = gBase.advanced(by: t * H3)
                                        let dstRow = dstB.advanced(by: t * H2 + d * H)

                                        // r = sigmoid(gi[0..H] + gh[0..H])
                                        vDSP_vadd(giRow, 1, ghB, 1, &gruTmpBuf, 1, lenH)
                                        vDSP_vsmul(gruTmpBuf, 1, &negOne, &gruNegRBuf, 1, lenH)
                                        vvexpf(&gruRBuf, gruNegRBuf, &hInt32)
                                        vDSP_vsadd(gruRBuf, 1, &one, &gruRBuf, 1, lenH)
                                        vvrecf(&gruRBuf, gruRBuf, &hInt32)

                                        // z = sigmoid(gi[H..2H] + gh[H..2H])
                                        vDSP_vadd(giRow.advanced(by: H), 1, ghB.advanced(by: H), 1, &gruTmpBuf, 1, lenH)
                                        vDSP_vsmul(gruTmpBuf, 1, &negOne, &gruNegZBuf, 1, lenH)
                                        vvexpf(&gruZBuf, gruNegZBuf, &hInt32)
                                        vDSP_vsadd(gruZBuf, 1, &one, &gruZBuf, 1, lenH)
                                        vvrecf(&gruZBuf, gruZBuf, &hInt32)

                                        // n = tanh(gi[2H..3H] + r * gh[2H..3H])
                                        vDSP_vma(gruRBuf, 1, ghB.advanced(by: H2), 1, giRow.advanced(by: H2), 1, &gruNArgBuf, 1, lenH)
                                        vvtanhf(&gruNBuf, gruNArgBuf, &hInt32)

                                        // h = n + z * (h - n) vectorized via vDSP
                                        vDSP_vsub(gruNBuf, 1, hB, 1, &gruTmpBuf, 1, lenH)
                                        vDSP_vma(gruZBuf, 1, gruTmpBuf, 1, gruNBuf, 1, hB, 1, lenH)
                                        memcpy(dstRow, hB, H * 4)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func runPointerHead(src: inout [Float], T: Int, H2: Int, P: Int, K: Int) {
        projABuf.withUnsafeMutableBufferPointer { pPtr in
            guard let pBase = pPtr.baseAddress else { return }
            ptrAb.withUnsafeBufferPointer { bPtr in
                guard let bBase = bPtr.baseAddress else { return }
                let rowBytes = P * 4
                for t in 0..<T {
                    memcpy(pBase.advanced(by: t * P), bBase, rowBytes)
                }
            }
            src.withUnsafeBufferPointer { aPtr in
                ptrA.withUnsafeBufferPointer { wPtr in
                    guard let aBase = aPtr.baseAddress, let wBase = wPtr.baseAddress else { return }
                    cblas_sgemm(
                        CblasRowMajor, CblasNoTrans, CblasNoTrans,
                        Int32(T), Int32(P), Int32(H2),
                        1.0, aBase, Int32(H2),
                        wBase, Int32(P),
                        1.0, pBase, Int32(P)
                    )
                }
            }
        }

        // Factor invariant key terms ONCE per swipe instead of T * K = 1,664 times.
        for k in 0..<K {
            let kBase = k * 4
            let cx = keyFeatsBuf[kBase + 0]
            let cy = keyFeatsBuf[kBase + 1]
            let kw = keyFeatsBuf[kBase + 2]
            let kh = keyFeatsBuf[kBase + 3]
            let outOff = k * P
            for p in 0..<P {
                keyBiasBuf[outOff + p] = ptrBb[p] - cx * ptrB[p] - cy * ptrB[P + p] + kw * ptrB[2 * P + p] + kh * ptrB[3 * P + p]
            }
        }

        let kpCount = K * P
        var kpInt32 = Int32(kpCount)
        var kp1Int32 = Int32(K + 1)
        let lenP = vDSP_Length(P)
        let lenK = vDSP_Length(K)
        let lenK1 = vDSP_Length(K + 1)
        let lenH2 = vDSP_Length(H2)
        var wb = ptrWb

        // Hoist ALL pointer locks outside the T=64 timestep loop.
        src.withUnsafeBufferPointer { sPtr in
            blankW.withUnsafeBufferPointer { bwPtr in
                projABuf.withUnsafeBufferPointer { paPtr in
                    ptrB.withUnsafeBufferPointer { bPtr in
                        keyBiasBuf.withUnsafeBufferPointer { kbPtr in
                            ptrTanhBuf.withUnsafeMutableBufferPointer { tPtr in
                                ptrW.withUnsafeBufferPointer { wPtr in
                                    ptrDotBuf.withUnsafeMutableBufferPointer { dPtr in
                                        logProbsBuf.withUnsafeMutableBufferPointer { lpPtr in
                                            guard let sBase = sPtr.baseAddress,
                                                  let bwBase = bwPtr.baseAddress,
                                                  let paBase = paPtr.baseAddress,
                                                  let bBase = bPtr.baseAddress,
                                                  let kbBase = kbPtr.baseAddress,
                                                  let tBase = tPtr.baseAddress,
                                                  let wBase = wPtr.baseAddress,
                                                  let dBase = dPtr.baseAddress,
                                                  let lpBase = lpPtr.baseAddress else { return }
                                            let b1Base = bBase.advanced(by: P)

                                            for t in 0..<T {
                                                var blankDot: Float = 0
                                                vDSP_dotpr(sBase.advanced(by: t * H2), 1, bwBase, 1, &blankDot, lenH2)
                                                let rowBase = t * (K + 1)
                                                let rowPtr = lpBase.advanced(by: rowBase)
                                                rowPtr.pointee = blankDot + blankB

                                                var px = posXYBuf[t * 2]
                                                var py = posXYBuf[t * 2 + 1]
                                                vDSP_vsma(bBase, 1, &px, paBase.advanced(by: t * P), 1, &stepBiasBuf, 1, lenP)
                                                vDSP_vsma(b1Base, 1, &py, stepBiasBuf, 1, &stepBiasBuf, 1, lenP)

                                                ptrArgBuf.withUnsafeMutableBufferPointer { argPtr in
                                                    guard let argBase = argPtr.baseAddress else { return }
                                                    for k in 0..<K {
                                                        let off = k * P
                                                        vDSP_vadd(kbBase.advanced(by: off), 1, stepBiasBuf, 1, argBase.advanced(by: off), 1, lenP)
                                                    }
                                                }
                                                vvtanhf(tBase, ptrArgBuf, &kpInt32)
                                                cblas_sgemv(
                                                    CblasRowMajor, CblasNoTrans,
                                                    Int32(K), Int32(P),
                                                    1.0, tBase, Int32(P),
                                                    wBase, 1,
                                                    0.0, dBase, 1
                                                )
                                                vDSP_vsadd(dBase, 1, &wb, rowPtr.advanced(by: 1), 1, lenK)

                                                // Vectorized log-softmax row using vDSP + vvexpf.
                                                var mx: Float = 0
                                                vDSP_maxv(rowPtr, 1, &mx, lenK1)
                                                var negMx = -mx
                                                vDSP_vsadd(rowPtr, 1, &negMx, rowPtr, 1, lenK1)
                                                vvexpf(&expRowBuf, rowPtr, &kp1Int32)
                                                var sumExp: Float = 0
                                                vDSP_sve(expRowBuf, 1, &sumExp, lenK1)
                                                var negLogSum = -log(max(1e-30, sumExp))
                                                vDSP_vsadd(rowPtr, 1, &negLogSum, rowPtr, 1, lenK1)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - CTC Prefix Beam Search + Bigram Reranking (zero-alloc)
    private func beamDecodeLocked(previousWord: String?, maxResults: Int) -> [String] {
        let T = steps
        let K = keyCount
        let beamWidth = 48
        let keysPerStep = 8
        let lookahead: Float = 0.032
        let freqWeight: Float = 0.032
        let bigramBoost: Float = 1.65
        let negInf: Float = -1e30

        beamsBuf.removeAll(keepingCapacity: true)
        beamsBuf.append(Beam(node: 0, pb: 0, pnb: negInf))

        for t in 0..<T {
            let rowBase = t * (K + 1)

            // Fast partial top-8 selection (avoids full 26-element sort per timestep).
            for i in 0..<keysPerStep { topValBuf[i] = -1e30; topIdxBuf[i] = 0 }
            for k in 0..<K {
                let v = logProbsBuf[rowBase + 1 + k]
                if v > topValBuf[keysPerStep - 1] {
                    var pos = keysPerStep - 1
                    while pos > 0 && v > topValBuf[pos - 1] {
                        topValBuf[pos] = topValBuf[pos - 1]
                        topIdxBuf[pos] = topIdxBuf[pos - 1]
                        pos -= 1
                    }
                    topValBuf[pos] = v
                    topIdxBuf[pos] = k
                }
            }
            for k in 0..<K { allowedBuf[k] = false }
            for i in 0..<keysPerStep { allowedBuf[topIdxBuf[i]] = true }

            generation &+= 1
            if generation == 0 {
                for i in 0..<stamp.count { stamp[i] = 0 }
                generation = 1
            }
            let gen = generation
            nextBeamsBuf.removeAll(keepingCapacity: true)

            @inline(__always)
            func touch(_ node: Int32) -> Int {
                let idx = Int(node)
                if stamp[idx] != gen {
                    stamp[idx] = gen
                    slot[idx] = Int32(nextBeamsBuf.count)
                    nextBeamsBuf.append(Beam(node: node, pb: negInf, pnb: negInf))
                }
                return Int(slot[idx])
            }

            let blankLP = logProbsBuf[rowBase]
            for b in beamsBuf {
                let tot = Self.logAddExp(b.pb, b.pnb)
                let sameIdx = touch(b.node)
                nextBeamsBuf[sameIdx].pb = Self.logAddExp(nextBeamsBuf[sameIdx].pb, tot + blankLP)

                if b.node != 0 {
                    let nodeKey = Int(trieNodes[Int(b.node)].key)
                    let stay = b.pnb + logProbsBuf[rowBase + 1 + nodeKey]
                    nextBeamsBuf[sameIdx].pnb = Self.logAddExp(nextBeamsBuf[sameIdx].pnb, stay)
                }

                var child = trieNodes[Int(b.node)].firstChild
                while child >= 0 {
                    let ck = Int(trieNodes[Int(child)].key)
                    if allowedBuf[ck] {
                        let ci = touch(child)
                        nextBeamsBuf[ci].pnb = Self.logAddExp(nextBeamsBuf[ci].pnb, tot + logProbsBuf[rowBase + 1 + ck])
                    }
                    child = trieNodes[Int(child)].nextSibling
                }
            }

            if nextBeamsBuf.count > beamWidth {
                beamScoresBuf.removeAll(keepingCapacity: true)
                for i in 0..<nextBeamsBuf.count {
                    let b = nextBeamsBuf[i]
                    let sc = Self.logAddExp(b.pb, b.pnb) + lookahead * Float(trieNodes[Int(b.node)].bestFreq)
                    beamScoresBuf.append((sc, i))
                }
                beamScoresBuf.sort { $0.score > $1.score }
                beamsBuf.removeAll(keepingCapacity: true)
                for i in 0..<beamWidth {
                    beamsBuf.append(nextBeamsBuf[beamScoresBuf[i].index])
                }
            } else {
                swap(&beamsBuf, &nextBeamsBuf)
            }
        }

        let prevLower = (previousWord?.count ?? 0) <= 40 ? previousWord?.lowercased() : nil
        let hasPrev = (prevLower?.isEmpty == false)
        resultsBuf.removeAll(keepingCapacity: true)

        for b in beamsBuf {
            let n = trieNodes[Int(b.node)]
            guard n.wordBegin < n.wordEnd else { continue }
            let ctc = Self.logAddExp(b.pb, b.pnb)
            for wi in n.wordBegin..<n.wordEnd {
                let lw = lexWords[Int(wi)]
                var score = ctc + freqWeight * Float(lw.freq)
                if hasPrev, let prev = prevLower {
                    let bg = BigramLanguageModel.shared.normalizedScore(previousWord: prev, word: lw.lower)
                    if bg > 0 { score += bigramBoost * bg }
                }
                resultsBuf.append((lw.text, score))
            }
        }

        resultsBuf.sort { $0.score > $1.score }
        var out: [String] = []
        out.reserveCapacity(maxResults)
        for item in resultsBuf {
            if !out.contains(item.word) {
                out.append(item.word)
                if out.count >= maxResults { break }
            }
        }
        return out
    }
}
