import Foundation

/// Fast, 100% offline swipe-typing (gesture typing) decoder.
/// Matches a touch path sampled across key centers against a curated on-device
/// English lexicon ordered by frequency — zero network calls, ~1–3ms per word.
public final class SwipeTypingEngine: Sendable {
    public static let shared = SwipeTypingEngine()

    private struct Entry: Sendable {
        let word: String
        let chars: [Character]
        let first: Character
        let last: Character
        let frequencyBoost: Double
    }

    private let entriesByFirst: [Character: [Entry]]

    /// Deduplicated lowercase-unique lexicon shared across `SuggestionEngine`, `AutocorrectEngine`, and swipe decoding.
    public static let uniqueLexiconWords: [String] = {
        var seen = Set<String>()
        seen.reserveCapacity(lexiconWords.count)
        var out: [String] = []
        out.reserveCapacity(lexiconWords.count)
        for word in lexiconWords {
            let lower = word.lowercased()
            if seen.insert(lower).inserted {
                out.append(word)
            }
        }
        return out
    }()

    private init() {
        var list: [Entry] = []
        let unique = Self.uniqueLexiconWords
        list.reserveCapacity(unique.count)
        for (rank, raw) in unique.enumerated() {
            let lower = raw.lowercased()
            // Apostrophes are available only as alternates on the letters page.
            let letters = lower.filter { $0 != "'" && $0 != "’" }
            guard letters.count >= 2, let first = letters.first, let last = letters.last else { continue }
            // Earlier words in the frequency list get a slight natural preference.
            let boost = max(0.0, 1.0 - (Double(rank) / Double(unique.count))) * 0.42
            list.append(Entry(
                word: raw,
                chars: Array(letters),
                first: first,
                last: last,
                frequencyBoost: boost
            ))
        }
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
        guard maxResults > 0, path.count >= 3, !keyCenters.isEmpty, keyWidth > 8 else { return [] }

        // Resample touch path uniformly so speed variations don't skew scoring.
        var sampled: [CGPoint] = []
        sampled.reserveCapacity(24)
        resample(path: path, targetCount: 24, into: &sampled)
        guard let startPoint = sampled.first, let endPoint = sampled.last else { return [] }

        let startCandidates = nearestKeys(to: startPoint, in: keyCenters, count: 3, maxDist: keyWidth * 1.45)
        let endCandidates = nearestKeys(to: endPoint, in: keyCenters, count: 4, maxDist: keyWidth * 1.65)
        guard !startCandidates.isEmpty, !endCandidates.isEmpty else { return [] }

        let endSet = Set(endCandidates)
        let pathLength = polylineLength(sampled)

        // Collect plausible entries starting near the first touched key.
        var scored: [(entry: Entry, score: Double)] = []
        scored.reserveCapacity(32)
        var wordPoints: [CGPoint] = []
        wordPoints.reserveCapacity(16)
        var idealPath: [CGPoint] = []
        idealPath.reserveCapacity(sampled.count)
        let normUnit = max(18.0, Double(keyWidth))
        let invSampleCount = 1.0 / Double(sampled.count)

        for ch in startCandidates {
            guard let bucket = entriesByFirst[ch] else { continue }
            for entry in bucket where endSet.contains(entry.last) {
                wordPoints.removeAll(keepingCapacity: true)
                var valid = true
                for c in entry.chars {
                    if let p = keyCenters[c] {
                        // Collapse consecutive duplicate letters in geometric path (e.g. "ll" -> single dwell).
                        if let prev = wordPoints.last, distanceSq(prev, p) < 1.0 {
                            continue
                        }
                        wordPoints.append(p)
                    } else {
                        valid = false
                        break
                    }
                }
                guard valid, wordPoints.count >= 2, let firstWordPt = wordPoints.first, let lastWordPt = wordPoints.last else { continue }

                // Start & end accuracy reject obvious non-matches before resampling.
                let startErr = Double(distance(startPoint, firstWordPt)) / normUnit
                if startErr > 1.35 { continue }
                let endErr = Double(distance(endPoint, lastWordPt)) / normUnit
                if endErr > 1.45 { continue }

                resample(path: wordPoints, targetCount: sampled.count, into: &idealPath)
                var sumDist = 0.0
                for i in 0..<sampled.count {
                    sumDist += Double(distance(sampled[i], idealPath[i]))
                }
                let avgDist = (sumDist * invSampleCount) / normUnit
                if avgDist > 1.85 { continue }

                let idealLen = max(1.0, Double(polylineLength(wordPoints)))
                let lenRatioErr = abs(Double(pathLength) - idealLen) / max(Double(pathLength), idealLen)

                // Lower score = better match.
                let totalScore = (avgDist * 1.15)
                    + (startErr * 0.55)
                    + (endErr * 0.65)
                    + (lenRatioErr * 0.42)
                    - entry.frequencyBoost
                scored.append((entry, totalScore))
            }
        }

        guard !scored.isEmpty else { return [] }
        scored.sort { $0.score < $1.score }

        var results: [String] = []
        results.reserveCapacity(maxResults)
        for item in scored {
            if !results.contains(item.entry.word) {
                results.append(item.entry.word)
                if results.count >= maxResults { break }
            }
        }
        return results
    }

    // MARK: - Geometry Helpers
    /// Direct top-K selection using squared distance — avoids 4 intermediate arrays & sqrt per key.
    private func nearestKeys(to point: CGPoint, in centers: [Character: CGPoint], count: Int, maxDist: CGFloat) -> [Character] {
        let maxDistSq = maxDist * maxDist
        var best: [(char: Character, distSq: CGFloat)] = []
        best.reserveCapacity(count)

        for (char, center) in centers {
            let dSq = distanceSq(point, center)
            guard dSq <= maxDistSq else { continue }
            if best.count < count {
                best.append((char, dSq))
                var i = best.count - 1
                while i > 0 && best[i].distSq < best[i - 1].distSq {
                    best.swapAt(i, i - 1)
                    i -= 1
                }
            } else if dSq < best[count - 1].distSq {
                best[count - 1] = (char, dSq)
                var i = count - 1
                while i > 0 && best[i].distSq < best[i - 1].distSq {
                    best.swapAt(i, i - 1)
                    i -= 1
                }
            }
        }
        return best.map(\.char)
    }

    @inline(__always)
    private func distanceSq(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return dx * dx + dy * dy
    }

    @inline(__always)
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

    private func resample(path: [CGPoint], targetCount: Int, into result: inout [CGPoint]) {
        result.removeAll(keepingCapacity: true)
        guard path.count >= 2, targetCount >= 2 else {
            result.append(contentsOf: path)
            return
        }
        let totalLen = polylineLength(path)
        guard totalLen > 0.001 else {
            for _ in 0..<targetCount { result.append(path[0]) }
            return
        }

        let interval = totalLen / CGFloat(targetCount - 1)
        result.append(path[0])
        var accumulated: CGFloat = 0
        var prev = path[0]
        var idx = 1

        while idx < path.count && result.count < targetCount - 1 {
            let curr = path[idx]
            let seg = distance(prev, curr)
            if seg > 0.0001 && accumulated + seg >= interval {
                let t = (interval - accumulated) / seg
                let newPt = CGPoint(x: prev.x + t * (curr.x - prev.x), y: prev.y + t * (curr.y - prev.y))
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
    }

    // Curated high-frequency offline English lexicon (~1,150 everyday words + contractions + tech words)
    public static let lexiconWords: [String] = [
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
