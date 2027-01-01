import Foundation

public enum KeyboardPage: String, CaseIterable, Sendable {
    case letters
    case numbers
    case symbols
}

public enum ShiftState: String, Sendable {
    case lowercase
    case shifted
    case capsLocked
}

public enum KeyKind: Equatable, Sendable {
    case character(String)
    case shift
    case backspace
    case modeSwitch(target: KeyboardPage, label: String)
    case comma
    case period
    case space
    case returnKey
    case dismiss
    case shortcut(TopBarAction)
    case customButton
}

public struct KeySpec: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: KeyKind
    public let label: String
    /// Secondary glyph shown above the main letter on iPadOS (inserted by flicking down!).
    public let flickLabel: String?
    public let systemImage: String?
    public let widthWeight: Double
    public let alternatives: [String]
    public let isAccent: Bool
    public let isSecondary: Bool

    public init(
        id: String? = nil,
        kind: KeyKind,
        label: String,
        flickLabel: String? = nil,
        systemImage: String? = nil,
        widthWeight: Double = 1.0,
        alternatives: [String] = [],
        isAccent: Bool = false,
        isSecondary: Bool = false
    ) {
        self.id = id ?? "\(kind)-\(label)"
        self.kind = kind
        self.label = label
        self.flickLabel = flickLabel
        self.systemImage = systemImage
        self.widthWeight = widthWeight
        self.alternatives = alternatives
        self.isAccent = isAccent
        self.isSecondary = isSecondary
    }
}

public enum KeyboardLayoutData {
    /// The currency key follows the region. The others stay on the symbols page and in its popup.
    static let currency: String = {
        let symbol = Locale.current.currencySymbol ?? "$"
        return ["$", "€", "£", "¥", "₹"].contains(symbol) ? symbol : "$"
    }()
    private static let otherCurrencies = Array(["$", "€", "£", "¥", "₹"].filter { $0 != currency }.prefix(3))

