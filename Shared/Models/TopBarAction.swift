import Foundation

/// Shortcuts that can be pinned to the customizable top bar of NativeKey.
public enum TopBarAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case clipboard
    case undo
    case redo
    case paste
    case copy
    // Preserve the stored identifier used by earlier versions.
    case selectAll
    case cursorLeft
    case cursorRight
    case emoji
    case predictions
    case settings
    case dismiss

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clipboard: return "Clipboard"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .paste: return "Paste"
        case .copy: return "Copy"
        case .selectAll: return "Jump Back"
        case .cursorLeft: return "Cursor Left"
        case .cursorRight: return "Cursor Right"
        case .emoji: return "Emoji"
        case .predictions: return "Suggestions"
        case .settings: return "Settings"
        case .dismiss: return "Hide Keyboard"
        }
    }

    public var shortLabel: String {
        switch self {
        case .clipboard: return "Clips"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .paste: return "Paste"
        case .copy: return "Copy"
        case .selectAll: return "Back"
        case .cursorLeft: return "Left"
        case .cursorRight: return "Right"
        case .emoji: return "Emoji"
        case .predictions: return "Words"
        case .settings: return "Tune"
        case .dismiss: return "Hide"
        }
    }

    public var systemImage: String {
        switch self {
        case .clipboard: return "doc.on.clipboard"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .paste: return "clipboard"
        case .copy: return "doc.on.doc"
        case .selectAll: return "arrow.backward.to.line"
        case .cursorLeft: return "chevron.left"
        case .cursorRight: return "chevron.right"
        case .emoji: return "face.smiling"
        case .predictions: return "text.word.spacing"
        case .settings: return "gearshape"
        case .dismiss: return "keyboard.chevron.compact.down"
        }
    }

    /// Solid filled SF Symbol variant used inside Function-style borderless frosted bubbles.
    public var filledSystemImage: String {
        switch self {
        case .clipboard: return "doc.on.clipboard.fill"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .paste: return "clipboard.fill"
        case .copy: return "doc.on.doc.fill"
        case .selectAll: return "arrow.backward.to.line"
        case .cursorLeft: return "chevron.left"
        case .cursorRight: return "chevron.right"
        case .emoji: return "face.smiling.fill"
        case .predictions: return "text.word.spacing"
        case .settings: return "gearshape.fill"
        case .dismiss: return "keyboard.chevron.compact.down.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .clipboard: return "Open local clipboard history drawer"
        case .undo: return "Undo the last typing burst or delete"
        case .redo: return "Reapply the last undone edit"
        case .paste: return "Insert current clipboard text"
        case .copy: return "Copy selected text into history"
        case .selectAll: return "Move to the start of the text available before the cursor"
        case .cursorLeft: return "Move cursor one character left"
        case .cursorRight: return "Move cursor one character right"
        case .emoji: return "Toggle the built-in emoji drawer"
        case .predictions: return "Switch between shortcuts and predictions"
        case .settings: return "Open quick autocorrect & typing settings drawer"
        case .dismiss: return "Dismiss the keyboard sheet"
        }
    }
}

public enum TopBarDisplayMode: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Screenshot-accurate 3-slot prediction bar with thin vertical dividers, plus a trailing pinned quick button.
    case predictions
    /// Full customizable shortcut bar with your pinned buttons.
    case shortcuts
    /// Balanced hybrid: pinned shortcuts on the left, live predictions on the right.
    case hybrid

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .predictions: return "Predictions (iOS 27)"
        case .shortcuts: return "Pinned Shortcuts"
        case .hybrid: return "Hybrid Bar"
        }
    }

    public var description: String {
        switch self {
        case .predictions: return "Matches the screenshot's 3-slot word bar with vertical dividers."
        case .shortcuts: return "Shows only your pinned quick-action buttons."
        case .hybrid: return "Pins shortcuts on both left & right sides beside live predictions."
        }
    }
}

public enum KeyboardAppearancePreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Match System"
        case .dark: return "Dark Glass"
        case .light: return "Light Glass"
        }
    }
}
