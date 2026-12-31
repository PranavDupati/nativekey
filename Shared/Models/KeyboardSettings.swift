import Foundation

public struct KeyboardSettings: Codable, Equatable, Sendable {
    public var topBarMode: TopBarDisplayMode = .hybrid
    public var leftPinnedActions: [TopBarAction] = [.clipboard]
    public var rightPinnedActions: [TopBarAction] = [.undo]
    public var appearance: KeyboardAppearancePreference = .dark
    public var showCommaAndPeriod: Bool = true
    public var iPadFloatingMode: Bool = false
    public var enableHaptics: Bool = true
    public var enableKeyPopups: Bool = true
    public var autoCapitalize: Bool = true
    public var enableAutocorrect: Bool = true
    public var doubleSpacePeriod: Bool = true
    public var autoCaptureClipboard: Bool = false
    public var useNativeGlassEffect: Bool = true
    public var maxClipboardItems: Int = 50
    public var sheetCornerRadius: Double = 34.0

    /// Combined list used in full Shortcuts mode.
    public var allPinnedActions: [TopBarAction] {
        var combined: [TopBarAction] = []
        for action in leftPinnedActions + rightPinnedActions where !combined.contains(action) {
            combined.append(action)
        }
        return combined
    }

    public init() {}

    public static let `default` = KeyboardSettings()
}
