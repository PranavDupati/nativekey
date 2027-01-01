import Foundation

/// Ultra-lightweight, bucketed offline word suggestion engine.
/// Uses our compact bundled lexicon instead of loading `UITextChecker`'s heavy
/// linguistic dictionaries inside the keyboard extension's tight memory budget.
@MainActor
public final class SuggestionEngine {
    private static let starterWords = ["I", "The", "I'm", "And", "We"]

    /// Fast 2-word context hints matching everyday native iOS QuickType phrases.
    private static let twoWordHints: [String: [String]] = [
        "on my": ["way", "phone", "mind"],
        "thank you": ["so", "for", "very"],
        "see you": ["soon", "later", "tomorrow"],
        "talk to": ["you", "me", "them"],
        "going to": ["be", "do", "the"],
        "want to": ["go", "be", "see"],
        "need to": ["go", "get", "be"],
        "have to": ["go", "be", "do"],
        "trying to": ["get", "figure", "find"],
        "would be": ["great", "nice", "good"],
        "will be": ["there", "back", "in"],
        "i have": ["a", "to", "no"],
        "i think": ["it", "we", "you"],
        "i love": ["you", "it", "this"],
        "i am": ["on", "not", "going"],
        "i will": ["be", "let", "send"],
        "i can": ["do", "be", "send"],
        "i just": ["got", "saw", "wanted"],
        "how are": ["you", "things", "they"],
        "how was": ["it", "your", "the"],
        "what are": ["you", "we", "they"],
        "what is": ["the", "your", "it"],
        "let me": ["know", "see", "check"],
        "give me": ["a", "some", "the"],
        "have a": ["good", "great", "nice"],
        "it was": ["so", "a", "great"],
        "that is": ["so", "a", "why"],
        "sounds like": ["a", "fun", "it"],
        "looks like": ["a", "it", "it's"],
        "happy to": ["help", "see", "hear"],
        "sorry for": ["the", "not", "being"],
        "no worries": ["at", "I", "we"],
        "no problem": ["at", "I", "thanks"],
        "up to": ["you", "me", "date"],
        "back in": ["a", "the", "5"],
        "out of": ["the", "my", "town"],
        "a lot": ["of", "better", "more"],
        "one of": ["the", "my", "those"],
        "in the": ["morning", "afternoon", "evening"],
        "at the": ["same", "end", "moment"],
        "for the": ["first", "best", "next"]
    ]

