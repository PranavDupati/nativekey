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

        let engine = AutocorrectEngine.shared
        precondition(engine.loadedVocabularyCount >= 25_000)
        precondition(engine.correction(for: String(repeating: "q", count: 10000)) == nil)
        precondition(engine.correction(for: "Teh") == "The")
        precondition(engine.correction(for: "dont") == "don't")
        for literal in ["ID", "ill", "lets", "GitHub", "café"] {
            precondition(engine.correction(for: literal) == nil)
        }
        for context in ["a@teh", "https://teh", "a_teh", "#teh", "file.teh", "v2teh", "teh "] {
            precondition(AutocorrectEngine.candidate(in: context) == nil)
        }
        precondition(AutocorrectEngine.candidate(in: "type teh") == "teh")
        engine.ignoreForSession("teh")
        precondition(engine.correction(for: "teh") == nil)
        engine.clearSessionIgnores()
        precondition(engine.correction(for: "teh") == "the")

        let suggestions = SuggestionEngine()
        precondition(SuggestionEngine.extractCurrentWord(from: "my cafe\u{301}") == "café")
        precondition(suggestions.suggestions(for: "Don'").contains("Don't"))
        precondition(suggestions.suggestions(for: nil, maxCount: -1).isEmpty)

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
        print("NativeKey regression checks passed")
    }
}
