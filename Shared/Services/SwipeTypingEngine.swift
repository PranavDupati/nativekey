import Foundation
import CoreGraphics

/// Fast, 100% offline swipe-typing (gesture typing) decoder.
/// Matches a touch path sampled across key centers against a curated on-device
/// English lexicon ordered by frequency — zero network calls, ~1–3ms per word.
public final class SwipeTypingEngine: Sendable {
    public static let shared = SwipeTypingEngine()

    private struct Entry: Sendable {
        let word: String
        let lower: String
        let chars: [Character]
        let first: Character
        let last: Character
        let frequencyBoost: Double
    }

    private let entriesByFirst: [Character: [Entry]]
    private let allEntries: [Entry]

    private init() {
        var list: [Entry] = []
        var seen = Set<String>()
        for (rank, raw) in Self.lexiconWords.enumerated() {
            let lower = raw.lowercased()
            guard lower.count >= 2, !seen.contains(lower) else { continue }
            seen.insert(lower)
            // Earlier words in the frequency list get a slight natural preference.
            let boost = max(0.0, 1.0 - (Double(rank) / Double(Self.lexiconWords.count))) * 0.42
            list.append(Entry(
                word: raw,
                lower: lower,
                chars: Array(lower),
                first: lower.first!,
                last: lower.last!,
                frequencyBoost: boost
            ))
        }
        self.allEntries = list
        var grouped: [Character: [Entry]] = [:]
        for e in list {
            grouped[e.first, default: []].append(e)
        }
        self.entriesByFirst = grouped
    }

    /// Returns up to `maxResults` candidate words matching the swipe path.
    /// - Parameters:
    ///   - path: Sampled touch points in the coordinate space of `keysAreaView`.
    ///   - keyCenters: Lowercase single-character key → center `CGPoint`.
    ///   - maxResults: Maximum number of candidates (default 3).
    public func decode(
        path: [CGPoint],
        keyCenters: [Character: CGPoint],
        keyWidth: CGFloat,
        maxResults: Int = 3
    ) -> [String] {
        guard path.count >= 3, !keyCenters.isEmpty, keyWidth > 8 else { return [] }

        // Resample touch path uniformly so speed variations don't skew scoring.
        let sampled = resample(path: path, targetCount: 24)
        guard let startPoint = sampled.first, let endPoint = sampled.last else { return [] }

        let startCandidates = nearestKeys(to: startPoint, in: keyCenters, count: 3, maxDist: keyWidth * 1.45)
        let endCandidates = Set(nearestKeys(to: endPoint, in: keyCenters, count: 4, maxDist: keyWidth * 1.65))
        guard !startCandidates.isEmpty, !endCandidates.isEmpty else { return [] }

        let startKeySet = Set(startCandidates)
        let pathLength = polylineLength(sampled)

        // Collect plausible entries starting near the first touched key.
        var candidatePool: [Entry] = []
        for ch in startKeySet {
            if let bucket = entriesByFirst[ch] {
                for entry in bucket where endCandidates.contains(entry.last) {
                    candidatePool.append(entry)
                }
            }
        }
        if candidatePool.isEmpty {
            return []
        }

        // Compute normalized key-center distances along the swipe path.
        var scored: [(entry: Entry, score: Double)] = []
        let normUnit = max(18.0, Double(keyWidth))

        for entry in candidatePool {
            // Idealized path through the word's key centers.
            var wordPoints: [CGPoint] = []
            var valid = true
            for ch in entry.chars {
                if let p = keyCenters[ch] {
                    // Collapse consecutive duplicate letters in geometric path (e.g. "ll" -> single dwell).
                    if let prev = wordPoints.last, distance(prev, p) < 1.0 {
                        continue
                    }
                    wordPoints.append(p)
                } else {
                    valid = false
                    break
                }
            }
            guard valid, !wordPoints.isEmpty else { continue }

            let idealPath = resample(path: wordPoints, targetCount: sampled.count)
            var sumDist = 0.0
            for i in 0..<sampled.count {
                sumDist += Double(distance(sampled[i], idealPath[i]))
            }
            let avgDist = sumDist / Double(sampled.count) / normUnit

            // Start & end accuracy matter most in gesture typing.
            let startErr = Double(distance(startPoint, wordPoints.first!)) / normUnit
            let endErr = Double(distance(endPoint, wordPoints.last!)) / normUnit

            // Compare actual vs ideal path length ratio.
            let idealLen = max(1.0, Double(polylineLength(wordPoints)))
            let lenRatioErr = abs(Double(pathLength) - idealLen) / max(Double(pathLength), idealLen)

            // Reject words that are way off geometrically.
            if avgDist > 1.85 || startErr > 1.35 || endErr > 1.45 {
                continue
            }

            // Lower score = better match.
            let totalScore = (avgDist * 1.15)
                + (startErr * 0.55)
                + (endErr * 0.65)
                + (lenRatioErr * 0.42)
                - entry.frequencyBoost
            scored.append((entry, totalScore))
        }

        scored.sort { $0.score < $1.score }

        var results: [String] = []
        for item in scored {
            if !results.contains(item.entry.word) {
                results.append(item.entry.word)
            }
            if results.count >= maxResults { break }
        }
        return results
    }

