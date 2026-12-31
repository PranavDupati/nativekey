import Foundation

/// Ultra-lightweight, zero-allocation-spike offline word suggestion engine.
/// Uses our compact bundled lexicon instead of loading `UITextChecker`'s heavy
/// linguistic dictionaries inside the keyboard extension's tight memory budget.
@MainActor
public final class SuggestionEngine {
    private static let starterWords = ["I", "The", "I'm", "And", "We"]
    private static let nextWordHints: [String: [String]] = [
        "i": ["am", "think", "will", "just", "love"],
        "i'm": ["on", "going", "not", "here", "good"],
        "the": ["best", "way", "new", "same", "first"],
        "thank": ["you", "you!", "god", "heavens", "goodness"],
        "see": ["you", "what", "how", "if", "this"],
        "how": ["are", "is", "about", "many", "long"],
        "are": ["you", "we", "they", "there", "all"],
        "on": ["my", "the", "your", "time", "it"],
        "my": ["way", "phone", "iPad", "friend", "mind"],
        "can": ["you", "I", "we", "it", "be"],
        "let": ["me", "us", "it", "them", "him"],
        "let's": ["go", "do", "try", "see", "meet"],
        "good": ["morning", "night", "idea", "job", "luck"],
        "sounds": ["good", "great", "awesome", "fun", "fair"],
        "what": ["is", "are", "time", "about", "do"],
        "where": ["are", "is", "did", "can", "you"]
    ]

    private static let extraTerms: [String] = [
        "nativekey", "Apple", "iPhone", "iPad", "Swift", "Xcode", "GitHub", "clipboard"
    ]

    private static let terms: [(word: String, lower: String)] = {
        var seen = Set<String>()
        return (extraTerms + SwipeTypingEngine.lexiconWords).compactMap { word in
            let lower = word.lowercased()
            return seen.insert(lower).inserted ? (word, lower) : nil
        }
    }()

    public init() {}

    public func suggestions(for contextBeforeCursor: String?, maxCount: Int = 3) -> [String] {
        guard maxCount > 0 else { return [] }
        guard let context = contextBeforeCursor, !context.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        if context.hasSuffix(" ") || context.hasSuffix("\n") {
            let previousWord = context
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: CharacterSet.whitespacesAndNewlines)
                .last?
                .lowercased() ?? ""
            if let hints = Self.nextWordHints[previousWord] {
                return Array(hints.prefix(maxCount))
            }
            return Array(Self.starterWords.prefix(maxCount))
        }

        let currentWord = Self.extractCurrentWord(from: context)
        guard !currentWord.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        let lower = currentWord.lowercased()
        let isCap = currentWord.first?.isUppercase == true
        var results: [String] = []

        // First check exact match / high-frequency prefix matches from our curated lexicon.
        for (raw, candLower) in Self.terms {
            if candLower.hasPrefix(lower) {
                let formatted = (isCap && raw == candLower) ? raw.prefix(1).uppercased() + raw.dropFirst() : raw
                if !results.contains(where: { $0.caseInsensitiveCompare(formatted) == .orderedSame }) {
                    results.append(formatted)
                }
                if results.count >= maxCount { break }
            }
        }

        if results.isEmpty {
            return Array(Self.starterWords.prefix(maxCount))
        }

        for fallback in Self.starterWords where results.count < maxCount {
            if !results.contains(where: { $0.caseInsensitiveCompare(fallback) == .orderedSame }) {
                results.append(fallback)
            }
        }

        return Array(results.prefix(maxCount))
    }

    public static func extractCurrentWord(from context: String) -> String {
        var start = context.endIndex
        while start > context.startIndex {
            let previous = context.index(before: start)
            let ch = context[previous]
            guard ch.isLetter || ch.isNumber || ch == "'" || ch == "’" else { break }
            start = previous
        }
        return String(context[start...])
    }
}
