import SwiftUI

/// Pixel-accurate SwiftUI rendering of the iOS 27 & iPadOS 27 Liquid Glass NativeKey keyboard.
/// Supports iPhone, full edge-to-edge iPad (with secondary key-flick glyphs & 5 suggestions),
/// and compact Floating iPad card mode.
public struct NativeKeyPreviewKeyboard: View {
    @Binding public var text: String
    @Binding public var settings: KeyboardSettings
    @ObservedObject public var clipboardStore: ClipboardStore

    public var isDarkOverride: Bool?
    public var showBackdropIcons: Bool
    public var returnKeySymbol: String
    public var compactWidth: CGFloat?
    public var isIPadLayout: Bool
    public var isFloatingCard: Bool

    @State private var currentPage: KeyboardPage = .letters
    @State private var shiftState: ShiftState = .shifted
    @State private var showingPredictions = false
    @State private var showClipboardDrawer = false
    @State private var showEmojiDrawer = false
    @State private var selectedEmojiCategory = 0
    @State private var pressedKeyID: String?
    @State private var flickProgressByKey: [String: CGFloat] = [:]
    @State private var flickTriggeredKeyID: String?
    @State private var lastTypedPopup: (id: String, text: String)?
    @State private var historyTracker = TextHistoryTracker()
    @State private var suggestionEngine = SuggestionEngine()
    @State private var lastSpaceTap: Date = .distantPast
    @State private var toastMessage: String?

    @Environment(\.colorScheme) private var systemColorScheme

    public init(
        text: Binding<String>,
        settings: Binding<KeyboardSettings>,
        clipboardStore: ClipboardStore,
        isDarkOverride: Bool? = nil,
        showBackdropIcons: Bool = false,
        returnKeySymbol: String = "magnifyingglass",
        compactWidth: CGFloat? = nil,
        isIPadLayout: Bool = false,
        isFloatingCard: Bool = false
    ) {
        self._text = text
        self._settings = settings
        self.clipboardStore = clipboardStore
        self.isDarkOverride = isDarkOverride
        self.showBackdropIcons = showBackdropIcons
        self.returnKeySymbol = returnKeySymbol
        self.compactWidth = compactWidth
        self.isIPadLayout = isIPadLayout
        self.isFloatingCard = isFloatingCard
    }

    private var isDark: Bool {
        if let isDarkOverride { return isDarkOverride }
        switch settings.appearance {
        case .dark: return true
        case .light: return false
        case .system: return systemColorScheme == .dark
        }
    }

    private var maxSuggestions: Int {
        (isIPadLayout && !isFloatingCard) ? 5 : 3
    }

    private var currentSuggestions: [String] {
        suggestionEngine.suggestions(for: text, maxCount: maxSuggestions)
    }

