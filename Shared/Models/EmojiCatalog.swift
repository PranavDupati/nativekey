import Foundation

public struct EmojiCategory: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let emojis: [String]
}

public enum EmojiCatalog {
    public static let categories: [EmojiCategory] = [
        EmojiCategory(
            id: "smileys",
            title: "Smileys",
            systemImage: "face.smiling",
            emojis: [
                "😀", "😃", "😄", "😁", "😅", "😂", "🤣", "😊", "😇", "🙂", "😉", "😍",
                "🥰", "😘", "😋", "😎", "🤩", "🥳", "😏", "😒", "😔", "🥺", "😢", "😭",
                "😤", "😡", "🤯", "😳", "🥵", "🥶", "😱", "🤔", "🤫", "🤭", "🫡", "😴",
                "🤤", "🤢", "🤧", "😷", "🤗", "🫶", "❤️", "🧡", "💛", "💚", "💙", "💜"
            ]
        ),
        EmojiCategory(
            id: "gestures",
            title: "Hands",
            systemImage: "hand.wave",
            emojis: [
                "👍", "👎", "👌", "🤌", "🤏", "✌️", "🤞", "🤟", "🤘", "🤙", "👈", "👉",
                "👆", "👇", "☝️", "✋", "🤚", "🖐️", "🖖", "👋", "👏", "🙌", "🤝", "🙏",
                "💪", "✍️", "👀", "🧠", "🔥", "✨", "⚡", "💯", "🎉", "🚀", "🌟", "⭐"
            ]
        ),
        EmojiCategory(
            id: "objects",
            title: "Tech",
            systemImage: "iphone",
            emojis: [
                "📱", "💻", "⌨️", "🖥️", "⌚", "🎧", "📷", "🎮", "🔋", "💡", "🔑", "🔒",
                "📎", "📌", "📝", "📅", "⏰", "📧", "💬", "🔍", "⚙️", "🛠️", "📦", "💎",
                "☕", "🍵", "🍕", "🍔", "🍣", "🍎", "🏆", "🎯", "🎵", "🎬", "🏠", "🌍"
            ]
        )
    ]
}