    // MARK: - Geometry Helpers
    private func nearestKeys(to point: CGPoint, in centers: [Character: CGPoint], count: Int, maxDist: CGFloat) -> [Character] {
        centers
            .map { (char: $0.key, dist: distance(point, $0.value)) }
            .filter { $0.dist <= maxDist }
            .sorted { $0.dist < $1.dist }
            .prefix(count)
            .map(\.char)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private func polylineLength(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += distance(pts[i - 1], pts[i])
        }
        return total
    }

    private func resample(path: [CGPoint], targetCount: Int) -> [CGPoint] {
        guard path.count >= 2, targetCount >= 2 else { return path }
        let totalLen = polylineLength(path)
        guard totalLen > 0.001 else {
            return Array(repeating: path[0], count: targetCount)
        }

        let interval = totalLen / CGFloat(targetCount - 1)
        var result: [CGPoint] = [path[0]]
        var accumulated: CGFloat = 0
        var prev = path[0]
        var idx = 1

        while idx < path.count && result.count < targetCount - 1 {
            let curr = path[idx]
            let seg = distance(prev, curr)
            if seg > 0.0001 && accumulated + seg >= interval {
                let t = (interval - accumulated) / seg
                let nx = prev.x + t * (curr.x - prev.x)
                let ny = prev.y + t * (curr.y - prev.y)
                let newPt = CGPoint(x: nx, y: ny)
                result.append(newPt)
                prev = newPt
                accumulated = 0
            } else {
                accumulated += seg
                prev = curr
                idx += 1
            }
        }

        while result.count < targetCount {
            result.append(path.last!)
        }
        return result
    }

