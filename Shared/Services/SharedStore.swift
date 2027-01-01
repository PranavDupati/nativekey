import Foundation
#if os(iOS)
import CryptoKit
import Security
#endif

/// Central local-only persistence layer for NativeKey.
/// - Uses the App Group suite when provisioned (e.g., paid Apple Developer account),
///   and transparently falls back to local `UserDefaults.standard` otherwise.
/// - On iOS, encrypts clipboard history at rest using AES-256-GCM (`CryptoKit`) with a
///   device-only Keychain key (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, non-syncable),
///   excluded from iCloud backups and protected with `completeUnlessOpen`.
/// - Reuses static JSON coders and strictly clamps/validates decoded settings and clips.
public final class SharedStore: @unchecked Sendable {
    public static let shared = SharedStore()
    public static let appGroupIdentifier = "group.com.example.nativekey"

    private let settingsKey = "nativekey.settings.v1"
    private let clipboardKey = "nativekey.clipboard.v1"
    private let learnedWordsKey = "nativekey.learnedWords.v1"
    private let maxLearnedWords = 2000
    private let maxSettingsBytes = 64 * 1024
    private let maxClipboardBytes = 1024 * 1024
    private let maxClipboardCount = 200

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public let userDefaults: UserDefaults
    public let isUsingAppGroup: Bool
    private let useEncryptedClipboardFile: Bool

    public init(userDefaults: UserDefaults, isUsingAppGroup: Bool = false) {
        self.userDefaults = userDefaults
        self.isUsingAppGroup = isUsingAppGroup
        self.useEncryptedClipboardFile = false
    }

    private init(userDefaults: UserDefaults, isUsingAppGroup: Bool, useEncryptedClipboardFile: Bool) {
        self.userDefaults = userDefaults
        self.isUsingAppGroup = isUsingAppGroup
        self.useEncryptedClipboardFile = useEncryptedClipboardFile
    }

    private convenience init() {
        // Attempt to access the shared App Group container only if available in the sandbox.
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier),
           FileManager.default.fileExists(atPath: containerURL.path),
           let groupDefaults = UserDefaults(suiteName: Self.appGroupIdentifier) {
            self.init(userDefaults: groupDefaults, isUsingAppGroup: true, useEncryptedClipboardFile: true)
        } else {
            self.init(userDefaults: .standard, isUsingAppGroup: false, useEncryptedClipboardFile: true)
        }
    }

    public func loadSettings() -> KeyboardSettings {
        guard let data = userDefaults.data(forKey: settingsKey),
              data.count <= maxSettingsBytes,
              let decoded = try? Self.decoder.decode(KeyboardSettings.self, from: data) else {
            return .default
        }
        return Self.sanitize(decoded)
    }

    public func saveSettings(_ settings: KeyboardSettings) {
        let clean = Self.sanitize(settings)
        if let data = try? Self.encoder.encode(clean), data.count <= maxSettingsBytes {
            userDefaults.set(data, forKey: settingsKey)
        }
    }

    public static func sanitize(_ s: KeyboardSettings) -> KeyboardSettings {
        var out = s
        func clampFinite(_ v: Double, _ lo: Double, _ hi: Double, fallback: Double) -> Double {
            guard v.isFinite else { return fallback }
            return min(hi, max(lo, v))
        }
        out.keyboardHeightScale = clampFinite(out.keyboardHeightScale, 0.80, 1.25, fallback: 1.0)
        out.numberRowHeightScale = clampFinite(out.numberRowHeightScale, 0.62, 1.0, fallback: 1.0)
        out.hapticIntensity = clampFinite(out.hapticIntensity, 0.15, 1.0, fallback: 0.55)
        out.sheetCornerRadius = clampFinite(out.sheetCornerRadius, 12.0, 48.0, fallback: 34.0)
        out.maxClipboardItems = min(200, max(5, out.maxClipboardItems))
        return out
    }

    public func loadClipboardItems() -> [ClipboardItem] {
        let rawData: Data?
        #if os(iOS)
        if useEncryptedClipboardFile {
            if let encrypted = loadEncryptedClipboardData() {
                rawData = encrypted
            } else if let legacy = userDefaults.data(forKey: clipboardKey), legacy.count <= maxClipboardBytes {
                // One-time migration off legacy plaintext UserDefaults into encrypted file storage.
                saveEncryptedClipboardData(legacy)
                userDefaults.removeObject(forKey: clipboardKey)
                rawData = legacy
            } else {
                rawData = nil
            }
        } else {
            rawData = userDefaults.data(forKey: clipboardKey)
        }
        #else
        rawData = userDefaults.data(forKey: clipboardKey)
        #endif

        guard let data = rawData,
              data.count <= maxClipboardBytes,
              let decoded = try? Self.decoder.decode([ClipboardItem].self, from: data) else {
            return []
        }
        return decoded.prefix(maxClipboardCount).compactMap { item in
            guard item.text.utf8.count <= 64 * 1024,
                  !item.text.contains("\0"),
                  item.sourceNote.count <= 64 else { return nil }
            return item
        }
    }

    public func saveClipboardItems(_ items: [ClipboardItem]) {
        let capped = Array(items.prefix(maxClipboardCount))
        guard let data = try? Self.encoder.encode(capped), data.count <= maxClipboardBytes else { return }
        #if os(iOS)
        if useEncryptedClipboardFile {
            if saveEncryptedClipboardData(data) {
                userDefaults.removeObject(forKey: clipboardKey)
                return
            }
        }
        #endif
        userDefaults.set(data, forKey: clipboardKey)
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
        #if os(iOS)
        if useEncryptedClipboardFile {
            if let url = Self.clipboardFileURL(appGroupID: isUsingAppGroup ? Self.appGroupIdentifier : nil) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        #endif
    }

    public var storageDescription: String {
        if isUsingAppGroup {
            return "Encrypted App Group storage (\(Self.appGroupIdentifier)) — fully offline on device."
        }
        return "Local sandboxed storage with AES-256-GCM clipboard encryption — offline, excluded from backup."
    }

    #if os(iOS)
    private static let keychainService = "com.nativekey.clipboard.key.v1"
    private static let keychainAccount = "aes256gcm"

    private static func clipboardFileURL(appGroupID: String?) -> URL? {
        let fm = FileManager.default
        let base: URL?
        if let appGroupID,
           let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            base = groupURL.appendingPathComponent("Library/Application Support", isDirectory: true)
        } else {
            base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        }
        guard let dir = base else { return nil }
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.completeUnlessOpen
            ])
        }
        return dir.appendingPathComponent("clipboard.enc")
    }

    private func loadOrCreateSymmetricKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let keyData = result as? Data, keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: raw
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return (status == errSecSuccess) ? key : nil
    }

    private func loadEncryptedClipboardData() -> Data? {
        guard let url = Self.clipboardFileURL(appGroupID: isUsingAppGroup ? Self.appGroupIdentifier : nil),
              let combined = try? Data(contentsOf: url),
              combined.count <= maxClipboardBytes + 64,
              let key = loadOrCreateSymmetricKey(),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key) else {
            return nil
        }
        return plain
    }

    @discardableResult
    private func saveEncryptedClipboardData(_ plaintext: Data) -> Bool {
        guard let url = Self.clipboardFileURL(appGroupID: isUsingAppGroup ? Self.appGroupIdentifier : nil),
              let key = loadOrCreateSymmetricKey(),
              let box = try? AES.GCM.seal(plaintext, using: key),
              let combined = box.combined else {
            return false
        }
        do {
            try combined.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = url
            try? mutableURL.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }
    #endif
}