    /// Everyday English single-word next-word hints (compact, zero extra RAM, O(1) lookup).
    private static let nextWordHints: [String: [String]] = [
        "i": ["am", "think", "will", "just", "love"],
        "i'm": ["on", "going", "not", "here", "good"],
        "i'll": ["be", "let", "send", "check", "do"],
        "i've": ["been", "got", "seen", "had", "done"],
        "i'd": ["love", "like", "rather", "be", "say"],
        "you": ["are", "can", "want", "have", "know"],
        "you're": ["welcome", "right", "going", "good", "not"],
        "we": ["are", "can", "should", "have", "will"],
        "we're": ["going", "on", "all", "good", "not"],
        "they": ["are", "have", "were", "can", "will"],
        "he": ["is", "was", "has", "said", "will"],
        "she": ["is", "was", "has", "said", "will"],
        "it": ["is", "was", "will", "looks", "sounds"],
        "it's": ["a", "not", "so", "going", "been"],
        "that": ["is", "was", "would", "sounds", "looks"],
        "that's": ["a", "so", "great", "fine", "true"],
        "this": ["is", "was", "one", "week", "morning"],
        "the": ["best", "way", "new", "same", "first"],
        "a": ["good", "great", "lot", "few", "little"],
        "an": ["hour", "issue", "update", "option", "email"],
        "to": ["be", "go", "get", "see", "make"],
        "in": ["the", "a", "my", "time", "touch"],
        "on": ["my", "the", "your", "time", "it"],
        "at": ["the", "all", "home", "work", "least"],
        "for": ["the", "you", "me", "a", "now"],
        "with": ["you", "me", "the", "us", "that"],
        "from": ["the", "my", "here", "now", "home"],
        "about": ["it", "the", "that", "you", "to"],
        "of": ["the", "course", "it", "my", "this"],
        "and": ["I", "the", "we", "you", "it"],
        "but": ["I", "it", "the", "we", "not"],
        "or": ["we", "you", "not", "maybe", "the"],
        "if": ["you", "I", "we", "it", "that"],
        "when": ["you", "I", "we", "are", "is"],
        "while": ["I", "we", "you", "it", "the"],
        "before": ["I", "we", "you", "the", "it"],
        "after": ["the", "work", "that", "I", "we"],
        "is": ["it", "the", "that", "a", "this"],
        "are": ["you", "we", "they", "there", "all"],
        "was": ["so", "a", "just", "not", "it"],
        "were": ["you", "they", "we", "all", "just"],
        "be": ["there", "able", "back", "great", "fine"],
        "been": ["a", "great", "good", "busy", "there"],
        "have": ["a", "to", "you", "not", "some"],
        "has": ["been", "a", "to", "not", "the"],
        "had": ["a", "to", "the", "no", "some"],
        "do": ["you", "not", "it", "that", "we"],
        "did": ["you", "not", "it", "they", "that"],
        "don't": ["know", "have", "think", "worry", "want"],
        "can't": ["wait", "believe", "even", "do", "make"],
        "won't": ["be", "have", "work", "let", "forget"],
        "didn't": ["know", "get", "see", "mean", "have"],
        "can": ["you", "I", "we", "it", "be"],
        "could": ["you", "be", "we", "I", "not"],
        "should": ["be", "we", "I", "have", "do"],
        "would": ["be", "love", "you", "like", "have"],
        "will": ["be", "do", "let", "send", "get"],
        "want": ["to", "me", "you", "some", "the"],
        "need": ["to", "a", "some", "help", "the"],
        "going": ["to", "home", "out", "well", "now"],
        "got": ["it", "a", "to", "the", "back"],
        "get": ["it", "the", "a", "back", "some"],
        "make": ["sure", "it", "a", "sense", "me"],
        "know": ["what", "if", "how", "when", "that"],
        "think": ["so", "it", "we", "you", "that"],
        "like": ["to", "a", "it", "that", "this"],
        "love": ["it", "you", "this", "that", "to"],
        "hope": ["you", "it", "so", "we", "that"],
        "feel": ["free", "like", "good", "better", "so"],
        "just": ["wanted", "got", "saw", "checking", "letting"],
        "really": ["good", "like", "appreciate", "nice", "need"],
        "very": ["good", "much", "nice", "soon", "well"],
        "so": ["much", "good", "happy", "sorry", "excited"],
        "not": ["sure", "yet", "really", "at", "even"],
        "too": ["much", "late", "bad", "good", "far"],
        "all": ["good", "set", "the", "day", "right"],
        "right": ["now", "away", "back", "here", "there"],
        "thank": ["you", "you!", "god", "heavens", "goodness"],
        "thanks": ["so", "for", "a", "again", "man"],
        "please": ["let", "send", "check", "do", "tell"],
        "sorry": ["for", "about", "I", "to", "that"],
        "happy": ["to", "birthday", "friday", "new", "with"],
        "hey": ["there", "how", "can", "are", "just"],
        "hi": ["there", "how", "just", "everyone", "all"],
        "hello": ["there", "everyone", "how", "I'm", "all"],
        "sure": ["thing", "I", "no", "we", "let's"],
        "yes": ["please", "I", "of", "that", "we"],
        "no": ["problem", "worries", "way", "I", "thanks"],
        "maybe": ["we", "I", "tomorrow", "later", "next"],
        "see": ["you", "what", "how", "if", "this"],
        "how": ["are", "is", "about", "many", "long"],
        "what": ["is", "are", "time", "about", "do"],
        "where": ["are", "is", "did", "can", "you"],
        "why": ["not", "is", "did", "are", "would"],
        "let": ["me", "us", "it", "them", "him"],
        "let's": ["go", "do", "try", "see", "meet"],
        "good": ["morning", "night", "idea", "job", "luck"],
        "sounds": ["good", "great", "awesome", "fun", "fair"],
        "looks": ["good", "great", "like", "nice", "awesome"],
        "my": ["way", "phone", "iPad", "friend", "mind"],
        "your": ["time", "help", "day", "message", "way"],
        "call": ["me", "you", "back", "later", "soon"],
        "text": ["me", "you", "back", "later", "soon"],
        "send": ["me", "it", "you", "the", "over"],
        "come": ["over", "back", "with", "on", "home"],
        "meet": ["you", "up", "at", "later", "tomorrow"],
        "next": ["week", "time", "day", "month", "year"],
        "last": ["night", "week", "time", "one", "day"],
        "back": ["in", "to", "soon", "home", "later"],
        "still": ["on", "here", "working", "need", "good"],
        "also": ["I", "let", "if", "we", "can"]
    ]

