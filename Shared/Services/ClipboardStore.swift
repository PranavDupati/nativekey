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

    @discardableResult
    public func add(_ rawText: String, sourceNote: String = "Clipboard") -> Bool {
        let size = rawText.utf8.count
        guard size <= Self.maxClipBytes, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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
