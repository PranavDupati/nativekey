import Foundation
import Combine

/// Central local-only persistence layer for NativeKey.
/// Uses the App Group suite when provisioned (e.g., paid Apple Developer account),
/// and transparently falls back to local `UserDefaults.standard` when running on a
/// free Personal Team without App Group entitlements.
public final class SharedStore: @unchecked Sendable {
    public static let shared = SharedStore()
    public static let appGroupIdentifier = "group.com.example.nativekey"

    private let settingsKey = "nativekey.settings.v1"
    private let clipboardKey = "nativekey.clipboard.v1"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public let userDefaults: UserDefaults
    public let isUsingAppGroup: Bool

    private init() {
        // Attempt to access the shared App Group container only if available in the sandbox.
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier),
           FileManager.default.fileExists(atPath: containerURL.path),
           let groupDefaults = UserDefaults(suiteName: Self.appGroupIdentifier) {
            self.userDefaults = groupDefaults
            self.isUsingAppGroup = true
        } else {
            self.userDefaults = .standard
            self.isUsingAppGroup = false
        }
    }

    public func loadSettings() -> KeyboardSettings {
        guard let data = userDefaults.data(forKey: settingsKey),
              let decoded = try? decoder.decode(KeyboardSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func saveSettings(_ settings: KeyboardSettings) {
        if let data = try? encoder.encode(settings) {
            userDefaults.set(data, forKey: settingsKey)
        }
    }

    public func loadClipboardItems() -> [ClipboardItem] {
        guard let data = userDefaults.data(forKey: clipboardKey),
              let decoded = try? decoder.decode([ClipboardItem].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveClipboardItems(_ items: [ClipboardItem]) {
        if let data = try? encoder.encode(items) {
            userDefaults.set(data, forKey: clipboardKey)
        }
    }

    public func clearAllData() {
        userDefaults.removeObject(forKey: settingsKey)
        userDefaults.removeObject(forKey: clipboardKey)
    }

    public var storageDescription: String {
        if isUsingAppGroup {
            return "Shared App Group container (\(Self.appGroupIdentifier)) — fully offline on device."
        }
        return "Local sandboxed storage (UserDefaults.standard) — no App Group entitlement detected (normal for free Personal Team signing)."
    }
}
