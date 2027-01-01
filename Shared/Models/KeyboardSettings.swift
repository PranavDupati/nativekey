import Foundation

public enum OneHandedMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case left
    case center
    case right

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .left: return "Left"
        case .center: return "Full"
        case .right: return "Right"
        }
    }

    public var systemImage: String {
        switch self {
        case .left: return "keyboard.onehanded.left"
        case .center: return "keyboard"
        case .right: return "keyboard.onehanded.right"
        }
    }
}

public enum AutocorrectIntensity: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case light
    case balanced
    case aggressive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .balanced: return "Balanced"
        case .aggressive: return "Aggressive"
        }
    }

    public var description: String {
        switch self {
        case .off: return "No automatic corrections. Suggestions still appear."
        case .light: return "Fixes contractions and obvious 1-key typos only."
        case .balanced: return "Standard QWERTY-weighted SymSpell autocorrect."
        case .aggressive: return "Fixes 1–2 edit typos, transpositions, and favors common words."
        }
    }
}

public enum SpaceSideKeyAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case comma
    case period
    case clipboard
    case dismiss
    case emoji
    case undo
    case redo
    case paste
    case copy
    case settings
    case cursorLeft
    case cursorRight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .comma: return "Comma (,)"
        case .period: return "Period (.)"
        case .clipboard: return "Clipboard"
        case .dismiss: return "Hide Keyboard"
        case .emoji: return "Emoji"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .paste: return "Paste"
        case .copy: return "Copy"
        case .settings: return "Settings"
        case .cursorLeft: return "Cursor Left"
        case .cursorRight: return "Cursor Right"
        }
    }

    public var topBarAction: TopBarAction? {
        switch self {
        case .comma, .period: return nil
        case .clipboard: return .clipboard
        case .dismiss: return .dismiss
        case .emoji: return .emoji
        case .undo: return .undo
        case .redo: return .redo
        case .paste: return .paste
        case .copy: return .copy
        case .settings: return .settings
        case .cursorLeft: return .cursorLeft
        case .cursorRight: return .cursorRight
        }
    }

    public var systemImage: String? {
        topBarAction?.systemImage
    }
}

public struct KeyboardSettings: Codable, Equatable, Sendable {
    public var showTopBar: Bool = false
    public var topBarMode: TopBarDisplayMode = .hybrid
    public var leftPinnedActions: [TopBarAction] = [.clipboard]
    public var rightPinnedActions: [TopBarAction] = [.undo]
    public var leftSpaceSideKey: SpaceSideKeyAction = .comma
    public var rightSpaceSideKey: SpaceSideKeyAction = .clipboard
    public var appearance: KeyboardAppearancePreference = .system
    public var showCommaAndPeriod: Bool = true
    public var showNumberRow: Bool = true
    public var numberRowHeightScale: Double = 1.0
    public var keyboardHeightScale: Double = 0.90
    public var oneHandedMode: OneHandedMode = .center
    public var iPadFloatingMode: Bool = false
    public var enableHaptics: Bool = true
    public var hapticIntensity: Double = 0.55
    public var enableKeyPopups: Bool = true
    public var enableKeyFlicks: Bool = true
    public var showSymbolFlickHints: Bool = false
    public var bubbleTopBarActions: Bool = false
    public var autoCapitalize: Bool = true
    public var enableAutocorrect: Bool = true
    public var autocorrectIntensity: AutocorrectIntensity = .balanced
    public var doubleSpacePeriod: Bool = true
    public var autoCaptureClipboard: Bool = false
    public var useNativeGlassEffect: Bool = true
    public var maxClipboardItems: Int = 50
    public var sheetCornerRadius: Double = 34.0

    /// Effective autocorrect intensity, honoring legacy `enableAutocorrect == false`.
    public var effectiveAutocorrectIntensity: AutocorrectIntensity {
        enableAutocorrect ? autocorrectIntensity : .off
    }

    /// Combined list used in full Shortcuts mode.
    public var allPinnedActions: [TopBarAction] {
        var combined: [TopBarAction] = []
        for action in leftPinnedActions + rightPinnedActions where !combined.contains(action) {
            combined.append(action)
        }
        return combined
    }

    public init() {}

