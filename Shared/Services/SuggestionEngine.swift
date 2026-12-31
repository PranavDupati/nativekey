import Foundation

/// Ultra-lightweight, bucketed offline word suggestion engine.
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

    private struct IndexedWord {
        let raw: String
        let lower: String
        let preservesCase: Bool
    }

    /// First-letter buckets with precomputed lowercase forms (~20× fewer comparisons per keystroke).
    private static let buckets: [Character: [IndexedWord]] = {
        var map: [Character: [IndexedWord]] = [:]
        var seen = Set<String>()
        for raw in extraTerms + SwipeTypingEngine.uniqueLexiconWords {
            let lower = raw.lowercased()
            guard let first = lower.first, seen.insert(lower).inserted else { continue }
            map[first, default: []].append(IndexedWord(raw: raw, lower: lower, preservesCase: raw != lower))
        }
        return map
    }()

    public init() {}

    public func suggestions(for contextBeforeCursor: String?, maxCount: Int = 3) -> [String] {
        guard maxCount > 0 else { return [] }
        guard let context = contextBeforeCursor, !context.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        if context.hasSuffix(" ") || context.hasSuffix("\n") {
            let previousWord = Self.lookupKey(Self.extractLastWordBeforeWhitespace(from: context))
            if let hints = Self.nextWordHints[previousWord] {
                return Array(hints.prefix(maxCount))
            }
            return Array(Self.starterWords.prefix(maxCount))
        }

        let currentWord = Self.extractCurrentWord(from: context)
        guard !currentWord.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        let lower = Self.lookupKey(currentWord)
        guard let first = lower.first, let bucket = Self.buckets[first] else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        let isCap = currentWord.first?.isUppercase == true
        var results: [String] = []
        results.reserveCapacity(maxCount)

        for entry in bucket where entry.lower.hasPrefix(lower) {
            let formatted = (isCap && !entry.preservesCase) ? entry.raw.prefix(1).uppercased() + entry.raw.dropFirst() : entry.raw
            if !results.contains(where: { $0.caseInsensitiveCompare(formatted) == .orderedSame }) {
                results.append(formatted)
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

        return results
    }

    // Copy and undo need the exact original text, so normalize only for lookup.
    private static func lookupKey(_ word: String) -> String {
        let lower = word.lowercased()
        guard lower.contains("’") || lower.contains("‘") else { return lower }
        return lower.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
    }

    /// Zero-intermediate-array reverse slice extraction.
    nonisolated public static func extractCurrentWord(from context: String) -> String {
        var start = context.endIndex
        while start > context.startIndex {
            let previous = context.index(before: start)
            let ch = context[previous]
            guard ch.isLetter || ch.isNumber || ch == "'" || ch == "’" || ch == "‘" else { break }
            start = previous
        }
        return String(context[start...])
    }

    /// Reverse scan for the last word before trailing whitespace without allocating a word array.
    private static func extractLastWordBeforeWhitespace(from context: String) -> String {
        var end = context.endIndex
        while end > context.startIndex {
            let prev = context.index(before: end)
            if context[prev].isWhitespace {
                end = prev
            } else {
                break
            }
        }
        var start = end
        while start > context.startIndex {
            let prev = context.index(before: start)
            if context[prev].isWhitespace {
                break
            } else {
                start = prev
            }
        }
        return String(context[start..<end])
    }
}