    private var cornerShape: UnevenRoundedRectangle {
        let r = CGFloat(settings.sheetCornerRadius)
        let bottomR: CGFloat = isFloatingCard ? r : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: r,
            bottomLeadingRadius: bottomR,
            bottomTrailingRadius: bottomR,
            topTrailingRadius: r,
            style: .continuous
        )
    }

    private var totalHeight: CGFloat {
        let barDelta: CGFloat = settings.showTopBar ? 0 : 48
        if isFloatingCard { return 296 - barDelta }
        return (isIPadLayout ? 292 : 270) - barDelta
    }

    private var keysHeight: CGFloat {
        isIPadLayout && !isFloatingCard ? 228 : 206
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if showBackdropIcons {
                HomeIconBlurBackdrop(isDark: isDark)
            }

            VStack(spacing: 0) {
                if settings.showTopBar {
                    topBar
                        .frame(height: 44)
                        .padding(.top, 6)
                } else {
                    Spacer().frame(height: 6)
                }

                if showClipboardDrawer {
                    clipboardDrawerView
                        .frame(height: keysHeight)
                } else if showEmojiDrawer {
                    emojiDrawerView
                        .frame(height: keysHeight)
                } else {
                    keyGridView
                        .frame(height: keysHeight)
                        .padding(.top, 4)
                }

                if isFloatingCard {
                    HStack(spacing: 3) {
                        Circle().frame(width: 4, height: 4)
                        Circle().frame(width: 4, height: 4)
                        Circle().frame(width: 4, height: 4)
                    }
                    .foregroundStyle(isDark ? .white.opacity(0.45) : .black.opacity(0.35))
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                }
            }
            .padding(.bottom, isFloatingCard ? 2 : 10)
            .background {
                sheetBackground
            }
            .clipShape(cornerShape)
            .overlay {
                cornerShape
                    .stroke(
                        LinearGradient(
                            colors: isDark
                                ? [.white.opacity(0.22), .white.opacity(0.06), isFloatingCard ? .white.opacity(0.10) : .clear]
                                : [.white.opacity(0.85), .white.opacity(0.30), .clear],
                            startPoint: .top,
                            endPoint: isFloatingCard ? .bottom : .center
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: isFloatingCard ? .black.opacity(0.38) : .clear, radius: 18, y: 8)

            if let toastMessage {
                Text(toastMessage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.75)))
                    .padding(.bottom, keysHeight + 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .frame(maxWidth: isFloatingCard ? 332 : (compactWidth ?? .infinity))
        .frame(height: totalHeight)
    }

    private var sheetBackground: some View {
        ZStack {
            Rectangle()
                .fill(isDark ? .ultraThinMaterial : .regularMaterial)
                .environment(\.colorScheme, isDark ? .dark : .light)
            Rectangle()
                .fill(
                    isDark
                        ? Color(red: 0.08, green: 0.09, blue: 0.08).opacity(0.58)
                        : Color(white: 0.92).opacity(0.52)
                )
        }
    }

    // MARK: - Top Bar
    private var topBar: some View {
        HStack(spacing: 0) {
            switch showingPredictions ? TopBarDisplayMode.predictions : settings.topBarMode {
            case .predictions:
                predictionSlots(currentSuggestions)
                if showingPredictions {
                    if settings.bubbleTopBarActions {
                        Spacer().frame(width: 6)
                    } else {
                        topBarDivider
                    }
                    actionButton(.predictions, width: settings.bubbleTopBarActions ? 34 : 32)
                        .accessibilityLabel("Return to shortcuts")
                }

            case .shortcuts:
                let combined = settings.allPinnedActions
                let actions = combined.isEmpty
                    ? [.clipboard, .undo, .redo, .paste, .cursorLeft, .cursorRight]
                    : Array(combined.prefix(7))
                ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                    if index > 0 {
                        if settings.bubbleTopBarActions {
                            Spacer(minLength: 4)
                        } else {
                            topBarDivider
                        }
                    }
                    actionButton(action, width: settings.bubbleTopBarActions ? 34 : nil)
                        .frame(maxWidth: settings.bubbleTopBarActions ? nil : .infinity)
                }

            case .hybrid:
                let leftList = Array(settings.leftPinnedActions.prefix(isFloatingCard ? 1 : 2))
                let rightList = Array(settings.rightPinnedActions.prefix(isFloatingCard ? 1 : 2))
                let bubbled = settings.bubbleTopBarActions

                if !leftList.isEmpty {
                    HStack(spacing: bubbled ? 6 : 2) {
                        ForEach(leftList) { action in
                            actionButton(action, width: bubbled ? 34 : 32)
                        }
                    }
                    if bubbled {
                        Spacer().frame(width: 6)
                    } else {
                        topBarDivider
                    }
                }

                predictionSlots(currentSuggestions)

                if !rightList.isEmpty {
                    if bubbled {
                        Spacer().frame(width: 6)
                    } else {
                        topBarDivider
                    }
                    HStack(spacing: bubbled ? 6 : 2) {
                        ForEach(rightList) { action in
                            actionButton(action, width: bubbled ? 34 : 32)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, settings.bubbleTopBarActions ? 8 : 18)
    }

    private func predictionSlots(_ words: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(words.prefix(maxSuggestions).enumerated()), id: \.offset) { idx, word in
                if idx > 0 {
                    topBarDivider
                }
                Button {
                    applySuggestion(word)
                } label: {
                    Text(word)
                        .font(.system(size: isIPadLayout && !isFloatingCard ? 16 : 16.5, weight: .regular))
                        .foregroundStyle(isDark ? Color.white.opacity(0.76) : Color.black.opacity(0.78))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(word.isEmpty)
            }
        }
    }

    private func actionButton(_ action: TopBarAction, width: CGFloat?) -> some View {
        let isActive = (action == .clipboard && showClipboardDrawer) || (action == .emoji && showEmojiDrawer)
        let isDisabled = (action == .undo && !historyTracker.canUndo) || (action == .redo && !historyTracker.canRedo)
        let bubbled = settings.bubbleTopBarActions

        let iconSize: CGFloat = {
            guard bubbled else { return 15 }
            switch action {
            case .clipboard, .copy: return 11.5
            case .paste: return 12.0
            default: return 13.0
            }
        }()

        return Button {
            performTopBarAction(action)
        } label: {
            Image(systemName: bubbled ? action.filledSystemImage : action.systemImage)
                .font(.system(size: iconSize, weight: bubbled ? .semibold : .medium))
                .foregroundStyle(
                    isActive
                        ? (isDark ? Color.white : Color.accentColor)
                        : (bubbled
                            ? (isDark ? Color.white.opacity(isDisabled ? 0.36 : 1.0) : Color(white: 0.12).opacity(isDisabled ? 0.36 : 0.92))
                            : (isDark ? Color.white.opacity(isDisabled ? 0.30 : 0.80) : Color.black.opacity(isDisabled ? 0.28 : 0.76)))
                )
                .frame(width: width, height: bubbled ? 34 : 32)
                .padding(.horizontal, width == nil ? 6 : 0)
                .background {
                    if bubbled {
                        let fill: Color = isActive
                            ? (isDark ? Color.white.opacity(0.38) : Color.accentColor.opacity(0.18))
                            : (isDark ? Color.white.opacity(isDisabled ? 0.14 : 0.24) : Color.white.opacity(isDisabled ? 0.62 : 0.92))
                        Circle()
                            .fill(fill)
                    } else if isActive {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.20) : Color.accentColor.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(action.title)
    }

    private var topBarDivider: some View {
        RoundedRectangle(cornerRadius: 0.5)
            .fill(isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.14))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }

    // MARK: - Keys Grid
    private var keyGridView: some View {
        GeometryReader { geo in
            let useFullPad = isIPadLayout && !isFloatingCard
            let rows = useFullPad
                ? KeyboardLayoutData.iPadRows(
                    for: currentPage,
                    shiftState: shiftState,
                    showCommaAndPeriod: settings.showCommaAndPeriod,
                    showNumberRow: settings.showNumberRow,
                    returnLabel: "Search",
                    returnSystemImage: returnKeySymbol
                )
                : KeyboardLayoutData.rows(
                    for: currentPage,
                    shiftState: shiftState,
                    showCommaAndPeriod: settings.showCommaAndPeriod,
                    showNumberRow: settings.showNumberRow,
                    returnLabel: "Search",
                    returnSystemImage: returnKeySymbol
                )

            let sidePadding: CGFloat = useFullPad ? 8.0 : 6.0
            let hGap: CGFloat = useFullPad ? 7.5 : 5.5
            let vGap: CGFloat = useFullPad ? 9.0 : 10.5
            let rowHeight = (geo.size.height - vGap * CGFloat(rows.count - 1) - 4) / CGFloat(rows.count)
            let usableWidth = geo.size.width - sidePadding * 2

            let homeRowIdx = (currentPage == .letters && settings.showNumberRow) ? 2 : 1
            VStack(spacing: vGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    let leadingInset: CGFloat = {
                        if useFullPad {
                            return (currentPage == .letters && rowIdx == homeRowIdx) ? sidePadding + 28 : sidePadding
                        }
                        return (currentPage == .letters && rowIdx == homeRowIdx) ? sidePadding + (usableWidth / 10.0) * 0.48 : sidePadding
                    }()
                    let trailingInset: CGFloat = {
                        if useFullPad { return sidePadding }
                        return (currentPage == .letters && rowIdx == homeRowIdx) ? sidePadding + (usableWidth / 10.0) * 0.48 : sidePadding
                    }()

                    let rowWidth = geo.size.width - leadingInset - trailingInset
                    let totalGaps = hGap * CGFloat(max(0, row.count - 1))
                    let totalWeight = row.reduce(0.0) { $0 + $1.widthWeight }
                    let unit = (rowWidth - totalGaps) / CGFloat(totalWeight)

                    HStack(spacing: hGap) {
                        ForEach(row) { spec in
                            let keyW = unit * CGFloat(spec.widthWeight)
                            keyButton(spec: spec, width: keyW, height: rowHeight)
                        }
                    }
                    .padding(.leading, leadingInset)
                    .padding(.trailing, trailingInset)
                }
            }
            .padding(.top, 2)
        }
    }

    private func keyButton(spec: KeySpec, width: CGFloat, height: CGFloat) -> some View {
        let isPressed = (pressedKeyID == spec.id)
        let isActiveShift = (spec.kind == .shift && shiftState != .lowercase)
        let flickProgress = flickProgressByKey[spec.id] ?? 0
        let visibleFlick: String? = {
            guard settings.enableKeyFlicks, let flick = spec.flickLabel else { return nil }
            if !settings.showSymbolFlickHints {
                guard flick.count == 1, let ch = flick.first, ch.isNumber else { return nil }
            }
            return flick
        }()
        let hasFlick = visibleFlick != nil && spec.systemImage == nil

        let bg: Color = {
            if isDark {
                if spec.isAccent {
                    return isPressed ? .white.opacity(0.70) : .white.opacity(0.52)
                } else if isActiveShift {
                    return isPressed ? .white.opacity(0.46) : .white.opacity(0.28)
                } else if spec.isSecondary {
                    return isPressed ? .white.opacity(0.32) : .white.opacity(0.18)
                } else {
                    return isPressed ? .white.opacity(0.42) : .white.opacity(0.24)
                }
            } else {
                if spec.isAccent {
                    return isPressed ? .blue.opacity(0.82) : .blue.opacity(0.94)
                } else if isActiveShift {
                    return .white
                } else if spec.isSecondary {
                    return isPressed ? .white.opacity(0.95) : Color(white: 0.80).opacity(0.72)
                } else {
                    return isPressed ? Color(white: 0.88) : .white.opacity(0.92)
                }
            }
        }()

        let fg: Color = {
            if isDark {
                return spec.isAccent ? Color(white: 0.46).opacity(0.92) : .white.opacity(0.98)
            } else {
                return spec.isAccent ? .white : Color(white: 0.08).opacity(0.96)
            }
        }()

        let isModeKey: Bool = {
            if case .modeSwitch = spec.kind { return true }
            return false
        }()

        return ZStack {
            RoundedRectangle(cornerRadius: height > 48 ? 10 : 8.5, style: .continuous)
                .fill(bg)
                .shadow(color: isDark ? .clear : .black.opacity(0.14), radius: 0.5, x: 0, y: 1)

            if let symbol = spec.systemImage {
                Image(systemName: symbol)
                    .font(.system(size: spec.kind == .returnKey ? 19 : 18.5, weight: isActiveShift ? .semibold : .regular))
                    .foregroundStyle(fg)
            } else if hasFlick, let flick = visibleFlick {
                let isCompact = height < 48
                VStack(spacing: isCompact ? 0 : 1) {
                    Text(flick)
                        .font(.system(size: isCompact ? 9.5 : 11.5, weight: .regular))
                        .foregroundStyle(isDark ? .white.opacity(0.48 + flickProgress * 0.52) : .black.opacity(0.42 + flickProgress * 0.58))
                        .scaleEffect(1.0 + flickProgress * 0.45)
                        .offset(y: flickProgress * 11)
                    Text(spec.label)
                        .font(.system(size: isCompact ? 20 : 21, weight: .regular))
                        .foregroundStyle(fg)
                        .opacity(max(0.2, 1.0 - flickProgress * 0.78))
                        .offset(y: flickProgress * 6)
                }
            } else {
                Text(spec.label)
                    .font(.system(
                        size: spec.kind == .comma || spec.kind == .period ? 24 : (isModeKey ? 15.5 : 22.5),
                        weight: spec.isSecondary ? .medium : .regular
                    ))
                    .foregroundStyle(fg)
            }
        }
        .frame(width: width, height: height)
        .scaleEffect(isPressed ? 0.96 : 1.0)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if settings.enableKeyPopups && !isIPadLayout, let popup = lastTypedPopup, popup.id == spec.id {
                Text(popup.text)
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(isDark ? .white : .black)
                    .frame(width: max(44, width * 1.25), height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(isDark ? Color(white: 0.34).opacity(0.96) : .white)
                            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                    )
                    .offset(y: -58)
                    .allowsHitTesting(false)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if pressedKeyID != spec.id {
                        pressedKeyID = spec.id
                    }
                    if hasFlick {
                        let dy = max(0, value.translation.height)
                        let dx = abs(value.translation.width)
                        flickProgressByKey[spec.id] = (dx < 18) ? min(1, dy / 22.0) : 0
                        if dy > 16 && dx < 18 {
                            flickTriggeredKeyID = spec.id
                        }
                    }
                }
                .onEnded { value in
                    pressedKeyID = nil
                    let didFlick = (flickTriggeredKeyID == spec.id) || (hasFlick && value.translation.height > 16 && abs(value.translation.width) < 18)
                    flickProgressByKey[spec.id] = 0
                    flickTriggeredKeyID = nil

                    if didFlick, let flick = visibleFlick {
                        text += flick
                        historyTracker.recordInsert(flick)
                        showToast("Flicked “\(flick)”")
                    } else {
                        handleKeyTap(spec)
                    }
                }
        )
    }

    // MARK: - Drawers
    private var clipboardDrawerView: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Clipboard History")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isDark ? .white : .primary)
                Spacer()
                Button {
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        showToast("No text to save")
                        return
                    }
                    let saved = clipboardStore.add(text, sourceNote: "Demo")
                    showToast(saved ? "Saved to local clipboard history" : "Clipboard full or clip too large")
                } label: {
                    Text("Save Current")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isDark ? .white : .accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(isDark ? .white.opacity(0.18) : .blue.opacity(0.14)))
                }
                .buttonStyle(.plain)

                Button { clipboardStore.clearUnpinned() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(isDark ? .white.opacity(0.65) : .secondary)
                }
                .buttonStyle(.plain)

                Button { showClipboardDrawer = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(isDark ? .white.opacity(0.65) : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)

            if clipboardStore.items.isEmpty {
                Spacer()
                Text("No saved clips yet.\nTap “Save Current” to test.")
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(isDark ? .white.opacity(0.6) : .secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(clipboardStore.items) { item in
                            HStack(spacing: 8) {
                                Button {
                                    text += item.text
                                    historyTracker.recordInsert(item.text)
                                    showClipboardDrawer = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.previewText)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(isDark ? .white : .primary)
                                            .lineLimit(1)
                                        Text("\(item.isPinned ? "Pinned · " : "")\(item.characterCountLabel) · \(item.sourceNote)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(isDark ? .white.opacity(0.55) : .secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if !clipboardStore.togglePin(item) {
                                        showToast("Pin limit reached")
                                    }
                                } label: {
                                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                        .font(.system(size: 12))
                                        .foregroundStyle(item.isPinned ? .orange : (isDark ? .white.opacity(0.6) : .secondary))
                                }
                                .buttonStyle(.plain)

                                Button { clipboardStore.delete(item) } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(isDark ? .white.opacity(0.45) : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isDark ? .white.opacity(item.isPinned ? 0.22 : 0.14) : .white.opacity(item.isPinned ? 0.96 : 0.78))
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private var emojiDrawerView: some View {
        let category = EmojiCatalog.categories[selectedEmojiCategory]
        return VStack(spacing: 6) {
            HStack {
                Button("ABC") { showEmojiDrawer = false }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isDark ? .white : .accentColor)
                    .buttonStyle(.plain)
                Spacer()
                HStack(spacing: 10) {
                    ForEach(Array(EmojiCatalog.categories.enumerated()), id: \.offset) { idx, cat in
                        Button { selectedEmojiCategory = idx } label: {
                            Image(systemName: cat.systemImage)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(idx == selectedEmojiCategory ? (isDark ? .white : .accentColor) : (isDark ? .white.opacity(0.5) : .secondary))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(idx == selectedEmojiCategory ? (isDark ? .white.opacity(0.20) : .blue.opacity(0.15)) : .clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
                Button { deleteLastCharacter() } label: {
                    Image(systemName: "delete.left")
                        .foregroundStyle(isDark ? .white.opacity(0.8) : .primary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: isIPadLayout && !isFloatingCard ? 12 : 8), spacing: 6) {
                    ForEach(category.emojis, id: \.self) { emoji in
                        Button {
                            text += emoji
                            historyTracker.recordInsert(emoji)
                        } label: {
                            Text(emoji)
                                .font(.system(size: 24))
                                .frame(height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }

    // MARK: - Actions
    private func handleKeyTap(_ spec: KeySpec) {
        switch spec.kind {
        case .character(let ch):
            text += ch
            historyTracker.recordInsert(ch)
            flashPopup(id: spec.id, text: ch)
            if shiftState == .shifted { shiftState = .lowercase }

        case .comma:
            text += ","
            historyTracker.recordInsert(",")
            flashPopup(id: spec.id, text: ",")

        case .period:
            text += "."
            historyTracker.recordInsert(".")
            flashPopup(id: spec.id, text: ".")
            if settings.autoCapitalize && currentPage == .letters { shiftState = .shifted }

        case .space:
            let now = Date()
            if settings.doubleSpacePeriod, now.timeIntervalSince(lastSpaceTap) < 0.32, text.hasSuffix(" "), !text.hasSuffix(". ") {
                text.removeLast()
                text += ". "
                historyTracker.recordReplacement(of: " ", with: ". ")
                if settings.autoCapitalize && currentPage == .letters { shiftState = .shifted }
                lastSpaceTap = .distantPast
            } else {
                text += " "
                historyTracker.recordInsert(" ")
                lastSpaceTap = now
            }

        case .returnKey:
            text += "\n"
            historyTracker.recordInsert("\n")
            if settings.autoCapitalize && currentPage == .letters { shiftState = .shifted }

        case .shift:
            switch shiftState {
            case .lowercase: shiftState = .shifted
            case .shifted: shiftState = .capsLocked
            case .capsLocked: shiftState = .lowercase
            }

        case .backspace:
            deleteLastCharacter()

        case .dismiss:
            showToast("Dismiss keyboard tapped")

        case .shortcut(let action):
            performTopBarAction(action)

        case .customButton:
            if settings.customSpaceButton.mode == .action {
                performTopBarAction(settings.customSpaceButton.action)
            } else {
                showToast("Custom shortcut tapped")
            }

        case .modeSwitch(let target, _):
            currentPage = target
        }
    }

    private func deleteLastCharacter() {
        guard !text.isEmpty else { return }
        let removed = String(text.removeLast())
        historyTracker.recordDelete(removed)
        if settings.autoCapitalize && currentPage == .letters && SuggestionEngine.startsSentence(after: text) {
            shiftState = .shifted
        }
    }

    private func applySuggestion(_ word: String) {
        let current = SuggestionEngine.extractCurrentWord(from: text)
        let insertion = word + " "
        text.removeLast(current.count)
        text += insertion
        historyTracker.recordReplacement(of: current, with: insertion)
    }

    private func performTopBarAction(_ action: TopBarAction) {
        switch action {
        case .clipboard:
            showEmojiDrawer = false
            showClipboardDrawer.toggle()
        case .undo, .redo:
            guard let edit = historyTracker.popEdit(undo: action == .undo) else { return }
            guard edit.remove.isEmpty || text.hasSuffix(edit.remove) else {
                historyTracker.reset()
                return
            }
            text.removeLast(edit.remove.count)
            text += edit.insert
        case .paste:
            if let first = clipboardStore.items.first {
                text += first.text
                historyTracker.recordInsert(first.text)
                showToast("Pasted latest clip")
            }
        case .copy:
            let snippet = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !snippet.isEmpty {
                let saved = clipboardStore.add(snippet, sourceNote: "Copied")
                showToast(saved ? "Copied to clipboard history" : "Clipboard full or clip too large")
            }
        case .selectAll:
            showToast("Jump Back moves the cursor in the iOS keyboard")
        case .cursorLeft, .cursorRight:
            showToast("Cursor scrubbing ready on real iOS")
        case .emoji:
            showClipboardDrawer = false
            showEmojiDrawer.toggle()
        case .predictions:
            showingPredictions.toggle()
        case .settings:
            showToast("Quick Settings drawer opens in the iOS keyboard")
        case .dismiss:
            showClipboardDrawer = false
            showEmojiDrawer = false
        }
    }

    private func flashPopup(id: String, text: String) {
        guard settings.enableKeyPopups else { return }
        lastTypedPopup = (id: id, text: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            if lastTypedPopup?.id == id { lastTypedPopup = nil }
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeOut(duration: 0.18)) { toastMessage = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeIn(duration: 0.2)) {
                if toastMessage == message { toastMessage = nil }
            }
        }
    }
}

public struct HomeIconBlurBackdrop: View {
    public let isDark: Bool

    public init(isDark: Bool) { self.isDark = isDark }

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.10, green: 0.12, blue: 0.10), Color(red: 0.06, green: 0.08, blue: 0.07)]
                    : [Color(red: 0.72, green: 0.80, blue: 0.90), Color(red: 0.86, green: 0.82, blue: 0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(spacing: 28) {
                HStack(spacing: 30) {
                    iconBlob(.green, size: 62)
                    iconBlob(.purple, size: 62)
                    iconBlob(.teal, size: 58)
                    iconBlob(.pink, size: 58)
                }
                HStack(spacing: 30) {
                    iconBlob(.red, size: 52)
                    iconBlob(.blue, size: 62)
                    iconBlob(.green.opacity(0.9), size: 64)
                    iconBlob(.indigo, size: 58)
                }
                HStack(spacing: 34) {
                    iconBlob(.green, size: 56)
                    iconBlob(.blue.opacity(0.85), size: 56)
                    iconBlob(.green.opacity(0.8), size: 60)
                    iconBlob(.red.opacity(0.85), size: 54)
                }
            }
            .blur(radius: 26)
            .opacity(isDark ? 0.58 : 0.45)
        }
        .clipped()
    }

    private func iconBlob(_ color: Color, size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
    }
}
