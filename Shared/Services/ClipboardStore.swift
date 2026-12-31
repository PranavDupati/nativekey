import Foundation
import Combine

/// Local-only clipboard history manager with deduplication, pinning, and size limits.
/// Zero network calls, zero telemetry — everything stays inside the device sandbox.
@MainActor
public final class ClipboardStore: ObservableObject {
    @Published public private(set) var items: [ClipboardItem] = []

    private let store: SharedStore
    private let maxItemsProvider: () -> Int

    public init(
        store: SharedStore = .shared,
        maxItemsProvider: @escaping () -> Int = { SharedStore.shared.loadSettings().maxClipboardItems }
    ) {
        self.store = store
        self.maxItemsProvider = maxItemsProvider
        self.items = store.loadClipboardItems()
        sortItems()
    }

    public func reload() {
        items = store.loadClipboardItems()
        sortItems()
    }

    @discardableResult
    public func add(_ rawText: String, sourceNote: String = "Clipboard") -> Bool {
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }

        // A full set of pins leaves no room for an unpinned clip, even a duplicate.
        let limit = max(5, maxItemsProvider())
        if items.lazy.filter(\.isPinned).count >= limit,
           !items.contains(where: { $0.isPinned && $0.text == rawText }) {
            return false
        }

        // Deduplicate by moving existing item to top while preserving pin state.
        if let existingIndex = items.firstIndex(where: { $0.text == rawText }) {
            let existing = items.remove(at: existingIndex)
            let updated = ClipboardItem(
                id: existing.id,
                text: existing.text,
                createdAt: Date(),
                isPinned: existing.isPinned,
                sourceNote: existing.sourceNote
            )
            items.insert(updated, at: 0)
        } else {
            let newItem = ClipboardItem(text: rawText, createdAt: Date(), isPinned: false, sourceNote: sourceNote)
            items.insert(newItem, at: 0)
        }

        trimToLimit(limit)
        sortItems()
        persist()
        return true
    }

    public func togglePin(_ item: ClipboardItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isPinned.toggle()
        sortItems()
        persist()
    }

    public func delete(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        persist()
    }

    public func clearUnpinned() {
        items.removeAll { !$0.isPinned }
        persist()
    }

    public func clearAll() {
        items.removeAll()
        persist()
    }

    public func seedDemoItemsIfEmpty() {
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
        let pinned = items.filter(\.isPinned)
        var unpinned = items.filter { !$0.isPinned }
        let allowedUnpinned = max(0, limit - pinned.count)
        if unpinned.count > allowedUnpinned {
            unpinned = Array(unpinned.prefix(allowedUnpinned))
        }
        items = pinned + unpinned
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