    /// Direct contraction completions so typing "dont" surfaces "don't" immediately in slot 1.
    private static let contractionMap: [String: String] = [
        "im": "I'm", "ive": "I've", "ill": "I'll", "id": "I'd",
        "dont": "don't", "cant": "can't", "wont": "won't",
        "didnt": "didn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "havent": "haven't",
        "hasnt": "hasn't", "hadnt": "hadn't", "wouldnt": "wouldn't",
        "couldnt": "couldn't", "shouldnt": "shouldn't",
        "youre": "you're", "theyre": "they're", "youve": "you've",
        "weve": "we've", "theyve": "they've", "youll": "you'll",
        "theyll": "they'll", "hes": "he's", "shes": "she's",
        "thats": "that's", "whats": "what's", "whos": "who's",
        "wheres": "where's", "theres": "there's", "heres": "here's",
        "lets": "let's"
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

    /// False until the 25k dictionary is in memory, so the keyboard never waits for it mid-keystroke.
    public var usesDictionary = true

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
            let previousTwo = Self.extractLastTwoWordsBeforeWhitespace(from: context)
            if !startsSentence, let key2 = previousTwo.bigram, let hints2 = Self.twoWordHints[key2] {
                return Array(hints2.prefix(maxCount))
            }
            if !startsSentence, let last = previousTwo.last, let hints = Self.nextWordHints[last] {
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

        if let contraction = Self.contractionMap[lower] {
            let formatted = contraction.hasPrefix("I") ? contraction : cased(contraction, preservesCase: false)
            results.append(formatted)
        }

        for entry in bucket where entry.lower.hasPrefix(lower) {
            let formatted = cased(entry.raw, preservesCase: entry.preservesCase)
            if !results.contains(where: { Self.equalsIgnoreCase($0, formatted) }) {
                results.append(formatted)
                if results.count >= maxCount { break }
            }
        }

        // The curated list is small, so fill up from the 25k dictionary.
        if usesDictionary, results.count < maxCount {
            for word in AutocorrectEngine.shared.completions(of: lower, limit: maxCount * 2) where results.count < maxCount {
                let formatted = cased(word, preservesCase: false)
                if !results.contains(where: { Self.equalsIgnoreCase($0, formatted) }) {
                    results.append(formatted)
                }
            }
        }
        // An unknown word is offered as typed, so the tap keeps it and adds a space.
        if results.isEmpty { results.append(currentWord) }
        return results + Array(repeating: "", count: maxCount - results.count)
    }

    // Fast ASCII byte compare avoids ICU CFStringCompare overhead on every suggestion slot.
    @inline(__always)
    private static func equalsIgnoreCase(_ a: String, _ b: String) -> Bool {
        let au = a.utf8
        let bu = b.utf8
        guard au.count == bu.count else { return false }
        var ai = au.startIndex
        var bi = bu.startIndex
        while ai != au.endIndex {
            let ab = au[ai]
            let bb = bu[bi]
            if ab >= 0x80 || bb >= 0x80 {
                return a.caseInsensitiveCompare(b) == .orderedSame
            }
            let al = (ab >= 0x41 && ab <= 0x5A) ? (ab &+ 32) : ab
            let bl = (bb >= 0x41 && bb <= 0x5A) ? (bb &+ 32) : bb
            if al != bl { return false }
            ai = au.index(after: ai)
            bi = bu.index(after: bi)
        }
        return true
    }

    // Copy and undo need the exact original text, so normalize only for lookup.
    private static func lookupKey(_ word: String) -> String {
        let lower = word.lowercased()
        guard lower.contains("’") || lower.contains("‘") else { return lower }
        return lower.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
    }

    /// Whether the next letter begins a sentence. An opening quote belongs to that next word.
    nonisolated public static func startsSentence(after text: String) -> Bool {
        var rest = Substring(text)
        while let last = rest.last, "\"'“‘".contains(last) { rest.removeLast() }
        let beforeQuotes = rest.endIndex
        while let last = rest.last, last.isWhitespace, !last.isNewline { rest.removeLast() }
        guard let last = rest.last else { return true }
        return last.isNewline || (rest.endIndex < beforeQuotes && ".!?".contains(last))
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

    /// Reverse scan for the last 1–2 words before trailing whitespace without allocating a word array.
    private static func extractLastTwoWordsBeforeWhitespace(from context: String) -> (bigram: String?, last: String?) {
        var end = context.endIndex
        while end > context.startIndex {
            let prev = context.index(before: end)
            if context[prev].isWhitespace { end = prev } else { break }
        }
        var start1 = end
        while start1 > context.startIndex {
            let prev = context.index(before: start1)
            if context[prev].isWhitespace { break } else { start1 = prev }
        }
        guard start1 < end else { return (nil, nil) }
        let w1 = lookupKey(String(context[start1..<end]))

        var end2 = start1
        while end2 > context.startIndex {
            let prev = context.index(before: end2)
            if context[prev].isWhitespace { end2 = prev } else { break }
        }
        var start2 = end2
        while start2 > context.startIndex {
            let prev = context.index(before: start2)
            if context[prev].isWhitespace { break } else { start2 = prev }
        }
        guard start2 < end2 else { return (nil, w1) }
        let w2 = lookupKey(String(context[start2..<end2]))
        return ("\(w2) \(w1)", w1)
    }
}
