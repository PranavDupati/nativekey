import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Run with Tests/run.sh from a Swift 6 toolchain.
@main
struct NativeKeyRegressionChecks {
    @MainActor static func main() throws {
        for page in KeyboardPage.allCases {
            for shift in [ShiftState.lowercase, .shifted, .capsLocked] {
                for punctuation in [false, true] {
                    let compact = KeyboardLayoutData.rows(for: page, shiftState: shift, showCommaAndPeriod: punctuation)
                    let pad = KeyboardLayoutData.iPadRows(for: page, shiftState: shift, showCommaAndPeriod: punctuation)
                    for rows in [compact, pad] {
                        let keys = rows.flatMap { $0 }
                        precondition(rows.count == 4 && Set(keys.map(\.id)).count == keys.count)
                        precondition(keys.filter { $0.kind == .comma }.count <= 1)
                        for required in [KeyKind.returnKey, .backspace, .space] {
                            precondition(keys.filter { $0.kind == required }.count == 1)
                        }
                        if page == .letters {
                            let letters = keys.filter { $0.id.hasPrefix("char-") }
                            precondition(letters.count == 26)
                            for key in letters {
                                let rebuilt = KeyboardLayoutData.charKey(key.label.lowercased(),
                                                                        upper: shift != .lowercase,
                                                                        includeFlick: true)
                                precondition(rebuilt == key)
                            }
                        }
                    }
                }
            }
        }
        // Dedicated number row must keep 5 rows and identical outer bottom-row weights across all compact pages.
        for punctuation in [false, true] {
            let letterRows = KeyboardLayoutData.rows(for: .letters, shiftState: .lowercase, showCommaAndPeriod: punctuation, showNumberRow: true)
            let numberRows = KeyboardLayoutData.rows(for: .numbers, shiftState: .lowercase, showCommaAndPeriod: punctuation, showNumberRow: true)
            let symbolRows = KeyboardLayoutData.rows(for: .symbols, shiftState: .lowercase, showCommaAndPeriod: punctuation, showNumberRow: true)
            for pageRows in [letterRows, numberRows, symbolRows] {
                precondition(pageRows.count == 5)
                precondition(pageRows[0].map(\.label) == letterRows[0].map(\.label))
                let flat = pageRows.flatMap { $0 }
                precondition(Set(flat.map(\.id)).count == flat.count)
                precondition(pageRows[4].first?.widthWeight == letterRows[4].first?.widthWeight)
                precondition(pageRows[4].last?.widthWeight == letterRows[4].last?.widthWeight)
                let totalWeight = pageRows[4].reduce(0.0) { $0 + $1.widthWeight }
                let letterTotal = letterRows[4].reduce(0.0) { $0 + $1.widthWeight }
                precondition(abs(totalWeight - letterTotal) < 0.0001)
            }
        }
        // Custom spacebar-side shortcuts keep exact 0.90 weights and decode safely with defaults.
        let customRows = KeyboardLayoutData.rows(
            for: .letters,
            shiftState: .lowercase,
            showCommaAndPeriod: false,
            showNumberRow: true,
            leftSpaceAction: .clipboard,
            rightSpaceAction: .dismiss
        )
        precondition(customRows[4].count == 5)
        precondition(customRows[4][1].kind == .shortcut(.clipboard))
        precondition(customRows[4][3].kind == .shortcut(.dismiss))
        precondition(customRows[4][1].widthWeight == 0.90 && customRows[4][3].widthWeight == 0.90)
        precondition(customRows[4].reduce(0.0) { $0 + $1.widthWeight } == 9.65)
        let defaultSideSettings = try JSONDecoder().decode(KeyboardSettings.self, from: Data("{}".utf8))
        precondition(defaultSideSettings.showTopBar == false)
        precondition(defaultSideSettings.leftSpaceSideKey == .comma && defaultSideSettings.rightSpaceSideKey == .clipboard)
        precondition(defaultSideSettings.showNumberRow == true && defaultSideSettings.numberRowHeightScale == 1.0)
        precondition(defaultSideSettings.keyboardHeightScale == 0.90 && defaultSideSettings.showSymbolFlickHints == false)

        // Custom Raycast-style spacebar button keeps both ',' and '.' and validates URL schemes strictly.
        let customCfg = CustomSpaceButtonConfig(placement: .right, mode: .url, action: .clipboard,
                                                urlString: "shortcuts://run-shortcut?name=Test", sfSymbol: "bolt.fill")
        let customRow = KeyboardLayoutData.rows(
            for: .letters, shiftState: .lowercase, showCommaAndPeriod: true, showNumberRow: true,
            leftSpaceAction: .comma, rightSpaceAction: .period, customSpaceButton: customCfg
        ).last!
        precondition(customRow.contains { $0.kind == .comma })
        precondition(customRow.contains { $0.kind == .period })
        precondition(customRow.contains { $0.kind == .customButton && $0.systemImage == "bolt.fill" })
        precondition(abs(customRow.reduce(0.0) { $0 + $1.widthWeight } - 9.65) < 0.001)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "shortcuts://run-shortcut?name=Hi") != nil)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "https://example.com/search") != nil)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "javascript:alert(1)") == nil)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "file:///etc/passwd") == nil)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "data:text/html,<script>") == nil)
        precondition(CustomSpaceButtonConfig.validatedLaunchURL(from: "https://example.com/\nfoo") == nil)
        let badSym = CustomSpaceButtonConfig(placement: .left, mode: .action, sfSymbol: "../bad symbol!").sanitized()
        precondition(badSym.sfSymbol == "command")
        precondition(abs(defaultSideSettings.hapticIntensity - 0.55) < 0.001)
        let lowHaptic = try JSONDecoder().decode(KeyboardSettings.self, from: Data(#"{"hapticIntensity":-5}"#.utf8))
        let highHaptic = try JSONDecoder().decode(KeyboardSettings.self, from: Data(#"{"hapticIntensity":99}"#.utf8))
        precondition(lowHaptic.hapticIntensity == 0.15 && highHaptic.hapticIntensity == 1.0)

        // Verify 150k Bigram language model + ContextAutocorrectEngine + NeuralSwipeEngine load & decode accurately.
        let bgm = BigramLanguageModel.shared
        precondition(bgm.loadedBigramCount >= 100_000, "bigrams loaded: \(bgm.loadedBigramCount)")
        precondition(bgm.normalizedScore(previousWord: "in", word: "the") > 0.8)
        precondition(bgm.normalizedScore(previousWord: "want", word: "to") > 0.5)
        precondition(bgm.normalizedScore(previousWord: "zzzz", word: "qqqq") == 0.0)

        let ctxEngine = ContextAutocorrectEngine.shared
        precondition(ctxEngine.correction(for: "teh", previousWord: "in") == "the")
        precondition(ctxEngine.correction(for: "ill", previousWord: "feel") == nil)
        precondition(ctxEngine.correction(for: "ill", previousWord: "tomorrow") == "I'll")
        // Short common words must NEVER be rewritten by fuzzy UITextChecker guesses (e.g. "is" -> "are").
        for shortWord in ["is", "am", "be", "to", "of", "in", "on", "at", "my", "me", "we", "he", "so", "no", "it", "if", "as", "or", "by", "do", "go"] {
            precondition(ctxEngine.correction(for: shortWord, previousWord: "they", systemGuesses: ["are", "its", "us"], isSystemValid: false) == nil,
                         "unexpectedly rewrote '\(shortWord)'")
        }

        let neural = NeuralSwipeEngine.shared
        precondition(neural.isReady, "NeuralSwipeEngine failed to load swipe-model.bin")
        // Build standard 3-row QWERTY key frames (400x160 letter area) and test realistic synthetic swipes.
        var qwertyFrames: [Character: CGRect] = [:]
        let rowChars: [[Character]] = [
            Array("qwertyuiop"),
            Array("asdfghjkl"),
            Array("zxcvbnm")
        ]
        for (ri, chars) in rowChars.enumerated() {
            let offsetX: CGFloat = ri == 1 ? 20 : (ri == 2 ? 60 : 0)
            for (ci, ch) in chars.enumerated() {
                qwertyFrames[ch] = CGRect(x: offsetX + CGFloat(ci) * 40, y: CGFloat(ri) * 52, width: 38, height: 48)
            }
        }
        func makeSwipe(_ word: String) -> [NeuralSwipeEngine.TouchSample] {
            var pts: [NeuralSwipeEngine.TouchSample] = []
            let letters = Array(word)
            var tMs: Double = 0
            for i in 0..<(letters.count - 1) {
                guard let a = qwertyFrames[letters[i]], let b = qwertyFrames[letters[i + 1]] else { continue }
                let steps = 6
                for s in 0..<steps {
                    let frac = CGFloat(s) / CGFloat(steps)
                    pts.append(.init(point: CGPoint(x: a.midX + (b.midX - a.midX) * frac, y: a.midY + (b.midY - a.midY) * frac), timeMs: tMs))
                    tMs += 16
                }
            }
            if let last = letters.last, let rect = qwertyFrames[last] {
                pts.append(.init(point: CGPoint(x: rect.midX, y: rect.midY), timeMs: tMs))
            }
            return pts
        }
        for target in ["hello", "world", "quick", "morning", "tomorrow", "friends", "thanks", "keyboard"] {
            let t0 = CFAbsoluteTimeGetCurrent()
            let res = neural.decode(samples: makeSwipe(target), keyFrames: qwertyFrames, maxResults: 3)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            precondition(res.contains(target), "neural swipe failed for \(target): \(res)")
            print("  neural swipe '\(target)' -> \(res) (\(String(format: "%.2f", ms)) ms)")
        }

        // Security regression suite: fuzz/corrupt binary model & bigram parsers, DoS bounds, non-finite weights.
        precondition(!NeuralSwipeEngine.validateModelBytes(Data()))
        precondition(!NeuralSwipeEngine.validateModelBytes(Data("FAKE".utf8)))
        precondition(!NeuralSwipeEngine.validateModelBytes(Data(repeating: 0xFF, count: 64)))
        if let modelData = try? Data(contentsOf: URL(fileURLWithPath: "swipe-model.bin")) {
            precondition(NeuralSwipeEngine.validateModelBytes(modelData, verifyHash: true))
            var tampered = modelData
            tampered[tampered.count - 1] ^= 0x01
            precondition(!NeuralSwipeEngine.validateModelBytes(tampered, verifyHash: true))
            // Inject NaN into a weight float and confirm parser rejects it.
            var nanModel = modelData
            nanModel[100] = 0xFF; nanModel[101] = 0xFF; nanModel[102] = 0xFF; nanModel[103] = 0x7F
            precondition(!NeuralSwipeEngine.validateModelBytes(nanModel, verifyHash: false))
        }
        precondition(!BigramLanguageModel.validateBytes(Data()))
        precondition(!BigramLanguageModel.validateBytes(Data("NKBG\u{01}\u{00}\u{00}\u{00}\u{FF}\u{FF}\u{FF}\u{FF}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}".utf8)))
        precondition(bgm.normalizedScore(previousWord: String(repeating: "a", count: 50_000), word: "the") == 0.0)
        precondition(ctxEngine.correction(for: String(repeating: "x", count: 50_000), previousWord: "the") == nil)
        precondition(ctxEngine.correction(for: "teh\0", previousWord: "in") == nil)
        let hugeGuesses = (0..<200).map { "guess\($0)" }
        _ = ctxEngine.correction(for: "teh", previousWord: "in", systemGuesses: hugeGuesses)
        // Adversarial 10,000-sample swipe trace & NaN coordinate must never crash.
        let hugeTrace: [NeuralSwipeEngine.TouchSample] = (0..<10_000).map { (i: Int) in
            let px: CGFloat = CGFloat(i % 400)
            let py: CGFloat = CGFloat((i / 400) * 5)
            return NeuralSwipeEngine.TouchSample(point: CGPoint(x: px, y: py), timeMs: Double(i))
        }
        _ = neural.decode(samples: hugeTrace, keyFrames: qwertyFrames, maxResults: 3)
        let nanTrace = [
            NeuralSwipeEngine.TouchSample(point: CGPoint(x: Double.nan, y: 10), timeMs: 0),
            NeuralSwipeEngine.TouchSample(point: CGPoint(x: 100, y: 10), timeMs: 16)
        ]
        precondition(neural.decode(samples: nanTrace, keyFrames: qwertyFrames, maxResults: 3).isEmpty)
        // Secret-pattern filter protects auto-captured clipboard storage.
        precondition(ClipboardStore.looksLikeSecret("ghp_1234567890abcdef1234567890"))
        precondition(ClipboardStore.looksLikeSecret("AKIAIOSFODNN7EXAMPLE"))
        precondition(ClipboardStore.looksLikeSecret("sk_live_abc123"))
        precondition(ClipboardStore.looksLikeSecret("-----BEGIN RSA PRIVATE KEY-----\nabc"))
        precondition(!ClipboardStore.looksLikeSecret("Meeting moved to 3:30 PM!"))

        let history = TextHistoryTracker()
        history.recordInsert("hello")
        history.recordReplacement(of: "hello", with: "help ")
        precondition(history.popUndo() == .replaced(old: "hello", new: "help "))
        precondition(history.popUndo() == .inserted("hello"))
        precondition(history.popRedo() == .inserted("hello"))
        history.recordReplacement(of: "hello", with: "hey ")
        precondition(!history.canRedo)
        history.reset()
        precondition(!history.canUndo && !history.canRedo)

        history.recordInsert("teh")
        history.recordReplacement(of: "teh", with: "the ")
        let revert = history.popEdit(undo: true)
        precondition(revert?.remove == "the " && revert?.insert == "teh")
        let redo = history.popEdit(undo: false)
        precondition(redo?.remove == "teh" && redo?.insert == "the ")

        let oldSettings = Data(#"{"enableHaptics":false,"maxClipboardItems":70}"#.utf8)
        var settings = try JSONDecoder().decode(KeyboardSettings.self, from: oldSettings)
        precondition(!settings.enableHaptics && settings.enableAutocorrect && settings.maxClipboardItems == 70)
        settings.enableAutocorrect = false
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(KeyboardSettings.self, from: encoded)
        precondition(decoded == settings)
        for (json, count, radius) in [
            ("{}", 50, 34.0),
            (#"{"maxClipboardItems":-10,"sheetCornerRadius":0}"#, 5, 12.0),
            (#"{"maxClipboardItems":999,"sheetCornerRadius":99}"#, 200, 48.0)
        ] {
            let bounded = try JSONDecoder().decode(KeyboardSettings.self, from: Data(json.utf8))
            precondition(bounded.maxClipboardItems == count && bounded.sheetCornerRadius == radius)
        }

        let engine = AutocorrectEngine.shared
        precondition(engine.loadedVocabularyCount >= 25_000)
        precondition(engine.correction(for: String(repeating: "q", count: 10000)) == nil)
        precondition(engine.correction(for: "Teh") == "The")
        precondition(engine.correction(for: "dont") == "don't")
        for literal in ["ID", "GitHub", "café", "Tom's", "Friday's", "'hello",
                        "Tom’s", "Friday’s", "‘hello", "’hello",
                        "cannot", "css", "api", "cpu", "gpu", "sql", "json", "url", "yaml",
                        "backend", "frontend", "readme", "fallback", "hotkey", "texting",
                        "icloud", "watchos", "Facebook", "Macbook", "Airplay", "Sanand",
                        "dataset", "onboard", "passcode", "roadmap", "runtime", "signup",
                        "testcase", "wellbeing", "whitespace", "worktree"] {
            precondition(engine.correction(for: literal) == nil, "unexpected edit for \(literal)")
            precondition(engine.correction(for: literal, intensity: .light) == nil, "unexpected light edit for \(literal)")
        }
        // Context-aware contractions: fix in Balanced/Aggressive, keep literal after cues, keep untouched in Light.
        precondition(engine.correction(for: "ill") == "I'll")
        precondition(engine.correction(for: "Ill") == "I'll")
        precondition(engine.correction(for: "ill", previousWord: "and") == "I'll")
        precondition(engine.correction(for: "ill", previousWord: "feel") == nil)
        precondition(engine.correction(for: "ill", previousWord: "was") == nil)
        precondition(engine.correction(for: "ill", intensity: .light) == nil)
        precondition(engine.correction(for: "lets") == "let's")
        precondition(engine.correction(for: "Lets") == "Let's")
        precondition(engine.correction(for: "lets", previousWord: "she") == nil)
        precondition(engine.correction(for: "lets", intensity: .light) == nil)
        precondition(engine.correction(for: "id") == "I'd")
        precondition(engine.correction(for: "id", previousWord: "my") == nil)
        precondition(engine.correction(for: "ID", intensity: .aggressive) == nil)
        // Aggressive mode must not rewrite short names/usernames via edit-2.
        precondition(engine.correction(for: "sankew", intensity: .aggressive) == nil)
        precondition(engine.correction(for: "pranav", intensity: .aggressive) == nil)
        // The app passes the system spell checker as `isProtected`, for names and words outside the list.
        precondition(engine.correction(for: "Margot", isProtected: { $0 == "Margot" }) == nil)
        precondition(engine.correction(for: "teh", isProtected: { _ in true }) == "the")
        for word in ["mom", "math", "favorite", "theater", "traveling", "yay", "memes", "mills", "i'm "] {
            precondition(engine.correction(for: word) == nil, "unexpected edit for \(word)")
        }
        for (typo, fix) in [("hwen", "when"), ("vrey", "very"), ("frend", "friend"), ("sory", "sorry"),
                            ("trafic", "traffic"), ("tyrany", "tyranny"), ("clck", "click"), ("hepl", "help"),
                            ("cantt", "can't"), ("youll", "you'll"), ("itll", "it'll"), ("i'm", "I'm"),
                            ("ihave", "I have"), ("wensday", "Wednesday")] {
            precondition(engine.correction(for: typo) == fix, "\(typo) gave \(engine.correction(for: typo) ?? "nothing")")
        }
        precondition(engine.correction(for: "wantto", intensity: .aggressive) == "want to")
        precondition(engine.correction(for: "ketoars") == "keyboard")
        precondition(engine.correction(for: "probly") == "probably")
        precondition(engine.correction(for: "definitly") == "definitely")
        precondition(engine.correction(for: "diffrently") == "differently")
        // Short slang and abbreviations must stay untouched.
        for abbr in ["idk", "btw", "tbh", "fyi", "imo", "rn", "omg", "brb", "plz", "ngl", "smh", "irl"] {
            precondition(engine.correction(for: abbr) == nil, "unexpected edit for \(abbr)")
        }
        for typo in ["tay", "cick", "anel", "fape", "nicset"] {
            for intensity in AutocorrectIntensity.allCases {
                let fix = engine.correction(for: typo, intensity: intensity) ?? ""
                precondition(!AutocorrectEngine.neverSuggested.contains(fix), "\(typo) gave \(fix)")
            }
        }
        precondition(engine.correction(for: "inthe") == "in the")
        precondition(engine.correction(for: "onthe") == "on the")
        precondition(engine.correction(for: "tothe") == "to the")
        precondition(engine.correction(for: "thankyou") == "thank you")
        precondition(engine.correction(for: "alot") == "a lot")
        precondition(engine.correction(for: "ofcourse") == "of course")
        precondition(engine.correction(for: "idont") == "I don't")
        precondition(engine.correction(for: "IDONT") == "I DON'T")
        precondition(engine.correction(for: "forumlate")?.contains(" ") != true)
        precondition(engine.correction(for: "coolset")?.contains(" ") != true)
        precondition(engine.correction(for: "audiotry")?.contains(" ") != true)
        precondition(engine.correction(for: "overtrue")?.contains(" ") != true)
        precondition(engine.nextLetterPriors(after: "") == nil)
        precondition(engine.nextLetterPriors(after: "éa") == nil)
        for prefix in ["q", "th", "THI", "abcdefghijklmnop"] {
            let priors = engine.nextLetterPriors(after: prefix)!
            precondition(priors.count == 26 && priors.allSatisfy { (0...1).contains($0) })
            precondition(abs(priors.reduce(0, +) - 1) < 0.0001)
        }
        checkTapTargets()
        for context in ["a@teh", "https://teh", "a_teh", "#teh", "file.teh", "v2teh", "teh ", "wi-fi", "non-teh"] {
            precondition(AutocorrectEngine.candidate(in: context) == nil)
        }
        precondition(AutocorrectEngine.candidate(in: "type teh") == "teh")
        engine.ignoreForSession("teh")
        precondition(engine.correction(for: "teh") == nil)
        engine.clearSessionIgnores()
        precondition(engine.correction(for: "teh") == "the")

        let suggestions = SuggestionEngine()
        for start in ["", "  ", "Hi.\n", "Done. ", "Done.  ", "Done. \"", "“"] { precondition(SuggestionEngine.startsSentence(after: start), start) }
        for middle in ["Done.", "don'", "said \"", "hi ", "Hi"] { precondition(!SuggestionEngine.startsSentence(after: middle), middle) }
        for word in ["sooo", "loveee", "sanjay", "wyd", "hru", "tmr", "fiance"] { precondition(engine.correction(for: word) == nil, word) }
        engine.ignoreForSession("teh")
        engine.clearSessionIgnores()
        precondition(engine.correction(for: "teh") == "the", "one revert must not disable a fix for good")
        precondition(SuggestionEngine.extractCurrentWord(from: "my cafe\u{301}") == "café")
        precondition(suggestions.suggestions(for: "Don'").contains("Don't"))
        for quote in ["’", "‘"] {
            precondition(suggestions.suggestions(for: "Don\(quote)").contains("Don't"))
            precondition(suggestions.suggestions(for: "I\(quote)m ").first == "on")
            precondition(SuggestionEngine.extractCurrentWord(from: "Don\(quote)") == "Don\(quote)")
        }
        precondition(suggestions.suggestions(for: nil, maxCount: -1).isEmpty)
        // A tap replaces the typed word, so unrelated words must never fill the bar.
        precondition(suggestions.suggestions(for: "xyzzy") == ["xyzzy", "", ""])
        precondition(suggestions.suggestions(for: "12") == ["12", "", ""])
        precondition(suggestions.suggestions(for: "embarr").contains("embarrassed"))
        precondition(suggestions.suggestions(for: "HEL").allSatisfy { $0 == $0.uppercased() })
        precondition(suggestions.suggestions(for: "a green ") == ["I", "the", "I'm"])
        precondition(suggestions.suggestions(for: "Done. ") == ["I", "The", "I'm"])
        precondition(suggestions.suggestions(for: "on my ") == ["way", "phone", "mind"])
        precondition(suggestions.suggestions(for: "thank you ") == ["so", "for", "very"])
        precondition(suggestions.suggestions(for: "see you ") == ["soon", "later", "tomorrow"])
        precondition(suggestions.suggestions(for: "let me ") == ["know", "see", "check"])
        precondition(suggestions.suggestions(for: "dont").first == "don't")
        precondition(suggestions.suggestions(for: "cant").first == "can't")
        precondition(suggestions.suggestions(for: "im").first == "I'm")
        precondition(SuggestionEngine.extractCurrentWord(from: "say ‘hel") == "hel")

        let bursts = TextHistoryTracker()
        bursts.recordInsert("a pasted line")
        bursts.recordInsert("x")
        bursts.recordInsert("y")
        precondition(bursts.popEdit(undo: true)! == ("xy", ""))
        precondition(bursts.popEdit(undo: true)! == ("a pasted line", ""))

        // One unknown value must not reset the others.
        let partial = try JSONDecoder().decode(
            KeyboardSettings.self, from: Data(#"{"autoCapitalize":false,"appearance":"sepia"}"#.utf8))
        precondition(!partial.autoCapitalize && partial.appearance == .system)

        let decoder = SwipeTypingEngine.shared
        let path = [CGPoint(x: 0, y: 0), CGPoint(x: 180, y: 0),
                    CGPoint(x: 90, y: 90), CGPoint(x: 90, y: -45)]
        let centers = Dictionary(uniqueKeysWithValues: zip("dont", path))
        let matches = decoder.decode(path: path, keyCenters: centers, keyWidth: 30)
        precondition(matches.contains("don't"))
        precondition(decoder.decode(path: path, keyCenters: centers,
                                    keyWidth: 30, maxResults: 0).isEmpty)
        let collapsed = centers.mapValues { _ in CGPoint.zero }
        precondition(decoder.decode(path: [.zero, .zero, .zero],
                                    keyCenters: collapsed, keyWidth: 30).isEmpty)
        // 390 pt iPhone letter rows, with the middle row inset and wider bottom keys.
        var phone: [Character: CGPoint] = [:]
        for (row, firstX, pitch, y) in [("qwertyuiop", 22.43, 38.35, 23.5),
                                       ("asdfghjkl", 40.68, 38.58, 76.0),
                                       ("zxcvbnm", 75.84, 39.72, 128.5)] {
            for (i, letter) in row.enumerated() {
                phone[letter] = CGPoint(x: firstX + Double(i) * pitch, y: y)
            }
        }
        for word in ["sorry", "really", "tired", "getting", "shot", "tie", "mills",
                     "keyboard", "typing", "tomorrow", "friday", "friend", "message", "please", "because"] {
            let ranked = decoder.decode(path: word.map { phone[$0]! }, keyCenters: phone, keyWidth: 33.3)
            precondition(ranked.first == word, "\(word) ranked \(ranked)")
        }
        checkClipboard()
        print("NativeKey regression checks passed")
    }

    static func checkTapTargets() {
        var priors = [Float](repeating: 0.015, count: 26)
        priors[1] = 0.625
        let rects = (0..<3).map { CGRect(x: $0 * 40, y: 0, width: 40, height: 52) }
        func tap(_ x: CGFloat) -> Int? {
            KeyTargetResolver.resolveKeyIndex(at: CGPoint(x: x, y: 26), hitRects: rects,
                centers: rects.map { CGPoint(x: $0.midX, y: $0.midY) }, letterIndices: [0, 1, -1],
                keyWidth: 40, nextLetterPriors: priors)
        }
        precondition(tap(20) == 0 && tap(20 + 0.3 * 40) == 0)
        precondition(tap(39) == 1 && tap(81) == 2)

        // U, J and N on the 1366 pt iPad. The point lies 35 pt right of U's center.
        let pad = [CGPoint(x: 794, y: 27), CGPoint(x: 844, y: 85.5), CGPoint(x: 790, y: 144)]
        let hitRects = pad.map { CGRect(x: $0.x - 61, y: $0.y - 29.25, width: 122, height: 58.5) }
        let hit = KeyTargetResolver.resolveKeyIndex(at: CGPoint(x: 829, y: 27), hitRects: hitRects,
            centers: pad, letterIndices: [20, 9, 13], keyWidth: 115,
            nextLetterPriors: AutocorrectEngine.shared.nextLetterPriors(after: "thi"))
        precondition(hit == 0)
    }

    @MainActor static func checkClipboard() {
        let suite = "NativeKeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SharedStore(userDefaults: defaults)
        let a = ClipboardStore(store: store)
        let b = ClipboardStore(store: SharedStore(userDefaults: UserDefaults(suiteName: suite)!))
        precondition(a.add("old"))
        let old = a.items[0]
        precondition(b.add("new") && b.items.count == 2)
        let new = b.items[0]
        a.delete(old)
        precondition(a.items == [new])
        precondition(b.add("third") && b.items.map(\.text) == ["third", "new"])
        precondition(a.togglePin(new) && a.items.count == 2)
        b.clearUnpinned()
        precondition(b.items.count == 1 && b.items[0].id == new.id && b.items[0].isPinned)
        a.clearAll()
        precondition(!b.togglePin(new) && b.items.isEmpty)

        let full = String(repeating: "é", count: 32 * 1024)
        precondition(!a.add(full + "x") && a.items.isEmpty)
        for i in 0..<9 {
            let clip = String(repeating: String(i), count: 64 * 1024)
            precondition(a.add(clip))
            if i == 0 { precondition(a.togglePin(a.items[0])) }
        }
        let saved = store.loadClipboardItems()
        precondition(saved.count == 8 && saved[0].isPinned)
        precondition(saved.map { $0.text.first! } == Array("08765432"))
        for item in saved.dropFirst() { precondition(a.togglePin(item)) }
        precondition(!b.add("x") && b.items.count == 8)
        b.clearAll()

        for i in 0..<6 { precondition(a.add(String(i))) }
        var settings = KeyboardSettings()
        settings.maxClipboardItems = 5
        store.saveSettings(settings)
        let clips = a.items
        for item in clips.prefix(5) { precondition(a.togglePin(item)) }
        precondition(!b.togglePin(clips[5]) && !b.add("full"))
        precondition(b.togglePin(clips[0]) && a.togglePin(clips[5]))
        a.clearAll()
        precondition(store.loadClipboardItems().isEmpty)

        // Secret auto-capture filtering checks
        precondition(ClipboardStore.looksLikeSecret("ghp_1234567890abcdef"))
        precondition(ClipboardStore.looksLikeSecret("sk_live_abcdefghijkl"))
        precondition(ClipboardStore.looksLikeSecret("-----BEGIN RSA PRIVATE KEY-----"))
        precondition(ClipboardStore.looksLikeSecret("482910")) // 6-digit OTP
        precondition(ClipboardStore.looksLikeSecret("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"))
        precondition(ClipboardStore.looksLikeSecret("postgres://admin:pass@db.example.com/prod"))
        precondition(ClipboardStore.looksLikeSecret("4532 0151 1283 0366")) // Luhn-valid test PAN
        precondition(!ClipboardStore.looksLikeSecret("Hey! Order #33337443612"))
        precondition(!ClipboardStore.looksLikeSecret("Meeting at 3:30 PM in Room B"))
        precondition(!ClipboardStore.looksLikeSecret("4532 0151 1283 0367")) // invalid Luhn
        precondition(!a.add("482910", sourceNote: "ClipboardAuto"))
        precondition(!a.add("hello\0world"))

        // Settings sanitization & NaN/Inf clamping checks
        var corrupt = KeyboardSettings()
        corrupt.keyboardHeightScale = .nan
        corrupt.numberRowHeightScale = 99.0
        corrupt.hapticIntensity = -5.0
        corrupt.sheetCornerRadius = .infinity
        corrupt.maxClipboardItems = 9999
        let sanitized = SharedStore.sanitize(corrupt)
        precondition(sanitized.keyboardHeightScale == 0.90)
        precondition(sanitized.numberRowHeightScale == 1.0)
        precondition(sanitized.hapticIntensity == 0.15)
        precondition(sanitized.sheetCornerRadius == 34.0)
        precondition(sanitized.maxClipboardItems == 200)
    }
}
