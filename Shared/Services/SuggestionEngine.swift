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
        for raw in SwipeTypingEngine.uniqueLexiconWords + extraTerms {
            let lower = raw.lowercased()
            guard let first = lower.first, seen.insert(lower).inserted else { continue }
            map[first, default: []].append(IndexedWord(raw: raw, lower: lower, preservesCase: raw != lower))
        }
        return map
    }()

    public init() {}

    /// While a word is being typed, slots without a match come back as "" rather than as unrelated
    /// words: tapping a suggestion replaces the typed word.
    public func suggestions(for contextBeforeCursor: String?, maxCount: Int = 3) -> [String] {
        guard maxCount > 0 else { return [] }
        guard let context = contextBeforeCursor, !context.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }
        let trimmed = context.trimmingCharacters(in: .whitespaces)
        let startsSentence = trimmed.isEmpty || ".!?\n".contains(trimmed.last ?? "\n")
        let starters = Self.starterWords.prefix(maxCount).map {
            startsSentence || $0.hasPrefix("I") ? $0 : $0.lowercased()
        }

        if context.hasSuffix(" ") || context.hasSuffix("\n") {
            let previousWord = Self.lookupKey(Self.extractLastWordBeforeWhitespace(from: context))
            if !startsSentence, let hints = Self.nextWordHints[previousWord] {
                return Array(hints.prefix(maxCount))
            }
            return starters
        }

        let currentWord = Self.extractCurrentWord(from: context)
        guard !currentWord.isEmpty else { return starters }

        let lower = Self.lookupKey(currentWord)
        let bucket = lower.first.flatMap { Self.buckets[$0] } ?? []
        let isCap = currentWord.first?.isUppercase == true
        let isAllCaps = currentWord.count >= 2 && currentWord == currentWord.uppercased() && currentWord != currentWord.lowercased()
        func cased(_ word: String, preservesCase: Bool) -> String {
            if isAllCaps { return word.uppercased() }
            return isCap && !preservesCase ? word.prefix(1).uppercased() + word.dropFirst() : word
        }
        var results: [String] = []
        results.reserveCapacity(maxCount)

        for entry in bucket where entry.lower.hasPrefix(lower) {
            let formatted = cased(entry.raw, preservesCase: entry.preservesCase)
            if !results.contains(where: { $0.caseInsensitiveCompare(formatted) == .orderedSame }) {
                results.append(formatted)
                if results.count >= maxCount { break }
            }
        }

        // The curated list is small, so fill up from the 25k dictionary.
        if results.count < maxCount {
            for word in AutocorrectEngine.shared.completions(of: lower, limit: maxCount * 2) where results.count < maxCount {
                let formatted = cased(word, preservesCase: false)
                if !results.contains(where: { $0.caseInsensitiveCompare(formatted) == .orderedSame }) {
                    results.append(formatted)
                }
            }
        }
        // An unknown word is offered as typed, so the tap keeps it and adds a space.
        if results.isEmpty { results.append(currentWord) }
        return results + Array(repeating: "", count: maxCount - results.count)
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
        // An opening quote is not part of the word it precedes.
        while start < context.endIndex, "'’‘".contains(context[start]) { start = context.index(after: start) }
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