    // Keep existing preferences when an upgrade introduces new settings. Each value is decoded on its
    // own, so one unknown value cannot reset all the others.
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        showTopBar = (try? values.decodeIfPresent(Bool.self, forKey: .showTopBar)) ?? showTopBar
        topBarMode = (try? values.decodeIfPresent(TopBarDisplayMode.self, forKey: .topBarMode)) ?? topBarMode
        leftPinnedActions = (try? values.decodeIfPresent([TopBarAction].self, forKey: .leftPinnedActions)) ?? leftPinnedActions
        rightPinnedActions = (try? values.decodeIfPresent([TopBarAction].self, forKey: .rightPinnedActions)) ?? rightPinnedActions
        leftSpaceSideKey = (try? values.decodeIfPresent(SpaceSideKeyAction.self, forKey: .leftSpaceSideKey)) ?? leftSpaceSideKey
        rightSpaceSideKey = (try? values.decodeIfPresent(SpaceSideKeyAction.self, forKey: .rightSpaceSideKey)) ?? rightSpaceSideKey
        appearance = (try? values.decodeIfPresent(KeyboardAppearancePreference.self, forKey: .appearance)) ?? appearance
        showCommaAndPeriod = (try? values.decodeIfPresent(Bool.self, forKey: .showCommaAndPeriod)) ?? showCommaAndPeriod
        showNumberRow = (try? values.decodeIfPresent(Bool.self, forKey: .showNumberRow)) ?? showNumberRow
        let numScale = (try? values.decodeIfPresent(Double.self, forKey: .numberRowHeightScale)) ?? numberRowHeightScale
        numberRowHeightScale = numScale
        let kbScale = (try? values.decodeIfPresent(Double.self, forKey: .keyboardHeightScale)) ?? keyboardHeightScale
        keyboardHeightScale = kbScale
        oneHandedMode = (try? values.decodeIfPresent(OneHandedMode.self, forKey: .oneHandedMode)) ?? oneHandedMode
        iPadFloatingMode = (try? values.decodeIfPresent(Bool.self, forKey: .iPadFloatingMode)) ?? iPadFloatingMode
        enableHaptics = (try? values.decodeIfPresent(Bool.self, forKey: .enableHaptics)) ?? enableHaptics
        let rawHaptic = (try? values.decodeIfPresent(Double.self, forKey: .hapticIntensity)) ?? hapticIntensity
        hapticIntensity = rawHaptic
        enableKeyPopups = (try? values.decodeIfPresent(Bool.self, forKey: .enableKeyPopups)) ?? enableKeyPopups
        enableKeyFlicks = (try? values.decodeIfPresent(Bool.self, forKey: .enableKeyFlicks)) ?? enableKeyFlicks
        showSymbolFlickHints = (try? values.decodeIfPresent(Bool.self, forKey: .showSymbolFlickHints)) ?? showSymbolFlickHints
        bubbleTopBarActions = (try? values.decodeIfPresent(Bool.self, forKey: .bubbleTopBarActions)) ?? bubbleTopBarActions
        autoCapitalize = (try? values.decodeIfPresent(Bool.self, forKey: .autoCapitalize)) ?? autoCapitalize
        enableAutocorrect = (try? values.decodeIfPresent(Bool.self, forKey: .enableAutocorrect)) ?? enableAutocorrect
        autocorrectIntensity = (try? values.decodeIfPresent(AutocorrectIntensity.self, forKey: .autocorrectIntensity)) ?? (enableAutocorrect ? .balanced : .off)
        doubleSpacePeriod = (try? values.decodeIfPresent(Bool.self, forKey: .doubleSpacePeriod)) ?? doubleSpacePeriod
        autoCaptureClipboard = (try? values.decodeIfPresent(Bool.self, forKey: .autoCaptureClipboard)) ?? autoCaptureClipboard
        useNativeGlassEffect = (try? values.decodeIfPresent(Bool.self, forKey: .useNativeGlassEffect)) ?? useNativeGlassEffect
        maxClipboardItems = (try? values.decodeIfPresent(Int.self, forKey: .maxClipboardItems)) ?? maxClipboardItems
        sheetCornerRadius = (try? values.decodeIfPresent(Double.self, forKey: .sheetCornerRadius)) ?? sheetCornerRadius
        self = sanitized()
    }

    /// Finite-safe clamping shared by decoding and persistence so corrupt plists can never inject NaN/Inf.
    public func sanitized() -> KeyboardSettings {
        var out = self
        func clampFinite(_ v: Double, _ lo: Double, _ hi: Double, fallback: Double) -> Double {
            guard v.isFinite else { return fallback }
            return min(hi, max(lo, v))
        }
        out.numberRowHeightScale = clampFinite(out.numberRowHeightScale, 0.62, 1.0, fallback: 1.0)
        out.keyboardHeightScale = clampFinite(out.keyboardHeightScale, 0.80, 1.25, fallback: 0.90)
        out.hapticIntensity = clampFinite(out.hapticIntensity, 0.15, 1.0, fallback: 0.55)
        out.sheetCornerRadius = clampFinite(out.sheetCornerRadius, 12.0, 48.0, fallback: 34.0)
        out.maxClipboardItems = min(200, max(5, out.maxClipboardItems))
        return out
    }

    public static let `default` = KeyboardSettings()
}