    // Curated high-frequency offline English lexicon (~1,150 everyday words + contractions + tech words)
    private static let lexiconWords: [String] = [
        "the", "to", "and", "of", "in", "is", "it", "you", "that", "he", "was", "for", "on", "are",
        "with", "as", "his", "they", "be", "at", "one", "have", "this", "from", "or", "had", "by",
        "not", "word", "but", "what", "some", "we", "can", "out", "other", "were", "all", "there",
        "when", "up", "use", "your", "how", "said", "an", "each", "she", "which", "do", "their",
        "time", "if", "will", "way", "about", "many", "then", "them", "write", "would", "like", "so",
        "these", "her", "long", "make", "thing", "see", "him", "two", "has", "look", "more", "day",
        "could", "go", "come", "did", "number", "sound", "no", "most", "people", "my", "over", "know",
        "water", "than", "call", "first", "who", "may", "down", "side", "been", "now", "find", "any",
        "new", "work", "part", "take", "get", "place", "made", "live", "where", "after", "back",
        "little", "only", "round", "man", "year", "came", "show", "every", "good", "me", "give",
        "our", "under", "name", "very", "through", "just", "form", "sentence", "great", "think",
        "say", "help", "low", "line", "differ", "turn", "cause", "much", "mean", "before", "move",
        "right", "boy", "old", "too", "same", "tell", "does", "set", "three", "want", "air", "well",
        "also", "play", "small", "end", "put", "home", "read", "hand", "port", "large", "spell",
        "add", "even", "land", "here", "must", "big", "high", "such", "follow", "act", "why", "ask",
        "men", "change", "went", "light", "kind", "off", "need", "house", "picture", "try", "us",
        "again", "animal", "point", "mother", "world", "near", "build", "self", "earth", "father",
        "head", "stand", "own", "page", "should", "country", "found", "answer", "school", "grow",
        "study", "still", "learn", "plant", "cover", "food", "sun", "four", "between", "state",
        "keep", "eye", "never", "last", "let", "thought", "city", "tree", "cross", "farm", "hard",
        "start", "might", "story", "saw", "far", "sea", "draw", "left", "late", "run", "while",
        "press", "close", "night", "real", "life", "few", "north", "open", "seem", "together", "next",
        "white", "children", "begin", "got", "walk", "example", "ease", "paper", "group", "always",
        "music", "those", "both", "mark", "often", "letter", "until", "mile", "river", "car", "feet",
        "care", "second", "book", "carry", "took", "science", "eat", "room", "friend", "began",
        "idea", "fish", "mountain", "stop", "once", "base", "hear", "horse", "cut", "sure", "watch",
        "color", "face", "wood", "main", "enough", "plain", "girl", "usual", "young", "ready",
        "above", "ever", "red", "list", "though", "feel", "talk", "bird", "soon", "body", "dog",
        "family", "direct", "pose", "leave", "song", "measure", "door", "product", "black", "short",
        "numeral", "class", "wind", "question", "happen", "complete", "ship", "area", "half", "rock",
        "order", "fire", "south", "problem", "piece", "told", "knew", "pass", "since", "top", "whole",
        "king", "space", "heard", "best", "hour", "better", "true", "during", "hundred", "five",
        "remember", "step", "early", "hold", "west", "ground", "interest", "reach", "fast", "verb",
        "sing", "listen", "six", "table", "travel", "less", "morning", "ten", "simple", "several",
        "vowel", "toward", "war", "lay", "against", "pattern", "slow", "center", "love", "person",
        "money", "serve", "appear", "road", "map", "rain", "rule", "govern", "pull", "cold", "notice",
        "voice", "unit", "power", "town", "fine", "certain", "fly", "fall", "lead", "cry", "dark",
        "machine", "note", "wait", "plan", "figure", "star", "box", "noun", "field", "rest",
        "correct", "able", "pound", "done", "beauty", "drive", "stood", "contain", "front", "teach",
        "week", "final", "gave", "green", "oh", "quick", "develop", "ocean", "warm", "free",
        "minute", "strong", "special", "mind", "behind", "clear", "tail", "produce", "fact", "street",
        "inch", "multiply", "nothing", "course", "stay", "wheel", "full", "force", "blue", "object",
        "decide", "surface", "deep", "moon", "island", "foot", "system", "busy", "test", "record",
        "boat", "common", "gold", "possible", "plane", "stead", "dry", "wonder", "laugh", "thousand",
        "ago", "ran", "check", "game", "shape", "equate", "hot", "miss", "brought", "heat", "snow",
        "tire", "bring", "yes", "distant", "fill", "east", "paint", "language", "among", "grand",
        "ball", "yet", "wave", "drop", "heart", "am", "present", "heavy", "dance", "engine",
        "position", "arm", "wide", "sail", "material", "size", "vary", "settle", "speak", "weight",
        "general", "ice", "matter", "circle", "pair", "include", "divide", "syllable", "felt",
        "perhaps", "pick", "sudden", "count", "square", "reason", "length", "represent", "art",
        "subject", "region", "energy", "hunt", "probable", "bed", "brother", "egg", "ride", "cell",
        "believe", "fraction", "forest", "sit", "race", "window", "store", "summer", "train", "sleep",
        "prove", "lone", "leg", "exercise", "wall", "catch", "mount", "wish", "sky", "board", "joy",
        "winter", "sat", "written", "wild", "instrument", "kept", "glass", "grass", "cow", "job",
        "edge", "sign", "visit", "past", "soft", "fun", "bright", "gas", "weather", "month", "million",
        "bear", "finish", "happy", "hope", "flower", "clothe", "strange", "gone", "jump", "baby",
        "eight", "village", "meet", "root", "buy", "raise", "solve", "metal", "whether", "push",
        "seven", "paragraph", "third", "shall", "held", "hair", "describe", "cook", "floor", "either",
        "result", "burn", "hill", "safe", "cat", "century", "consider", "type", "law", "bit", "coast",
        "copy", "phrase", "silent", "tall", "sand", "soil", "roll", "temperature", "finger", "industry",
        "value", "fight", "lie", "beat", "excite", "natural", "view", "sense", "ear", "else", "quite",
        "broke", "case", "middle", "kill", "son", "lake", "moment", "scale", "loud", "spring",
        "observe", "child", "straight", "consonant", "nation", "dictionary", "milk", "speed", "method",
        "organ", "pay", "age", "section", "dress", "cloud", "surprise", "quiet", "stone", "tiny",
        "climb", "cool", "design", "poor", "lot", "experiment", "bottom", "key", "iron", "single",
        "stick", "flat", "twenty", "skin", "smile", "crease", "hole", "trade", "melody", "trip",
        "office", "receive", "row", "mouth", "exact", "symbol", "die", "least", "trouble", "shout",
        "except", "wrote", "seed", "tone", "join", "suggest", "clean", "break", "lady", "yard",
        "rise", "bad", "blow", "oil", "blood", "touch", "grew", "cent", "mix", "team", "wire", "cost",
        "lost", "brown", "wear", "garden", "equal", "sent", "choose", "fell", "fit", "flow", "fair",
        "bank", "collect", "save", "control", "decimal", "gentle", "woman", "captain", "practice",
        "separate", "difficult", "doctor", "please", "protect", "noon", "whose", "locate", "ring",
        "character", "insect", "caught", "period", "indicate", "radio", "spoke", "atom", "human",
        "history", "effect", "electric", "expect", "crop", "modern", "element", "hit", "student",
        "corner", "party", "supply", "bone", "rail", "imagine", "provide", "agree", "thus", "capital",
        "chair", "danger", "fruit", "rich", "thick", "soldier", "process", "operate", "guess",
        "necessary", "sharp", "wing", "create", "neighbor", "wash", "bat", "rather", "crowd", "corn",
        "compare", "poem", "string", "bell", "depend", "meat", "rub", "tube", "famous", "dollar",
        "stream", "fear", "sight", "thin", "triangle", "planet", "hurry", "chief", "colony", "clock",
        "mine", "tie", "enter", "major", "fresh", "search", "send", "yellow", "gun", "allow", "print",
        "dead", "spot", "desert", "suit", "current", "lift", "rose", "continue", "block", "chart",
        "hat", "sell", "success", "company", "subtract", "event", "particular", "deal", "swim",
        "term", "opposite", "wife", "shoe", "shoulder", "spread", "arrange", "camp", "invent",
        "cotton", "born", "determine", "quart", "nine", "truck", "noise", "level", "chance", "gather",
        "shop", "stretch", "throw", "shine", "property", "column", "molecule", "select", "wrong",
        "gray", "repeat", "require", "broad", "prepare", "salt", "nose", "plural", "anger", "claim",
        "continent", "hello", "hey", "hi", "thanks", "thank", "please", "sorry", "awesome", "nice",
        "amazing", "perfect", "cool", "great", "today", "tomorrow", "yesterday", "tonight", "later",
        "soon", "maybe", "probably", "definitely", "actually", "literally", "really", "super",
        "pretty", "totally", "exactly", "basically", "already", "almost", "everything", "something",
        "anything", "everyone", "someone", "anyone", "nobody", "because", "although", "however",
        "without", "within", "around", "before", "behind", "beside", "beyond", "between", "going",
        "doing", "being", "having", "making", "getting", "coming", "looking", "working", "trying",
        "saying", "talking", "thinking", "feeling", "running", "typing", "swipe", "swiping", "flick",
        "keyboard", "screen", "phone", "message", "text", "reply", "email", "friend", "friends",
        "weekend", "dinner", "lunch", "breakfast", "coffee", "movie", "music", "video", "photo",
        "picture", "camera", "app", "apps", "apple", "iphone", "ipad", "mac", "xcode", "swift",
        "code", "coding", "build", "feature", "update", "version", "install", "bug", "bugs", "fix",
        "fixed", "testing", "test", "works", "working", "broken", "awful", "better", "worse", "fast",
        "faster", "slow", "slower", "smooth", "clean", "blank", "empty", "margin", "padding",
        "settings", "clipboard", "paste", "undo", "redo", "delete", "space", "enter", "return",
        "shift", "comma", "hello", "world", "good", "morning", "evening", "afternoon", "sleep",
        "tired", "hungry", "busy", "free", "okay", "ok", "yeah", "yep", "nope", "nah", "sure",
        "alright", "wait", "waiting", "minute", "minutes", "second", "seconds", "hours", "days",
        "weeks", "months", "years", "love", "hate", "hated", "always", "never", "sometimes", "usually",
        "especially", "literally", "seriously", "honestly", "definitely", "probably", "actually",
        "anyway", "anyways", "though", "stuff", "things", "thing", "going", "gonna", "wanna", "gotta",
        "kinda", "sorta", "don't", "didn't", "doesn't", "can't", "won't", "wouldn't", "couldn't",
        "shouldn't", "isn't", "aren't", "wasn't", "weren't", "haven't", "hasn't", "hadn't", "i'm",
        "you're", "we're", "they're", "he's", "she's", "it's", "that's", "there's", "what's", "who's",
        "i've", "you've", "we've", "they've", "i'll", "you'll", "he'll", "she'll", "we'll", "they'll",
        "i'd", "you'd", "he'd", "she'd", "we'd", "they'd", "let's", "quality", "typing", "native",
        "custom", "offline", "privacy", "free", "transparent", "floating", "gesture", "preview"
    ]
}
