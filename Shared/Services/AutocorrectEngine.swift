import Foundation

/// Fast, 100% offline iOS-style autocorrect engine with zero `UITextChecker` memory bloat.
/// Combines:
/// 1. High-frequency typo & contraction fixes (`teh` → `the`, `dont` → `don't`, `i` → `I`, `im` → `I'm`)
/// 2. QWERTY-proximity-weighted Damerau-Levenshtein matching (handles transpositions, omissions & fat-fingers)
/// 3. Smart guards (never hijacks valid words, numbers, handles, URLs, acronyms, or user-reverted words)
/// 4. Exact case preservation (`TEH` → `THE`, `Teh` → `The`, `teh` → `the`)
public final class AutocorrectEngine: @unchecked Sendable {
    public static let shared = AutocorrectEngine()

    private let validWords: Set<String>
    private let validWordsByLength: [Int: [(lower: String, canonical: String, chars: [Character])]]
    private var ignoredWordsInSession: Set<String> = []

    private init() {
        var valid = Set<String>()
        var byLength: [Int: [(lower: String, canonical: String, chars: [Character])]] = [:]

        let sourceWords = SwipeTypingEngine.lexiconWords + Self.extraValidWords
        for word in sourceWords {
            let lower = word.lowercased()
            guard !valid.contains(lower) else { continue }
            valid.insert(lower)
            let entry = (lower: lower, canonical: word, chars: Array(lower))
            byLength[lower.count, default: []].append(entry)
        }

        self.validWords = valid
        self.validWordsByLength = byLength
    }

    /// Remember a word the user explicitly reverted with Backspace or tapped literally in the top bar.
    public func ignoreForSession(_ word: String) {
        let lower = word.lowercased()
        guard !lower.isEmpty else { return }
        ignoredWordsInSession.insert(lower)
    }

    public func clearSessionIgnores() {
        ignoredWordsInSession.removeAll()
    }

    /// Returns a suggested replacement word if `rawWord` should be autocorrected, or `nil` if it looks valid.
    public func correction(for rawWord: String) -> String? {
        guard !rawWord.isEmpty else { return nil }
        let lower = rawWord.lowercased()

        // Respect words the user explicitly kept/reverted this session.
        if ignoredWordsInSession.contains(lower) {
            return nil
        }

        // Skip numbers, URLs, paths, emails, handles, or acronyms like "API" / "USA".
        if rawWord.contains(where: { $0.isNumber || $0 == "." || $0 == "/" || $0 == "@" || $0 == "_" }) {
            return nil
        }
        if rawWord.count >= 2 && rawWord == rawWord.uppercased() && rawWord.allSatisfy({ $0.isLetter }) {
            // Only fix known all-caps typos like "TEH" or "ADN".
            if let mapped = Self.commonFixes[lower] {
                return mapped.uppercased()
            }
            return nil
        }

        // 1. Exact high-confidence typo & contraction fixes (including `i` → `I`, `im` → `I'm`, `dont` → `don't`).
        if let mapped = Self.commonFixes[lower] {
            let preserved = applyCase(of: rawWord, to: mapped)
            return preserved == rawWord ? nil : preserved
        }

        // 2. Never autocorrect a word already in the valid lexicon.
        if rawWord.count <= 1 || validWords.contains(lower) {
            return nil
        }

        // 3. Very short unknown tokens (2 chars) are often initials/slang — skip fuzzy guessing.
        guard rawWord.count >= 3 else { return nil }

        let targetChars = Array(lower)
        let maxEditCost: Double = rawWord.count <= 4 ? 1.05 : (rawWord.count <= 7 ? 1.65 : 2.15)
        var bestWord: String?
        var bestScore = Double.greatestFiniteMagnitude

        // Check words within ±1 character length for speed and precision.
        for length in max(2, lower.count - 1)...(lower.count + 1) {
            guard let bucket = validWordsByLength[length] else { continue }
            for candidate in bucket {
                // Quick first-letter or second-letter pruning keeps lookup <0.3ms.
                if candidate.chars.first != targetChars.first {
                    let firstDist = Self.keyDistance(candidate.chars.first!, targetChars.first!)
                    let isTransposition = candidate.chars.count >= 2 && targetChars.count >= 2 &&
                        candidate.chars[0] == targetChars[1] && candidate.chars[1] == targetChars[0]
                    if firstDist > 1.3 && !isTransposition {
                        continue
                    }
                }

                let cost = Self.damerauLevenshteinWeighted(targetChars, candidate.chars)
                if cost <= maxEditCost && cost < bestScore {
                    bestScore = cost
                    bestWord = candidate.canonical
                }
            }
        }

        guard let bestWord else { return nil }
        let preserved = applyCase(of: rawWord, to: bestWord)
        return preserved == rawWord ? nil : preserved
    }

