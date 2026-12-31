import Foundation

public struct ClipboardItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    public var createdAt: Date
    public var isPinned: Bool
    public var sourceNote: String

    public init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = Date(),
        isPinned: Bool = false,
        sourceNote: String = "Local"
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.isPinned = isPinned
        self.sourceNote = sourceNote
    }

    public var previewText: String {
        let trimmed = text.replacingOccurrences(of: "\n", with: " ↵ ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(Whitespace)" : trimmed
    }

    public var characterCountLabel: String {
        "\(text.count) chars"
    }
}
