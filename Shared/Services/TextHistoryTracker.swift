import Foundation

/// Tracks edits performed by NativeKey during the active input session so Undo and Redo
/// genuinely work inside any app via `UITextDocumentProxy` (Apple does not expose the
/// host app's private `UndoManager` to custom keyboard extensions).
public final class TextHistoryTracker {
    public enum Operation: Equatable, Sendable {
        case inserted(String)
        case deleted(String)
        case replaced(old: String, new: String)
    }

    private var undoStack: [Operation] = []
    private var redoStack: [Operation] = []
    private let maxEntries = 80
    /// True while the newest entry was built from single keystrokes, so typing never merges into a paste.
    private var isTypingBurst = false

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func recordInsert(_ text: String) {
        guard !text.isEmpty else { return }
        redoStack.removeAll()

        // Coalesce consecutive single-word characters into one burst for natural word-by-word undo.
        defer { isTypingBurst = text.count == 1 }
        if isTypingBurst,
           text.count == 1,
           text != " ",
           text != "\n",
           let last = undoStack.last,
           case .inserted(let prev) = last,
           !prev.hasSuffix(" "),
           !prev.hasSuffix("\n"),
           prev.count < 24 {
            undoStack[undoStack.count - 1] = .inserted(prev + text)
        } else {
            undoStack.append(.inserted(text))
        }
        trim()
    }

    public func recordDelete(_ deletedText: String) {
        guard !deletedText.isEmpty else { return }
        redoStack.removeAll()

        if deletedText.count == 1,
           let last = undoStack.last,
           case .deleted(let prev) = last,
           prev.count < 24 {
            // Backspace deletes right-to-left, so prepend.
            undoStack[undoStack.count - 1] = .deleted(deletedText + prev)
        } else {
            undoStack.append(.deleted(deletedText))
        }
        trim()
    }

    public func recordReplacement(of old: String, with new: String) {
        guard old != new else { return }
        redoStack.removeAll()
        undoStack.append(.replaced(old: old, new: new))
        trim()
    }

    /// Convert either direction of a history operation into one suffix replacement.
    public func popEdit(undo: Bool) -> (remove: String, insert: String)? {
        guard let operation = undo ? popUndo() : popRedo() else { return nil }
        switch operation {
        case .inserted(let text): return undo ? (text, "") : ("", text)
        case .deleted(let text): return undo ? ("", text) : (text, "")
        case .replaced(let old, let new): return undo ? (new, old) : (old, new)
        }
    }
    public func popUndo() -> Operation? {
        guard let op = undoStack.popLast() else { return nil }
        redoStack.append(op)
        return op
    }

    public func popRedo() -> Operation? {
        guard let op = redoStack.popLast() else { return nil }
        undoStack.append(op)
        return op
    }

    public func reset() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private func trim() {
        if undoStack.count > maxEntries {
            undoStack.removeFirst(undoStack.count - maxEntries)
        }
    }
}