    /// Exact secondary flick mappings matching the user's iPadOS 27 screenshots.
    public static let iPadFlickMap: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": currency, "f": "&", "g": "*",
        "h": "(", "j": ")", "k": "'", "l": "\"",
        "z": "%", "x": "-", "c": "+", "v": "=", "b": "/",
        "n": ";", "m": ":", ",": "!", ".": "?"
    ]

    public static let longPressAlternatives: [String: [String]] = [
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["ß", "ś", "š"],
        "u": ["û", "ü", "ù", "ú", "ū"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
        ",": [";", ":", "!", "?", "'", "\""],
        ".": ["…", "?", "!", ".com", ".org", ".io"],
        "-": ["–", "—", "•"],
        "$": ["€", "£", "¥", "₹", "¢"],
        "€": ["$", "£", "¥", "₹", "¢"],
        "£": ["$", "€", "¥", "₹", "¢"],
        "¥": ["$", "€", "£", "₹", "¢"],
        "₹": ["$", "€", "£", "¥", "¢"],
        "&": ["§"],
        "\"": ["“", "”", "«", "»"],
        "'": ["’", "‘", "`"],
        "%": ["‰"],
        "0": ["°"],
        "?": ["¿"],
        "!": ["¡"]
    ]

    // MARK: - Compact / iPhone / Floating iPad Layout
    public static func rows(
        for page: KeyboardPage,
        shiftState: ShiftState,
        showCommaAndPeriod: Bool,
        showNumberRow: Bool = false,
        leftSpaceAction: SpaceSideKeyAction = .comma,
        rightSpaceAction: SpaceSideKeyAction = .period,
        customSpaceButton: CustomSpaceButtonConfig? = nil,
        returnLabel: String = "Search",
        returnSystemImage: String? = "magnifyingglass"
    ) -> [[KeySpec]] {
        let isUpper = shiftState != .lowercase
        let showSideSlots = showCommaAndPeriod || leftSpaceAction != .comma || rightSpaceAction != .period

        switch page {
        case .letters:
            let numRow = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            let r1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"].map { charKey($0, upper: isUpper, includeFlick: true) }
            let r2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"].map { charKey($0, upper: isUpper, includeFlick: true) }
            let shiftIcon = shiftSymbol(for: shiftState)
            var r3: [KeySpec] = [
                KeySpec(id: "shift", kind: .shift, label: "", systemImage: shiftIcon, widthWeight: 1.38, isSecondary: true)
            ]
            r3.append(contentsOf: ["z", "x", "c", "v", "b", "n", "m"].map { charKey($0, upper: isUpper, includeFlick: true) })
            r3.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.38, isSecondary: true))

            let r4 = bottomRow(
                leftMode: .modeSwitch(target: .numbers, label: "123"),
                leftLabel: "123",
                showCommaAndPeriod: showSideSlots,
                leftSpaceAction: leftSpaceAction,
                rightSpaceAction: rightSpaceAction,
                customSpaceButton: customSpaceButton,
                returnLabel: returnLabel,
                returnSystemImage: returnSystemImage
            )
            return showNumberRow ? [numRow, r1, r2, r3, r4] : [r1, r2, r3, r4]

        case .numbers:
            let r1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            let r2 = ["-", "/", ":", ";", "(", ")", currency, "&", "@", "\""].map { charKey($0, upper: false, includeFlick: false) }
            let extraRow = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { charKey($0, upper: false, includeFlick: false) }
            var r3: [KeySpec] = [
                KeySpec(id: "toSymbols", kind: .modeSwitch(target: .symbols, label: "#+="), label: "#+=", widthWeight: 1.38, isSecondary: true)
            ]
            r3.append(contentsOf: [".", ",", "?", "!", "'"].map { charKey($0, upper: false, includeFlick: false) })
            r3.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.38, isSecondary: true))

            let r4 = bottomRow(
                leftMode: .modeSwitch(target: .letters, label: "ABC"),
                leftLabel: "ABC",
                showCommaAndPeriod: false,
                matchLettersOuterWidths: showSideSlots,
                returnLabel: returnLabel,
                returnSystemImage: returnSystemImage
            )
            // Keep 5 rows when the dedicated number row is on so height & 1–0 never jump.
            return showNumberRow ? [r1, r2, extraRow, r3, r4] : [r1, r2, r3, r4]

        case .symbols:
            let numRow = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            let r1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { charKey($0, upper: false, includeFlick: false) }
            let r2 = (["_", "\\", "|", "~", "<", ">"] + otherCurrencies + ["•"]).map { charKey($0, upper: false, includeFlick: false) }
            let moreSym = ["§", "°", "±", "×", "÷", "«", "»", "…", "–", "—"].map { charKey($0, upper: false, includeFlick: false) }
            var r3: [KeySpec] = [
                KeySpec(id: "toNumbers", kind: .modeSwitch(target: .numbers, label: "123"), label: "123", widthWeight: 1.38, isSecondary: true)
            ]
            r3.append(contentsOf: [".", ",", "?", "!", "'"].map { charKey($0, upper: false, includeFlick: false) })
            r3.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.38, isSecondary: true))

            let r4 = bottomRow(
                leftMode: .modeSwitch(target: .letters, label: "ABC"),
                leftLabel: "ABC",
                showCommaAndPeriod: false,
                matchLettersOuterWidths: showSideSlots,
                returnLabel: returnLabel,
                returnSystemImage: returnSystemImage
            )
            return showNumberRow ? [numRow, r2, moreSym, r3, r4] : [r1, r2, r3, r4]
        }
    }

    // MARK: - Full-Width iPadOS 27 Layout (with Flick Numbers & Symbols!)
    public static func iPadRows(
        for page: KeyboardPage,
        shiftState: ShiftState,
        showCommaAndPeriod: Bool,
        showNumberRow: Bool = false,
        returnLabel: String = "Search",
        returnSystemImage: String? = "magnifyingglass"
    ) -> [[KeySpec]] {
        let isUpper = shiftState != .lowercase
        let shiftIcon = shiftSymbol(for: shiftState)

        switch page {
        case .letters:
            let numRow = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            // Row 1: Q(1)..P(0) + Delete (matches exact iPad screenshot!)
            var r1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"].map { charKey($0, upper: isUpper, includeFlick: true) }
            r1.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.18, isSecondary: true))

            // Row 2: A(@)..L(") + Wide Return/Search key
            var r2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"].map { charKey($0, upper: isUpper, includeFlick: true) }
            r2.append(KeySpec(
                id: "return",
                kind: .returnKey,
                label: returnSystemImage == nil ? returnLabel : "",
                systemImage: returnSystemImage,
                widthWeight: 1.68,
                isAccent: true
            ))

            // Row 3: Shift + Z(%)..M(:) + !/, + ?/. + Shift
            var r3: [KeySpec] = [
                KeySpec(id: "shift-l", kind: .shift, label: "", systemImage: shiftIcon, widthWeight: 1.0, isSecondary: true)
            ]
            r3.append(contentsOf: ["z", "x", "c", "v", "b", "n", "m"].map { charKey($0, upper: isUpper, includeFlick: true) })
            if showCommaAndPeriod {
                r3.append(KeySpec(id: "comma-r3", kind: .comma, label: ",", flickLabel: "!", alternatives: longPressAlternatives[","] ?? []))
                r3.append(KeySpec(id: "period-r3", kind: .period, label: ".", flickLabel: "?", alternatives: longPressAlternatives["."] ?? []))
            }
            r3.append(KeySpec(id: "shift-r", kind: .shift, label: "", systemImage: shiftIcon, widthWeight: 1.25, isSecondary: true))

            // Row 4: 123 + [space] + 123 + Dismiss. Comma and period are in row 3, as on Apple's iPad keyboard.
            let r4: [KeySpec] = [
                KeySpec(id: "mode-l", kind: .modeSwitch(target: .numbers, label: "123"), label: "123", widthWeight: 1.25, isSecondary: true),
                KeySpec(id: "space", kind: .space, label: " ", widthWeight: 6.6),
                KeySpec(id: "mode-r", kind: .modeSwitch(target: .numbers, label: "123"), label: "123", widthWeight: 1.55, isSecondary: true),
                KeySpec(id: "dismiss", kind: .dismiss, label: "", systemImage: "keyboard.chevron.compact.down", widthWeight: 1.4, isSecondary: true)
            ]

            return showNumberRow ? [numRow, r1, r2, r3, r4] : [r1, r2, r3, r4]

        case .numbers:
            var r1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            r1.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.18, isSecondary: true))

            var r2 = ["@", "#", currency, "&", "*", "(", ")", "'", "\""].map { charKey($0, upper: false, includeFlick: false) }
            r2.append(KeySpec(id: "return", kind: .returnKey, label: returnSystemImage == nil ? returnLabel : "", systemImage: returnSystemImage, widthWeight: 1.68, isAccent: true))

            var r3: [KeySpec] = [
                KeySpec(id: "sym-l", kind: .modeSwitch(target: .symbols, label: "#+="), label: "#+=", widthWeight: 1.0, isSecondary: true)
            ]
            r3.append(contentsOf: ["%", "-", "+", "=", "/", ";", ":", ",", "."].map { charKey($0, upper: false, includeFlick: false) })
            r3.append(KeySpec(id: "sym-r", kind: .modeSwitch(target: .symbols, label: "#+="), label: "#+=", widthWeight: 1.25, isSecondary: true))

            let r4: [KeySpec] = [
                KeySpec(id: "abc-l", kind: .modeSwitch(target: .letters, label: "ABC"), label: "ABC", widthWeight: 1.25, isSecondary: true),
                KeySpec(id: "space", kind: .space, label: " ", widthWeight: 6.6),
                KeySpec(id: "abc-r", kind: .modeSwitch(target: .letters, label: "ABC"), label: "ABC", widthWeight: 1.55, isSecondary: true),
                KeySpec(id: "dismiss", kind: .dismiss, label: "", systemImage: "keyboard.chevron.compact.down", widthWeight: 1.4, isSecondary: true)
            ]
            return [r1, r2, r3, r4]

        case .symbols:
            var r1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { charKey($0, upper: false, includeFlick: false) }
            r1.append(KeySpec(id: "backspace", kind: .backspace, label: "", systemImage: "delete.left", widthWeight: 1.18, isSecondary: true))

            var r2 = (otherCurrencies + ["_", "^", "[", "]", "{", "}"]).map { charKey($0, upper: false, includeFlick: false) }
            r2.append(KeySpec(id: "return", kind: .returnKey, label: returnSystemImage == nil ? returnLabel : "", systemImage: returnSystemImage, widthWeight: 1.68, isAccent: true))

            var r3: [KeySpec] = [
                KeySpec(id: "num-l", kind: .modeSwitch(target: .numbers, label: "123"), label: "123", widthWeight: 1.0, isSecondary: true)
            ]
            r3.append(contentsOf: ["§", "|", "~", "…", "\\", "<", ">", "!", "?"].map { charKey($0, upper: false, includeFlick: false) })
            r3.append(KeySpec(id: "num-r", kind: .modeSwitch(target: .numbers, label: "123"), label: "123", widthWeight: 1.25, isSecondary: true))

            let r4: [KeySpec] = [
                KeySpec(id: "abc-l", kind: .modeSwitch(target: .letters, label: "ABC"), label: "ABC", widthWeight: 1.25, isSecondary: true),
                KeySpec(id: "space", kind: .space, label: " ", widthWeight: 6.6),
                KeySpec(id: "abc-r", kind: .modeSwitch(target: .letters, label: "ABC"), label: "ABC", widthWeight: 1.55, isSecondary: true),
                KeySpec(id: "dismiss", kind: .dismiss, label: "", systemImage: "keyboard.chevron.compact.down", widthWeight: 1.4, isSecondary: true)
            ]
            return [r1, r2, r3, r4]
        }
    }

    private static func shiftSymbol(for state: ShiftState) -> String {
        switch state {
        case .lowercase: return "shift"
        case .shifted: return "shift.fill"
        case .capsLocked: return "capslock.fill"
        }
    }

    static func charKey(_ base: String, upper: Bool, includeFlick: Bool) -> KeySpec {
        let display = upper ? base.uppercased() : base
        let alts = longPressAlternatives[base.lowercased()]?.map { !upper ? $0 : $0 == "ß" ? "ẞ" : $0.uppercased() } ?? []
        let flick = includeFlick ? iPadFlickMap[base.lowercased()] : nil
        return KeySpec(
            id: "char-\(base)",
            kind: .character(display),
            label: display,
            flickLabel: flick,
            alternatives: alts
        )
    }

    private static func sideKeySpec(id: String, action: SpaceSideKeyAction) -> KeySpec {
        switch action {
        case .comma:
            return KeySpec(
                id: id,
                kind: .comma,
                label: ",",
                flickLabel: "!",
                widthWeight: 0.90,
                alternatives: longPressAlternatives[","] ?? []
            )
        case .period:
            return KeySpec(
                id: id,
                kind: .period,
                label: ".",
                flickLabel: "?",
                widthWeight: 0.90,
                alternatives: longPressAlternatives["."] ?? []
            )
        default:
            let topAction = action.topBarAction ?? .clipboard
            return KeySpec(
                id: "\(id)-\(topAction.rawValue)",
                kind: .shortcut(topAction),
                label: "",
                systemImage: topAction.systemImage,
                widthWeight: 0.90,
                isSecondary: true
            )
        }
    }

    private static func bottomRow(
        leftMode: KeyKind,
        leftLabel: String,
        showCommaAndPeriod: Bool,
        matchLettersOuterWidths: Bool = false,
        leftSpaceAction: SpaceSideKeyAction = .comma,
        rightSpaceAction: SpaceSideKeyAction = .period,
        customSpaceButton: CustomSpaceButtonConfig? = nil,
        returnLabel: String,
        returnSystemImage: String?
    ) -> [KeySpec] {
        let customPlacement = (customSpaceButton?.placement ?? .off)
        let customSpec: KeySpec? = (customPlacement != .off) ? customSpaceButton.map {
            KeySpec(
                id: "customSpaceButton-\($0.sfSymbol)",
                kind: .customButton,
                label: "",
                systemImage: $0.sfSymbol,
                widthWeight: 0.90,
                isSecondary: true
            )
        } : nil
        let keepOuter = showCommaAndPeriod || matchLettersOuterWidths || customSpec != nil
        var row: [KeySpec] = [
            KeySpec(id: "mode", kind: leftMode, label: leftLabel, widthWeight: keepOuter ? 1.55 : 2.15, isSecondary: true)
        ]

        if customPlacement == .left, let customSpec {
            row.append(customSpec)
        }
        if showCommaAndPeriod {
            row.append(sideKeySpec(id: "spaceLeft", action: leftSpaceAction))
        }

        let baseSpaceWeight: Double = showCommaAndPeriod ? 4.65 : (matchLettersOuterWidths ? 6.45 : 5.15)
        let spaceWeight: Double = max(2.85, baseSpaceWeight - (customSpec != nil ? 0.90 : 0.0))
        row.append(
            KeySpec(
                id: "space",
                kind: .space,
                label: " ",
                widthWeight: spaceWeight
            )
        )

        if showCommaAndPeriod {
            row.append(sideKeySpec(id: "spaceRight", action: rightSpaceAction))
        }
        if customPlacement == .right, let customSpec {
            row.append(customSpec)
        }

        row.append(
            KeySpec(
                id: "return",
                kind: .returnKey,
                label: returnSystemImage == nil ? returnLabel : "",
                systemImage: returnSystemImage,
                widthWeight: keepOuter ? 1.65 : 2.15,
                isAccent: true
            )
        )

        return row
    }
}
