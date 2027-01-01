import Foundation
import CoreGraphics
import Accelerate

/// Pure-Swift + Apple Accelerate (`cblas_sgemm` / `vDSP`) neural swipe-typing decoder running
/// Destin Moss's **MIT-licensed `youcoded/swipe-typing`** (`SKNN` v1, `swipe-model.bin`, 2.0 MB).
///
/// Credits (see `THIRD_PARTY_NOTICES.md` & `Shared/Resources/Licenses/`):
/// - **Model & architecture**: *swipe-typing* / *OpenSwipe* by **Destin Moss**
///   (`https://huggingface.co/youcoded/swipe-typing`, `https://github.com/itsdestin/openswipe`, MIT License)
/// - **Training data**: **FUTO** public `swipe.futo.org` human swipe dataset (MIT License, Copyright 2025 FUTO)
/// - **Vocabulary & bigram reranking**: **SymSpell** by **Wolf Garbe** (MIT License)
///
/// Pipeline:
/// 1. Arc-length resamples live touch trajectory `(x, y, t_ms)` to `T = 64` steps × 8 features
///    normalized over the live 26-key letter area (`0..1` coordinates, isotropic key-width units).
/// 2. Runs 2× Conv1D (96 ch, k=5, ReLU) → 2-layer BiGRU (128 hidden) → layout-agnostic Pointer Head
///    using `cblas_sgemm` on Apple Silicon hardware SIMD/AMX units (zero ML framework overhead!).
/// 3. Decodes via CTC prefix beam search over a collapsed-key trie of 25,000 English words with
///    calibrated log-frequency priors and **150k bigram context reranking** (`BigramLanguageModel`).
public final class NeuralSwipeEngine: @unchecked Sendable {
    public static let shared = NeuralSwipeEngine()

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
        let freq: UInt8 // AOSP-style 0..255 log frequency
    }

    private let trieNodes: [TrieNode]
    private let lexWords: [LexWord]
    private let keyCount = 26

    // Precomputed reusable beam-search lock (serializes tiny ~1.5 ms decode without allocations)
    private let decodeLock = NSLock()
    private var stamp: [UInt32] = []
    private var slot: [Int32] = []
    private var generation: UInt32 = 0

    private init() {
        guard let url = Self.findModelURL(),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let parsed = Self.parseSKNN(bytes) else {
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

        let (nodes, words) = Self.buildLexicon()
        self.trieNodes = nodes
        self.lexWords = words
        self.stamp = [UInt32](repeating: 0, count: nodes.count)
        self.slot = [Int32](repeating: 0, count: nodes.count)
    }

    private static func findModelURL() -> URL? {
        if let url = Bundle.main.url(forResource: "swipe-model", withExtension: "bin") {
            return url
        }
        let localCandidates = [
            URL(fileURLWithPath: "Shared/Resources/swipe-model.bin"),
            URL(fileURLWithPath: "swipe-model.bin"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("swipe-model.bin")
        ]
        return localCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
    }

    // MARK: - SKNN v1 Binary Parser
    private struct ParsedModel {
        let steps: Int, kernel: Int, hidden: Int, layers: Int, pointer: Int
        let convs: [ConvLayer]
        let dirs: [GRUDir]
        let ptrA: [Float], ptrAb: [Float], ptrB: [Float], ptrBb: [Float], ptrW: [Float], ptrWb: Float
        let blankW: [Float], blankB: Float
    }

    private static func parseSKNN(_ data: Data) -> ParsedModel? {
        guard data.count >= 44 else { return nil }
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
                let bytes = count * 4
                guard count >= 0, pos + bytes <= raw.count else { return nil }
                var out = [Float](repeating: 0, count: count)
                out.withUnsafeMutableBytes { dst in
                    if let base = raw.baseAddress, let dbase = dst.baseAddress {
                        memcpy(dbase, base.advanced(by: pos), bytes)
                    }
                }
                pos += bytes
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
                guard let rawW = readFloats(cout * cin * kInt),
                      let b = readFloats(cout) else { return nil }
                // Exported [cout][cin][k] -> runner wants [k][cin][cout] for contiguous SGEMM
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
            var dirs: [GRUDir] = []
            var inDim = cin
            for _ in 0..<layers {
                for _ in 0..<2 {
                    guard let wihRaw = readFloats(3 * hInt * inDim),
                          let whhRaw = readFloats(3 * hInt * hInt),
                          let bih = readFloats(3 * hInt),
                          let bhh = readFloats(3 * hInt) else { return nil }
                    dirs.append(GRUDir(
                        inDim: inDim,
                        wih: transpose(wihRaw, rows: 3 * hInt, cols: inDim),
                        whh: transpose(whhRaw, rows: 3 * hInt, cols: hInt),
                        bih: bih,
                        bhh: bhh
                    ))
                }
                inDim = 2 * hInt
            }

            let pInt = Int(pointer)
            guard let aRaw = readFloats(pInt * 2 * hInt),
                  let ab = readFloats(pInt),
                  let bRaw = readFloats(pInt * 4),
                  let bb = readFloats(pInt),
                  let w = readFloats(pInt),
                  let wb = readFloats(1),
                  let bw = readFloats(2 * hInt),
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
                ptrA: transpose(aRaw, rows: pInt, cols: 2 * hInt),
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
            guard !keys.isEmpty else { return }
            guard let rawWord = String(bytes: wordBuf, encoding: .utf8) else { return }
            let lower = rawWord.lowercased()
            guard seenWords.insert(lower).inserted else { return }
            let logF = log10(max(1.0, Float(count)))
            let norm = max(0.0, min(1.0, (logF - logMin) / logSpan))
            let q = UInt8(max(1, min(255, Int(round(norm * 255.0)))))
            pending.append(Pending(keys: keys, lower: lower, text: lower, freq: q))
        }

        // Ensure common contractions & curated words exist in the swipe lexicon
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

        var nodes: [TrieNode] = [TrieNode()] // root at 0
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
        if lo <= -1e29 { return hi }
        return hi + log1p(fastExp(lo - hi))
    }

    // MARK: - Public Neural Decode API
    public func decode(
        samples: [TouchSample],
        keyFrames: [Character: CGRect],
        previousWord: String? = nil,
        maxResults: Int = 3
    ) -> [String] {
        guard isReady, samples.count >= 2, keyFrames.count >= 26 else { return [] }

        // Compute tight letter-area bounding box (0..1 space matching training normalization).
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        var centers: [(cx: Float, cy: Float, hw: Float, hh: Float)] = []
        centers.reserveCapacity(26)

        for code in 97...122 {
            let ch = Character(UnicodeScalar(code)!)
            guard let rect = keyFrames[ch] else { return [] }
            minX = min(minX, rect.minX)
            minY = min(minY, rect.minY)
            maxX = max(maxX, rect.maxX)
            maxY = max(maxY, rect.maxY)
        }
        let areaW = max(1.0, maxX - minX)
        let areaH = max(1.0, maxY - minY)
        let aspect = Float(areaH / areaW)

        for code in 97...122 {
            let ch = Character(UnicodeScalar(code)!)
            guard let rect = keyFrames[ch] else { return [] }
            let cx = Float((rect.midX - minX) / areaW)
            let cy = Float((rect.midY - minY) / areaH)
            let hw = Float((rect.width * 0.5) / areaW)
            let hh = Float((rect.height * 0.5) / areaH)
            centers.append((cx, cy, hw, hh))
        }

        // Key pitch unit = 1 / median nearest-center distance (exact match to SwipeLayout.unit()).
        var nearest: [Float] = []
        nearest.reserveCapacity(26)
        for i in 0..<26 {
            var best: Float = 1e9
            for j in 0..<26 where i != j {
                let d = hypot(centers[i].cx - centers[j].cx, centers[i].cy - centers[j].cy)
                if d < best { best = d }
            }
            nearest.append(best)
        }
        nearest.sort()
        let u = 1.0 / max(1e-3, nearest[nearest.count / 2])

        // Arc-length resample trace to T = 64 steps × 8 features
        let n = samples.count
        var xs = [Double](repeating: 0, count: n)
        var ys = [Double](repeating: 0, count: n)
        var ts = [Double](repeating: 0, count: n)
        var arc = [Double](repeating: 0, count: n)
        let t0 = samples[0].timeMs
        let uD = Double(u)
        let aspectD = Double(aspect)
        for i in 0..<n {
            xs[i] = Double((samples[i].point.x - minX) / areaW) * uD
            ys[i] = Double((samples[i].point.y - minY) / areaH) * uD * aspectD
            ts[i] = max(0.0, samples[i].timeMs - t0)
            if i > 0 {
                arc[i] = arc[i - 1] + hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1])
            }
        }
        let totalLen = arc[n - 1]
        if totalLen < 0.35 { return [] }

        let T = steps
        var px = [Double](repeating: 0, count: T)
        var py = [Double](repeating: 0, count: T)
        var pt = [Double](repeating: 0, count: T)
        var cursor = 1
        for j in 0..<T {
            let target = totalLen * Double(j) / Double(T - 1)
            while cursor < n - 1 && arc[cursor] < target { cursor += 1 }
            let d = arc[cursor] - arc[cursor - 1]
            let f = d > 0 ? max(0.0, min(1.0, (target - arc[cursor - 1]) / d)) : 1.0
            px[j] = xs[cursor - 1] + f * (xs[cursor] - xs[cursor - 1])
            py[j] = ys[cursor - 1] + f * (ys[cursor] - ys[cursor - 1])
            pt[j] = ts[cursor - 1] + f * (ts[cursor] - ts[cursor - 1])
        }

        var feats = [Float](repeating: 0, count: T * 8)
        var posXY = [Float](repeating: 0, count: T * 2)
        let globLen = Float(log1p(totalLen) / 3.0)
        for j in 0..<T {
            let dx = j > 0 ? px[j] - px[j - 1] : 0.0
            let dy = j > 0 ? py[j] - py[j - 1] : 0.0
            let dt = j > 0 ? max(0.0, pt[j] - pt[j - 1]) : 0.0
            let base = j * 8
            feats[base + 0] = Float(px[j] / uD)
            feats[base + 1] = Float(py[j] / (uD * aspectD))
            feats[base + 2] = Float(dx)
            feats[base + 3] = Float(dy)
            feats[base + 4] = Float(log1p(dt) / 4.0)
            feats[base + 5] = Float(Double(j) / Double(T - 1))
            feats[base + 6] = Float(hypot(dx, dy) / 2.0)
            feats[base + 7] = globLen
            posXY[j * 2 + 0] = Float(px[j])
            posXY[j * 2 + 1] = Float(py[j])
        }

        var keyFeats = [Float](repeating: 0, count: keyCount * 4)
        for k in 0..<keyCount {
            keyFeats[k * 4 + 0] = centers[k].cx * u
            keyFeats[k * 4 + 1] = centers[k].cy * u * aspect
            keyFeats[k * 4 + 2] = 2.0 * centers[k].hw * u
            keyFeats[k * 4 + 3] = 2.0 * centers[k].hh * u * aspect
        }

        // Forward pass -> logProbs [T][27]
        let logProbs = forward(feats: feats, posXY: posXY, keyFeats: keyFeats)
        return beamDecode(logProbs: logProbs, previousWord: previousWord, maxResults: maxResults)
    }

    // MARK: - Neural Forward Pass (Accelerate cblas_sgemm)
    private func forward(feats: [Float], posXY: [Float], keyFeats: [Float]) -> [Float] {
        let T = steps
        let H = hidden
        let P = pointer
        let K = keyCount
        let pad = kernel / 2

        // 1. Conv1D stack (same padding, ReLU)
        var cur = feats
        var curCh = 8
        for conv in convs {
            let cout = conv.cout
            var nxt = [Float](repeating: 0, count: T * cout)
            nxt.withUnsafeMutableBufferPointer { dst in
                conv.b.withUnsafeBufferPointer { bPtr in
                    for t in 0..<T {
                        _ = memcpy(dst.baseAddress!.advanced(by: t * cout), bPtr.baseAddress!, cout * 4)
                    }
                }
            }
            for k in 0..<kernel {
                // Reference: for t in 0..<T, tt = t + k - pad; o[t] += cur[tt] * w[k]
                let tDstStart = max(0, pad - k)
                let tDstEnd = min(T, T + pad - k)
                let m = tDstEnd - tDstStart
                guard m > 0 else { continue }
                let tSrcStart = tDstStart + k - pad
                // nxt[tDstStart...] += cur[tSrcStart...] * w[k]
                cur.withUnsafeBufferPointer { aPtr in
                    conv.w.withUnsafeBufferPointer { bPtr in
                        nxt.withUnsafeMutableBufferPointer { cPtr in
                            cblas_sgemm(
                                CblasRowMajor, CblasNoTrans, CblasNoTrans,
                                Int32(m), Int32(cout), Int32(curCh),
                                1.0,
                                aPtr.baseAddress!.advanced(by: tSrcStart * curCh), Int32(curCh),
                                bPtr.baseAddress!.advanced(by: k * curCh * cout), Int32(cout),
                                1.0,
                                cPtr.baseAddress!.advanced(by: tDstStart * cout), Int32(cout)
                            )
                        }
                    }
                }
            }
            // ReLU in-place
            var zero: Float = 0.0
            vDSP_vthr(nxt, 1, &zero, &nxt, 1, vDSP_Length(T * cout))
            cur = nxt
            curCh = cout
        }

        // 2. Bidirectional GRU layers (batched input projection via cblas_sgemm)
        let H3 = 3 * H
        var gi = [Float](repeating: 0, count: T * H3)
        var gh = [Float](repeating: 0, count: H3)
        var h = [Float](repeating: 0, count: H)

        for l in 0..<layers {
            var layerOut = [Float](repeating: 0, count: T * 2 * H)
            for d in 0..<2 {
                let dir = dirs[l * 2 + d]
                gi.withUnsafeMutableBufferPointer { dst in
                    dir.bih.withUnsafeBufferPointer { bPtr in
                        for t in 0..<T {
                            _ = memcpy(dst.baseAddress!.advanced(by: t * H3), bPtr.baseAddress!, H3 * 4)
                        }
                    }
                }
                cur.withUnsafeBufferPointer { aPtr in
                    dir.wih.withUnsafeBufferPointer { bPtr in
                        gi.withUnsafeMutableBufferPointer { cPtr in
                            cblas_sgemm(
                                CblasRowMajor, CblasNoTrans, CblasNoTrans,
                                Int32(T), Int32(H3), Int32(dir.inDim),
                                1.0,
                                aPtr.baseAddress!, Int32(dir.inDim),
                                bPtr.baseAddress!, Int32(H3),
                                1.0,
                                cPtr.baseAddress!, Int32(H3)
                            )
                        }
                    }
                }

                for j in 0..<H { h[j] = 0 }
                for s in 0..<T {
                    let t = d == 0 ? s : (T - 1 - s)
                    gh.withUnsafeMutableBufferPointer { dst in
                        dir.bhh.withUnsafeBufferPointer { bPtr in
                            _ = memcpy(dst.baseAddress!, bPtr.baseAddress!, H3 * 4)
                        }
                    }
                    dir.whh.withUnsafeBufferPointer { wPtr in
                        h.withUnsafeBufferPointer { hPtr in
                            gh.withUnsafeMutableBufferPointer { gPtr in
                                cblas_sgemv(
                                    CblasRowMajor, CblasTrans,
                                    Int32(H), Int32(H3),
                                    1.0, wPtr.baseAddress!, Int32(H3),
                                    hPtr.baseAddress!, 1,
                                    1.0, gPtr.baseAddress!, 1
                                )
                            }
                        }
                    }
                    let giBase = t * H3
                    let dstBase = t * 2 * H + d * H
                    for j in 0..<H {
                        let r = Self.sigmoid(gi[giBase + j] + gh[j])
                        let z = Self.sigmoid(gi[giBase + H + j] + gh[H + j])
                        let nn = Self.fastTanh(gi[giBase + 2 * H + j] + r * gh[2 * H + j])
                        let hj = (1.0 - z) * nn + z * h[j]
                        h[j] = hj
                        layerOut[dstBase + j] = hj
                    }
                }
            }
            cur = layerOut
            curCh = 2 * H
        }

        // 3. Layout-agnostic Pointer Head (batched A projection via cblas_sgemm)
        var projA = [Float](repeating: 0, count: T * P)
        projA.withUnsafeMutableBufferPointer { dst in
            ptrAb.withUnsafeBufferPointer { bPtr in
                for t in 0..<T {
                    _ = memcpy(dst.baseAddress!.advanced(by: t * P), bPtr.baseAddress!, P * 4)
                }
            }
        }
        cur.withUnsafeBufferPointer { aPtr in
            ptrA.withUnsafeBufferPointer { bPtr in
                projA.withUnsafeMutableBufferPointer { cPtr in
                    cblas_sgemm(
                        CblasRowMajor, CblasNoTrans, CblasNoTrans,
                        Int32(T), Int32(P), Int32(2 * H),
                        1.0,
                        aPtr.baseAddress!, Int32(2 * H),
                        bPtr.baseAddress!, Int32(P),
                        1.0,
                        cPtr.baseAddress!, Int32(P)
                    )
                }
            }
        }

        var logProbs = [Float](repeating: 0, count: T * (K + 1))
        var ab = [Float](repeating: 0, count: P)
        for t in 0..<T {
            let zBase = t * 2 * H
            var blank = blankB
            for i in 0..<(2 * H) { blank += cur[zBase + i] * blankW[i] }
            let rowBase = t * (K + 1)
            logProbs[rowBase] = blank

            let aBase = t * P
            for p in 0..<P { ab[p] = projA[aBase + p] + ptrBb[p] }

            let px = posXY[t * 2]
            let py = posXY[t * 2 + 1]
            for k in 0..<K {
                let kBase = k * 4
                let f0 = px - keyFeats[kBase + 0]
                let f1 = py - keyFeats[kBase + 1]
                let f2 = keyFeats[kBase + 2]
                let f3 = keyFeats[kBase + 3]
                var acc: Float = 0
                for p in 0..<P {
                    let arg = ab[p] + f0 * ptrB[p] + f1 * ptrB[P + p] + f2 * ptrB[2 * P + p] + f3 * ptrB[3 * P + p]
                    acc += ptrW[p] * Self.fastTanh(arg)
                }
                logProbs[rowBase + 1 + k] = acc + ptrWb
            }

            // Log-softmax row
            var mx = logProbs[rowBase]
            for k in 1...K {
                if logProbs[rowBase + k] > mx { mx = logProbs[rowBase + k] }
            }
            var sum: Double = 0
            for k in 0...K { sum += exp(Double(logProbs[rowBase + k] - mx)) }
            let lse = mx + Float(log(sum))
            for k in 0...K { logProbs[rowBase + k] -= lse }
        }

        return logProbs
    }

    // MARK: - CTC Prefix Beam Search + Bigram Reranking
    private struct Beam {
        var node: Int32
        var pb: Float
        var pnb: Float
    }

    private func beamDecode(logProbs: [Float], previousWord: String?, maxResults: Int) -> [String] {
        let T = steps
        let K = keyCount
        let beamWidth = 48
        let keysPerStep = 8
        let lookahead: Float = 0.032
        let freqWeight: Float = 0.032
        let bigramBoost: Float = 1.65
        let negInf: Float = -1e30

        decodeLock.lock()
        defer { decodeLock.unlock() }

        var beams: [Beam] = [Beam(node: 0, pb: 0, pnb: negInf)]
        beams.reserveCapacity(beamWidth * 2)
        var nextBeams: [Beam] = []
        nextBeams.reserveCapacity(beamWidth * keysPerStep)
        var order = [Int](0..<K)
        var allowed = [Bool](repeating: false, count: K)

        for t in 0..<T {
            let rowBase = t * (K + 1)
            order.sort { logProbs[rowBase + 1 + $0] > logProbs[rowBase + 1 + $1] }
            for k in 0..<K { allowed[k] = false }
            for i in 0..<min(keysPerStep, K) { allowed[order[i]] = true }

            generation &+= 1
            if generation == 0 {
                for i in 0..<stamp.count { stamp[i] = 0 }
                generation = 1
            }
            let gen = generation
            nextBeams.removeAll(keepingCapacity: true)

            @inline(__always)
            func touch(_ node: Int32) -> Int {
                let idx = Int(node)
                if stamp[idx] != gen {
                    stamp[idx] = gen
                    slot[idx] = Int32(nextBeams.count)
                    nextBeams.append(Beam(node: node, pb: negInf, pnb: negInf))
                }
                return Int(slot[idx])
            }

            let blankLP = logProbs[rowBase]
            for b in beams {
                let tot = Self.logAddExp(b.pb, b.pnb)
                let sameIdx = touch(b.node)
                nextBeams[sameIdx].pb = Self.logAddExp(nextBeams[sameIdx].pb, tot + blankLP)

                if b.node != 0 {
                    let nodeKey = Int(trieNodes[Int(b.node)].key)
                    let stay = b.pnb + logProbs[rowBase + 1 + nodeKey]
                    nextBeams[sameIdx].pnb = Self.logAddExp(nextBeams[sameIdx].pnb, stay)
                }

                var child = trieNodes[Int(b.node)].firstChild
                while child >= 0 {
                    let ck = Int(trieNodes[Int(child)].key)
                    if allowed[ck] {
                        let ci = touch(child)
                        nextBeams[ci].pnb = Self.logAddExp(nextBeams[ci].pnb, tot + logProbs[rowBase + 1 + ck])
                    }
                    child = trieNodes[Int(child)].nextSibling
                }
            }

            if nextBeams.count > beamWidth {
                nextBeams.sort { a, b in
                    let sa = Self.logAddExp(a.pb, a.pnb) + lookahead * Float(trieNodes[Int(a.node)].bestFreq)
                    let sb = Self.logAddExp(b.pb, b.pnb) + lookahead * Float(trieNodes[Int(b.node)].bestFreq)
                    return sa > sb
                }
                nextBeams.removeSubrange(beamWidth...)
            }
            swap(&beams, &nextBeams)
        }

        // Score finished words with frequency prior + 150k bigram context prior
        let prevLower = previousWord?.lowercased()
        let hasPrev = (prevLower?.isEmpty == false)
        var results: [(word: String, score: Float)] = []
        results.reserveCapacity(beams.count * 2)

        for b in beams {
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
                results.append((lw.text, score))
            }
        }

        results.sort { $0.score > $1.score }
        var out: [String] = []
        out.reserveCapacity(maxResults)
        for item in results {
            if !out.contains(item.word) {
                out.append(item.word)
                if out.count >= maxResults { break }
            }
        }
        return out
    }
}