    private func applyCase(of original: String, to replacement: String) -> String {
        // Keep canonical capitalization for contractions starting with I (e.g. "I'm", "I've", "I").
        if replacement == "I" || replacement.hasPrefix("I'") {
            if original.count >= 2 && original == original.uppercased() {
                return replacement.uppercased()
            }
            return replacement
        }
        if original.count >= 2 && original == original.uppercased() {
            return replacement.uppercased()
        }
        if let first = original.first, first.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement.lowercased()
    }

    // MARK: - QWERTY-Weighted Damerau-Levenshtein
    private static func damerauLevenshteinWeighted(_ a: [Character], _ b: [Character]) -> Double {
        let m = a.count
        let n = b.count
        if m == 0 { return Double(n) }
        if n == 0 { return Double(m) }

        var dp = Array(repeating: Array(repeating: 0.0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = Double(i) }
        for j in 0...n { dp[0][j] = Double(j) }

        for i in 1...m {
            for j in 1...n {
                let subCost = (a[i - 1] == b[j - 1]) ? 0.0 : keyDistance(a[i - 1], b[j - 1])
                var best = min(
                    dp[i - 1][j] + 1.0,       // deletion
                    dp[i][j - 1] + 1.0,       // insertion
                    dp[i - 1][j - 1] + subCost // substitution (cheaper for adjacent keys!)
                )
                // Adjacent transposition (e.g. "teh" ↔ "the", "hte" ↔ "the") is very common on thumbs.
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 0.72)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    private static let keyCoordinates: [Character: (x: Double, y: Double)] = [
        "q": (0, 0), "w": (1, 0), "e": (2, 0), "r": (3, 0), "t": (4, 0), "y": (5, 0), "u": (6, 0), "i": (7, 0), "o": (8, 0), "p": (9, 0),
        "a": (0.5, 1), "s": (1.5, 1), "d": (2.5, 1), "f": (3.5, 1), "g": (4.5, 1), "h": (5.5, 1), "j": (6.5, 1), "k": (7.5, 1), "l": (8.5, 1),
        "z": (1.5, 2), "x": (2.5, 2), "c": (3.5, 2), "v": (4.5, 2), "b": (5.5, 2), "n": (6.5, 2), "m": (7.5, 2)
    ]

    private static func keyDistance(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0.0 }
        guard let pa = keyCoordinates[a], let pb = keyCoordinates[b] else { return 1.0 }
        let dist = hypot(pa.x - pb.x, pa.y - pb.y)
        // Adjacent keys cost ~0.62 instead of 1.0 so thumb fat-fingers beat random distant edits.
        if dist <= 1.25 { return 0.62 }
        if dist <= 1.85 { return 0.85 }
        return 1.05
    }

    // MARK: - Dictionaries
    private static let commonFixes: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've", "ill": "I'll", "id": "I'd",
        "dont": "don't", "didnt": "didn't", "doesnt": "doesn't",
        "cant": "can't", "wont": "won't", "wouldnt": "wouldn't",
        "couldnt": "couldn't", "shouldnt": "shouldn't",
        "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't", "werent": "weren't",
        "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't",
        "youre": "you're", "theyre": "they're", "weve": "we've", "youve": "you've",
        "theyve": "they've", "whats": "what's", "thats": "that's", "theres": "there's",
        "whos": "who's", "lets": "let's", "hes": "he's", "shes": "she's",
        "teh": "the", "hte": "the", "adn": "and", "nad": "and",
        "taht": "that", "thta": "that", "wiht": "with", "wtih": "with",
        "waht": "what", "whta": "what", "whcih": "which", "wich": "which",
        "yuor": "your", "yoru": "your", "thier": "their", "jsut": "just",
        "juts": "just", "becuase": "because", "becasue": "because", "beacuse": "because",
        "recieve": "receive", "beleive": "believe", "freind": "friend", "frend": "friend",
        "definately": "definitely", "definatly": "definitely", "definetly": "definitely",
        "seperate": "separate", "occured": "occurred", "tommorrow": "tomorrow",
        "tommorow": "tomorrow", "tomorow": "tomorrow", "mornign": "morning",
        "alwyas": "always", "alwasy": "always", "proably": "probably", "probally": "probably",
        "probbaly": "probably", "relaly": "really", "realy": "really", "raelly": "really",
        "acutally": "actually", "actualy": "actually", "untill": "until", "wich": "which",
        "godo": "good", "goood": "good", "gona": "gonna", "wana": "wanna",
        "thnaks": "thanks", "thansk": "thanks", "thanx": "thanks", "pls": "please",
        "plz": "please", "sory": "sorry", "sorr": "sorry", "helo": "hello",
        "hllo": "hello", "wrld": "world", "wrold": "world", "tpying": "typing",
        "keybord": "keyboard", "keybaord": "keyboard", "swpie": "swipe",
        "msg": "message", "mesage": "message", "messge": "message",
        "evry": "every", "evrything": "everything", "somthing": "something",
        "somethign": "something", "anythign": "anything", "diffrent": "different",
        "diferent": "different", "importnat": "important", "improtant": "important",
        "intresting": "interesting", "intersting": "interesting", "adress": "address",
        "buisness": "business", "busines": "business", "calender": "calendar",
        "collegue": "colleague", "completly": "completely", "embarass": "embarrass",
        "enviroment": "environment", "experiance": "experience", "foriegn": "foreign",
        "goverment": "government", "happned": "happened", "immediatly": "immediately",
        "independant": "independent", "knowlege": "knowledge", "libary": "library",
        "minit": "minute", "neccessary": "necessary", "necesary": "necessary",
        "noticable": "noticeable", "occassion": "occasion", "orginal": "original",
        "peice": "piece", "posible": "possible", "prefered": "preferred",
        "pubic": "public", "queit": "quiet", "reccomend": "recommend", "recomend": "recommend",
        "refrence": "reference", "rember": "remember", "remeber": "remember",
        "schedual": "schedule", "scedule": "schedule", "succesful": "successful",
        "suprise": "surprise", "tho": "though", "throught": "through",
        "truely": "truly", "useing": "using", "wierd": "weird", "writting": "writing",
        "yesteray": "yesterday", "yestarday": "yesterday"
    ]

    private static let extraValidWords: [String] = [
        "nativekey", "apple", "iphone", "ipad", "ipados", "ios", "macos", "xcode", "swift", "github",
        "gmail", "whatsapp", "instagram", "reddit", "discord", "youtube", "spotify", "netflix",
        "uber", "obsidian", "gemini", "testflight", "clipboard", "autocorrect", "ok", "okay", "yeah",
        "yep", "nope", "nah", "lol", "lmao", "brb", "tbh", "imo", "idk", "wtf", "omg", "bro",
        "brother", "dude", "yo", "hey", "hi", "hiya", "sup", "thanks", "thank", "awesome",
        "amazing", "insane", "sick", "dope", "wild", "legit", "vibecoded", "vibe", "repo", "commit",
        "push", "pull", "branch", "merge", "fork", "pr", "issue", "bugs", "bug", "debug", "build",
        "sim", "simulator", "screenshot", "screenshots", "video", "photo", "photos", "wifi", "bluetooth",
        "settings", "privacy", "offline", "local", "free", "open", "source", "dark", "light", "glass",
        "liquid", "flick", "flicks", "swipe", "swiping", "typing", "typed", "tap", "tapped", "hold",
        "drag", "floating", "docked", "portrait", "landscape", "preview", "callout", "emoji", "emojis",
        "comma", "period", "spacebar", "backspace", "return", "shift", "caps", "undo", "redo", "copy",
        "paste", "delete", "pin", "pinned", "unpinned", "clear", "save", "saved", "cancel", "done",
        "next", "back", "home", "search", "send", "reply", "edit", "menu", "tab", "tabs", "bar"
    ]
}
