import Foundation
import Combine

/// Local-only clipboard history manager with deduplication, pinning, and size limits.
/// Zero network calls, zero telemetry — everything stays inside the device sandbox.
@MainActor
public final class ClipboardStore: ObservableObject {
    @Published public private(set) var items: [ClipboardItem] = []

    private let store: SharedStore
    private let maxItemsProvider: () -> Int
    private static let maxClipBytes = 64 * 1024
    private static let maxTotalBytes = 512 * 1024
    private static let secretPrefixes: [String] = [
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",
        "glpat-", "xoxb-", "xoxp-", "xoxa-", "xoxs-",
        "sk_live_", "sk_test_", "pk_live_", "sk-proj-", "sk-ant-",
        "AKIA", "ASIA", "AIza", "EAAG", "npm_", "pypi-",
        "SG.", "hf_", "dop_v1_", "sbp_", "ssh-rsa ", "ssh-ed25519 ",
        "Bearer ", "Basic "
    ]
    private static let credentialURLSchemes: [String] = [
        "postgres://", "postgresql://", "mysql://", "mongodb://", "mongodb+srv://", "redis://", "amqp://"
    ]

    public init(
        store: SharedStore = .shared,
        maxItemsProvider: (() -> Int)? = nil
    ) {
        self.store = store
        self.maxItemsProvider = maxItemsProvider ?? { store.loadSettings().maxClipboardItems }
        reload()
    }

    public func reload() {
        items = store.loadClipboardItems()
        sortItems()
    }

    /// Detects common high-risk secrets (tokens, private keys, JWTs, DB URLs, OTPs, and Luhn-valid cards)
    /// so silent auto-capture does not persist credentials into local clipboard history.
    public static func looksLikeSecret(_ text: String) -> Bool {
        if text.utf8.count > maxClipBytes { return true }
        if text.contains("-----BEGIN ") && text.contains("PRIVATE KEY") { return true }
        for prefix in secretPrefixes where text.contains(prefix) {
            return true
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 6 && trimmed.count <= 8 && trimmed.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
            return true
        }
        if isLikelyJWT(trimmed) { return true }
        let lower = text.lowercased()
        for scheme in credentialURLSchemes where lower.contains(scheme) && text.contains("@") {
            return true
        }
        if isLuhnValidCard(trimmed) { return true }
        return false
    }

    private static func isLikelyJWT(_ s: String) -> Bool {
        guard s.hasPrefix("eyJ"), s.count >= 30, !s.contains(" ") else { return false }
        var dots = 0
        for b in s.utf8 {
            if b == 0x2E { dots += 1 }
            else if !((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2D || b == 0x5F) {
                return false
            }
        }
        return dots == 2
    }

    private static func isLuhnValidCard(_ s: String) -> Bool {
        guard s.count >= 13 && s.count <= 24 else { return false }
        var digits: [Int] = []
        digits.reserveCapacity(19)
        for b in s.utf8 {
            if b >= 0x30 && b <= 0x39 {
                digits.append(Int(b - 0x30))
            } else if b != 0x20 && b != 0x2D {
                return false
            }
        }
        guard digits.count >= 13 && digits.count <= 19 else { return false }
        var sum = 0
        var shouldDouble = false
        for i in stride(from: digits.count - 1, through: 0, by: -1) {
            var d = digits[i]
            if shouldDouble {
                d *= 2
                if d > 9 { d -= 9 }
            }
            sum += d
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    @discardableResult
    public func add(_ rawText: String, sourceNote: String = "Clipboard") -> Bool {
        let size = rawText.utf8.count
        guard size > 0, size <= Self.maxClipBytes,
              !rawText.contains("\0"),
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if sourceNote == "ClipboardAuto", Self.looksLikeSecret(rawText) {
            return false
        }
        reload()

        // Reject before eviction when the pins alone leave insufficient room.
        let limit = max(5, maxItemsProvider())
        let existingIndex = items.firstIndex { $0.text == rawText }
        if existingIndex.map({ items[$0].isPinned }) != true {
            let pins = items.prefix(while: \.isPinned)
            guard pins.count < limit,
                  pins.reduce(size, { $0 + $1.text.utf8.count }) <= Self.maxTotalBytes else { return false }
        }

        // Deduplicate by moving existing item to top while preserving pin state.
        if let existingIndex {
            items[existingIndex].createdAt = Date()
        } else {
            let newItem = ClipboardItem(text: rawText, createdAt: Date(), isPinned: false, sourceNote: sourceNote)
            items.insert(newItem, at: 0)
        }

        sortItems()
        trimToLimit(limit)
        persist()
        return true
    }

    @discardableResult
    public func togglePin(_ item: ClipboardItem) -> Bool {
        reload()
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              items[idx].isPinned || items.prefix(while: \.isPinned).count < max(5, maxItemsProvider()) else {
            return false
        }
        items[idx].isPinned.toggle()
        sortItems()
        persist()
        return true
    }

    public func delete(_ item: ClipboardItem) {
        reload()
        items.removeAll { $0.id == item.id }
        persist()
    }

    public func clearUnpinned() {
        reload()
        items.removeAll { !$0.isPinned }
        persist()
    }

    public func clearAll() {
        items.removeAll()
        persist()
    }

    public func seedDemoItemsIfEmpty() {
        reload()
        guard items.isEmpty else { return }
        let samples = [
            ClipboardItem(text: "Meeting moved to 3:30 PM — see you in Room B!", createdAt: Date().addingTimeInterval(-180), isPinned: true, sourceNote: "Sample"),
            ClipboardItem(text: "Pick up groceries: milk, eggs, coffee beans, sourdough.", createdAt: Date().addingTimeInterval(-900), isPinned: false, sourceNote: "Sample"),
            ClipboardItem(text: "hello@example.com", createdAt: Date().addingTimeInterval(-3600), isPinned: false, sourceNote: "Sample")
        ]
        items = samples
        sortItems()
        persist()
    }

    private func trimToLimit(_ limit: Int) {
        var bytes = items.reduce(0) { $0 + $1.text.utf8.count }
        while items.count > limit || bytes > Self.maxTotalBytes {
            guard let oldest = items.last, !oldest.isPinned else { break }
            bytes -= oldest.text.utf8.count
            items.removeLast()
        }
    }

    private func sortItems() {
        items.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private func persist() {
        store.saveClipboardItems(items)
    }
}
