import Foundation

/// Central local-only persistence layer for NativeKey.
/// Uses the App Group suite when provisioned (e.g., paid Apple Developer account),
/// and transparently falls back to local `UserDefaults.standard` when running on a
/// free Personal Team without App Group entitlements.
public final class SharedStore: @unchecked Sendable {
    public static let shared = SharedStore()
    public static let appGroupIdentifier = "group.com.example.nativekey"

    private let settingsKey = "nativekey.settings.v1"
    private let clipboardKey = "nativekey.clipboard.v1"
    private let learnedWordsKey = "nativekey.learnedWords.v1"
    // shortcut: past the cap, words that sort last are dropped; store insertion order if anyone reaches it
    private let maxLearnedWords = 2000
    private let maxSettingsBytes = 64 * 1024
    private let maxClipboardBytes = 1024 * 1024
    private let maxClipboardCount = 200

    public let userDefaults: UserDefaults
    public let isUsingAppGroup: Bool

    public init(userDefaults: UserDefaults, isUsingAppGroup: Bool = false) {
        self.userDefaults = userDefaults
        self.isUsingAppGroup = isUsingAppGroup
    }

    private convenience init() {
        // Attempt to access the shared App Group container only if available in the sandbox.
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier),
           FileManager.default.fileExists(atPath: containerURL.path),
           let groupDefaults = UserDefaults(suiteName: Self.appGroupIdentifier) {
            self.init(userDefaults: groupDefaults, isUsingAppGroup: true)
        } else {
            self.init(userDefaults: .standard)
        }
    }

    public func loadSettings() -> KeyboardSettings {
        guard let data = userDefaults.data(forKey: settingsKey),
              data.count <= maxSettingsBytes,
              let decoded = try? JSONDecoder().decode(KeyboardSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func saveSettings(_ settings: KeyboardSettings) {
        if let data = try? JSONEncoder().encode(settings), data.count <= maxSettingsBytes {
            userDefaults.set(data, forKey: settingsKey)
        }
    }

    public func loadClipboardItems() -> [ClipboardItem] {
        guard let data = userDefaults.data(forKey: clipboardKey),
              data.count <= maxClipboardBytes,
              let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(maxClipboardCount))
    }

    public func saveClipboardItems(_ items: [ClipboardItem]) {
        let capped = Array(items.prefix(maxClipboardCount))
        if let data = try? JSONEncoder().encode(capped), data.count <= maxClipboardBytes {
            userDefaults.set(data, forKey: clipboardKey)
        }
    }

    public func loadLearnedWords() -> Set<String> {
        guard let list = userDefaults.array(forKey: learnedWordsKey) as? [String] else { return [] }
        return Set(list.prefix(maxLearnedWords).compactMap { raw in
            guard raw.count >= 1, raw.count <= 48,
                  !raw.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
            return raw.lowercased()
        })
    }

    public func saveLearnedWords(_ words: Set<String>) {
        let trimmed = Array(words.filter { $0.count >= 1 && $0.count <= 48 }.sorted().prefix(maxLearnedWords))
        userDefaults.set(trimmed, forKey: learnedWordsKey)
    }

    public func clearAllData() {
        userDefaults.removeObject(forKey: settingsKey)
        userDefaults.removeObject(forKey: clipboardKey)
        userDefaults.removeObject(forKey: learnedWordsKey)
    }

    public var storageDescription: String {
        if isUsingAppGroup {
            return "Shared App Group container (\(Self.appGroupIdentifier)) — fully offline on device."
        }
        return "Local sandboxed storage (UserDefaults.standard) — no App Group entitlement detected (normal for free Personal Team signing)."
    }
}
