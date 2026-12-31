import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Fast, completely offline word suggestion engine.
/// Uses Apple's built-in `UITextChecker` on iOS/iPadOS plus lightweight starter/next-word
/// suggestions that mirror the screenshot (`I | The | I'm`).
@MainActor
public final class SuggestionEngine {
    private static let starterWords = ["I", "The", "I'm", "And", "We"]
    private static let nextWordHints: [String: [String]] = [
        "i": ["am", "think", "will"],
        "i'm": ["on", "going", "not"],
        "the": ["best", "way", "new"],
        "thank": ["you", "you!", "god"],
        "see": ["you", "what", "how"],
        "how": ["are", "is", "about"],
        "are": ["you", "we", "they"],
        "on": ["my", "the", "your"],
        "my": ["way", "phone", "iPad"],
        "can": ["you", "I", "we"],
        "let": ["me", "us", "it"],
        "let's": ["go", "do", "try"],
        "good": ["morning", "night", "idea"],
        "sounds": ["good", "great", "awesome"],
        "what": ["is", "are", "time"],
        "where": ["are", "is", "did"]
    ]

    private static let commonVocabulary: [String] = [
        "the", "that", "this", "there", "their", "they", "them", "then", "than", "thank", "thanks",
        "with", "what", "when", "where", "which", "while", "will", "would", "work", "world", "want",
        "have", "here", "hello", "help", "home", "hope", "good", "great", "going", "give", "get",
        "just", "know", "keep", "keyboard", "kind", "like", "love", "look", "live", "local", "later",
        "make", "more", "most", "much", "message", "morning", "need", "next", "nice", "night", "native",
        "only", "open", "other", "over", "please", "people", "phone", "plan", "pretty", "quick",
        "really", "right", "ready", "send", "soon", "some", "sure", "still", "should", "sounds",
        "time", "today", "tomorrow", "think", "things", "very", "yeah", "your", "you're", "clipboard",
        "Apple", "iPhone", "iPad", "Swift", "Xcode", "NativeKey"
    ]

    #if canImport(UIKit)
    private let textChecker = UITextChecker()
    #endif

    public init() {}

    public func suggestions(for contextBeforeCursor: String?, maxCount: Int = 3) -> [String] {
        guard let context = contextBeforeCursor, !context.isEmpty else {
            return Array(Self.starterWords.prefix(maxCount))
        }

        // If cursor is right after whitespace or sentence boundary, offer next-word hints.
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

        var results: [String] = []

        #if canImport(UIKit)
        let nsRange = NSRange(location: 0, length: currentWord.utf16.count)
        let completions = textChecker.completions(forPartialWordRange: nsRange, in: currentWord, language: "en_US") ?? []
        let guesses = textChecker.guesses(forWordRange: nsRange, in: currentWord, language: "en_US") ?? []
        for candidate in completions + guesses {
            let normalized = currentWord.first?.isUppercase == true ? candidate.capitalized : candidate
            if !results.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                results.append(normalized)
            }
            if results.count >= maxCount { break }
        }
        #endif

        if results.count < maxCount {
            let lower = currentWord.lowercased()
            for word in Self.commonVocabulary where word.lowercased().hasPrefix(lower) {
                let formatted = currentWord.first?.isUppercase == true && word == word.lowercased()
                    ? word.capitalized
                    : word
                if !results.contains(where: { $0.caseInsensitiveCompare(formatted) == .orderedSame }) {
                    results.append(formatted)
                }
                if results.count >= maxCount { break }
            }
        }

        if results.isEmpty {
            return Array(Self.starterWords.prefix(maxCount))
        }

        while results.count < maxCount {
            let fallback = Self.starterWords[results.count % Self.starterWords.count]
            if !results.contains(fallback) {
                results.append(fallback)
            } else {
                break
            }
        }

        return Array(results.prefix(maxCount))
    }

    public static func extractCurrentWord(from context: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’"))
        var chars: [Character] = []
        for scalar in context.unicodeScalars.reversed() {
            if allowed.contains(scalar) {
                chars.append(Character(scalar))
            } else {
                break
            }
        }
        return String(chars.reversed())
    }
}
