import UIKit

/// Multi-touch surface that routes raw `UITouch` events straight to `KeyboardViewController`
/// with zero `UIControl` drag-exit cancellations, supporting true two-thumb rollover,
/// nearest-key Voronoi hit-testing, pull-down flicks, and smooth swipe typing.
final class KeyboardKeysSurface: UIView {
    var onTouchesBegan: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesMoved: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesEnded: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesCancelled: ((Set<UITouch>, UIEvent?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchesBegan?(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchesMoved?(touches, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchesEnded?(touches, event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchesCancelled?(touches, event)
    }
}

/// nativekey custom keyboard extension built for iOS 26/27 & iPadOS 26/27.
/// Uses a single-layer native Liquid Glass layout with:
/// - Zero blank top space (tight top bar hugging iOS 27's rounded sheet)
/// - Unified multi-touch engine (two-thumb rollover, Voronoi nearest-key hit-testing, zero-rebuild Shift)
/// - Built-in offline Swipe Typing with glowing trail ribbon
/// - Pull-down Key Flicks on BOTH iPhone & iPad for fast numbers/symbols
/// - Crisp key preview callout popup for ALL keys
final class KeyboardViewController: UIInputViewController, KeyboardTopBarDelegate, ClipboardDrawerDelegate, EmojiDrawerDelegate {
    private enum DrawerMode {
        case none
        case clipboard
        case emoji
    }

    private enum TouchMode {
        case pending
        case flick
        case swipe
        case cursorScrub
        case longPressPopup
        case backspaceRepeat
    }

    private final class TouchSession {
        let id: ObjectIdentifier
        var initialKey: KeyboardGlassKeyView
        var currentKey: KeyboardGlassKeyView
        let startPoint: CGPoint
        var lastPoint: CGPoint
        var points: [CGPoint]
        var mode: TouchMode = .pending
        var flickTriggered = false
        var lastScrubX: CGFloat
        var committed = false

        init(id: ObjectIdentifier, key: KeyboardGlassKeyView, point: CGPoint) {
            self.id = id
            self.initialKey = key
            self.currentKey = key
            self.startPoint = point
            self.lastPoint = point
            self.points = [point]
            self.lastScrubX = point.x
        }
    }

    // MARK: - State
    private var settings: KeyboardSettings = SharedStore.shared.loadSettings()
    private let clipboardStore = ClipboardStore()
    private let suggestionEngine = SuggestionEngine()
    private let historyTracker = TextHistoryTracker()

    private var currentPage: KeyboardPage = .letters
    private var shiftState: ShiftState = .shifted
    private var drawerMode: DrawerMode = .none
    private var clipboardStatusMessage: String?
    private var lastSpaceTapTime: Date = .distantPast
    private var lastShiftTapTime: Date = .distantPast
    private var currentSuggestions: [String] = ["I", "The", "I'm"]
    private var pendingAutocorrect: (original: String, corrected: String)?
    private var lastAutocorrect: (original: String, corrected: String, trailing: String)?
    private var lastSwipedWordRangeLength: Int = 0
    private var activeSessions: [ObjectIdentifier: TouchSession] = [:]

    // MARK: - Layout & Views
    private let sheetContainer = UIView()
    private var sheetGlassView: UIVisualEffectView?
    private let sheetRimLayer = CAShapeLayer()
    private let topBarView = KeyboardTopBarView()
    private let keysSurface = KeyboardKeysSurface()
    private let clipboardDrawer = ClipboardDrawerView()
    private let emojiDrawer = EmojiDrawerView()
    private let swipeTrailLayer = CAShapeLayer()

    private var heightConstraint: NSLayoutConstraint?
    private var sheetLeadingConstraint: NSLayoutConstraint?
    private var sheetTrailingConstraint: NSLayoutConstraint?
    private var sheetWidthConstraint: NSLayoutConstraint?
    private var floatingCenterXConstraint: NSLayoutConstraint?
    private var floatingDragHandle = UIView()
    private var floatingOffsetX: CGFloat = 0
    private var keyViews: [KeyboardGlassKeyView] = []
    private var keyCentersByChar: [Character: CGPoint] = [:]
    private var averageLetterKeyWidth: CGFloat = 34
    private var rowContainers: [UIView] = []

    // Key preview callout (shown for ALL keys!) & long-press alternates
    private let keyCalloutView = UIView()
    private let keyCalloutBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let keyCalloutLabel = UILabel()
    private let keyCalloutSubLabel = UILabel()
    private var alternatePopupView: UIView?
    private var longPressTimer: Timer?
    private var backspaceTimer: Timer?
    private var backspaceTicks = 0

    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let flickHapticGenerator = UIImpactFeedbackGenerator(style: .medium)

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .clear
        inputView?.backgroundColor = .clear
        inputView?.allowsSelfSizing = true
        impactGenerator.prepare()
        flickHapticGenerator.prepare()

        setupSheet()
        setupTopBar()
        setupKeysSurface()
        setupDrawers()
        setupCallout()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: KeyboardViewController, _) in
            self.applyTheme()
            self.refreshKeyColorsAndLabels()
            self.refreshTopBar()
        }

        applyHeightConstraint()
        applyTheme()
        rebuildKeys()
        updateAutoCapitalization(inPlace: true)
        refreshTopBar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let newSettings = SharedStore.shared.loadSettings()
        let needsRebuild = keyViews.isEmpty ||
            newSettings.showCommaAndPeriod != settings.showCommaAndPeriod ||
            newSettings.iPadFloatingMode != settings.iPadFloatingMode
        settings = newSettings
        clipboardStore.reload()
        clipboardStatusMessage = nil
        impactGenerator.prepare()
        applyHeightConstraint()
        applyTheme()
        if needsRebuild {
            rebuildKeys()
        } else {
            refreshKeyColorsAndLabels()
        }
        updateAutoCapitalization(inPlace: true)
        refreshSuggestions()
        refreshTopBar()

        if settings.autoCaptureClipboard && hasFullAccess {
            captureCurrentPasteboard(silent: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelLongPressTimer()
        stopBackspaceRepeat()
        hideCallout()
        dismissAlternatives()
        activeSessions.removeAll()
        swipeTrailLayer.path = nil
        swipeTrailLayer.opacity = 0
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        dismissAlternatives()
        swipeTrailLayer.path = nil
        if drawerMode == .none {
            clipboardStore.reload()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if isFloatingPadMode {
            let cornerRadius = CGFloat(settings.sheetCornerRadius)
            sheetContainer.layer.cornerRadius = cornerRadius
            sheetGlassView?.frame = sheetContainer.bounds
            let rimPath = UIBezierPath(roundedRect: sheetContainer.bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: cornerRadius)
            sheetRimLayer.path = rimPath.cgPath
            sheetRimLayer.frame = sheetContainer.bounds
        } else {
            sheetRimLayer.path = nil
        }

        layoutKeyFrames()
        swipeTrailLayer.frame = keysSurface.bounds
    }

    override func textWillChange(_ textInput: (any UITextInput)?) {
        super.textWillChange(textInput)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        updateAutoCapitalization(inPlace: true)
        refreshSuggestions()
        updateReturnKeyAppearance()
        refreshTopBar()
    }

    // MARK: - Setup
    private func setupSheet() {
        sheetContainer.translatesAutoresizingMaskIntoConstraints = false
        sheetContainer.backgroundColor = .clear
        view.addSubview(sheetContainer)

        let lead = sheetContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let trail = sheetContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        sheetLeadingConstraint = lead
        sheetTrailingConstraint = trail

        NSLayoutConstraint.activate([
            lead,
            trail,
            sheetContainer.topAnchor.constraint(equalTo: view.topAnchor),
            sheetContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchFloating(_:)))
        sheetContainer.addGestureRecognizer(pinch)

        sheetRimLayer.fillColor = UIColor.clear.cgColor
        sheetRimLayer.lineWidth = 0.85
        sheetContainer.layer.addSublayer(sheetRimLayer)

        floatingDragHandle.translatesAutoresizingMaskIntoConstraints = false
        floatingDragHandle.backgroundColor = UIColor.white.withAlphaComponent(0.32)
        floatingDragHandle.layer.cornerRadius = 2.5
        floatingDragHandle.isHidden = true
        let handlePan = UIPanGestureRecognizer(target: self, action: #selector(handleFloatingDrag(_:)))
        floatingDragHandle.addGestureRecognizer(handlePan)
        sheetContainer.addSubview(floatingDragHandle)
        NSLayoutConstraint.activate([
            floatingDragHandle.centerXAnchor.constraint(equalTo: sheetContainer.centerXAnchor),
            floatingDragHandle.bottomAnchor.constraint(equalTo: sheetContainer.bottomAnchor, constant: -4),
            floatingDragHandle.widthAnchor.constraint(equalToConstant: 44),
            floatingDragHandle.heightAnchor.constraint(equalToConstant: 5)
        ])
    }

    private func setupTopBar() {
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.delegate = self
        topBarView.onToggleFloating = { [weak self] in
            guard let self, self.isRegularPad else { return }
            self.settings.iPadFloatingMode.toggle()
            SharedStore.shared.saveSettings(self.settings)
            self.applySheetGeometry()
            self.rebuildKeys()
            self.refreshSuggestions()
            self.refreshTopBar()
        }
        sheetContainer.addSubview(topBarView)

        // Tight top anchor eliminates the blank strip above the prediction bar on iOS 27!
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: sheetContainer.topAnchor, constant: 2),
            topBarView.leadingAnchor.constraint(equalTo: sheetContainer.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: sheetContainer.trailingAnchor),
            topBarView.heightAnchor.constraint(equalToConstant: 40)
        ])
    }

    private func setupKeysSurface() {
        keysSurface.translatesAutoresizingMaskIntoConstraints = false
        sheetContainer.addSubview(keysSurface)

        keysSurface.onTouchesBegan = { [weak self] touches, event in self?.surfaceTouchesBegan(touches, with: event) }
        keysSurface.onTouchesMoved = { [weak self] touches, event in self?.surfaceTouchesMoved(touches, with: event) }
        keysSurface.onTouchesEnded = { [weak self] touches, event in self?.surfaceTouchesEnded(touches, with: event) }
        keysSurface.onTouchesCancelled = { [weak self] touches, event in self?.surfaceTouchesCancelled(touches, with: event) }

        swipeTrailLayer.fillColor = UIColor.clear.cgColor
        swipeTrailLayer.lineCap = .round
        swipeTrailLayer.lineJoin = .round
        swipeTrailLayer.lineWidth = 4.5
        swipeTrailLayer.opacity = 0
        swipeTrailLayer.zPosition = 100
        keysSurface.layer.addSublayer(swipeTrailLayer)

        NSLayoutConstraint.activate([
            keysSurface.topAnchor.constraint(equalTo: topBarView.bottomAnchor, constant: 2),
            keysSurface.leadingAnchor.constraint(equalTo: sheetContainer.leadingAnchor),
            keysSurface.trailingAnchor.constraint(equalTo: sheetContainer.trailingAnchor),
            keysSurface.bottomAnchor.constraint(equalTo: sheetContainer.bottomAnchor, constant: -2)
        ])
    }

    private func setupDrawers() {
        clipboardDrawer.translatesAutoresizingMaskIntoConstraints = false
        clipboardDrawer.delegate = self
        clipboardDrawer.isHidden = true
        sheetContainer.addSubview(clipboardDrawer)

        emojiDrawer.translatesAutoresizingMaskIntoConstraints = false
        emojiDrawer.delegate = self
        emojiDrawer.isHidden = true
        sheetContainer.addSubview(emojiDrawer)

        NSLayoutConstraint.activate([
            clipboardDrawer.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            clipboardDrawer.leadingAnchor.constraint(equalTo: sheetContainer.leadingAnchor),
            clipboardDrawer.trailingAnchor.constraint(equalTo: sheetContainer.trailingAnchor),
            clipboardDrawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor),

            emojiDrawer.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            emojiDrawer.leadingAnchor.constraint(equalTo: sheetContainer.leadingAnchor),
            emojiDrawer.trailingAnchor.constraint(equalTo: sheetContainer.trailingAnchor),
            emojiDrawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor)
        ])
    }

    private func setupCallout() {
        keyCalloutView.isHidden = true
        keyCalloutView.isUserInteractionEnabled = false
        keyCalloutView.layer.cornerRadius = 15
        keyCalloutView.layer.cornerCurve = .continuous
        keyCalloutView.layer.shadowColor = UIColor.black.cgColor
        keyCalloutView.layer.shadowOpacity = 0.34
        keyCalloutView.layer.shadowOffset = CGSize(width: 0, height: 6)
        keyCalloutView.layer.shadowRadius = 12

        keyCalloutBlurView.layer.cornerRadius = 15
        keyCalloutBlurView.layer.cornerCurve = .continuous
        keyCalloutBlurView.clipsToBounds = true
        keyCalloutBlurView.isUserInteractionEnabled = false
        keyCalloutView.addSubview(keyCalloutBlurView)

        keyCalloutLabel.font = .systemFont(ofSize: 32, weight: .regular)
        keyCalloutLabel.textAlignment = .center
        keyCalloutBlurView.contentView.addSubview(keyCalloutLabel)

        keyCalloutSubLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        keyCalloutSubLabel.textAlignment = .center
        keyCalloutBlurView.contentView.addSubview(keyCalloutSubLabel)

        view.addSubview(keyCalloutView)
    }

    // MARK: - Sizing & Theme
    private var isRegularPad: Bool { traitCollection.userInterfaceIdiom == .pad }
    private var isFloatingPadMode: Bool { isRegularPad && settings.iPadFloatingMode }
    private var useFullPadLayout: Bool { isRegularPad && !settings.iPadFloatingMode }

    private var isDarkTheme: Bool {
        switch settings.appearance {
        case .dark: return true
        case .light: return false
        case .system: return traitCollection.userInterfaceStyle == .dark
        }
    }

    private func applySheetGeometry() {
        if isFloatingPadMode {
            sheetLeadingConstraint?.isActive = false
            sheetTrailingConstraint?.isActive = false
            if sheetWidthConstraint == nil {
                sheetWidthConstraint = sheetContainer.widthAnchor.constraint(equalToConstant: 332)
            }
            if floatingCenterXConstraint == nil {
                floatingCenterXConstraint = sheetContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: floatingOffsetX)
            }
            sheetWidthConstraint?.isActive = true
            floatingCenterXConstraint?.isActive = true
            sheetContainer.layer.cornerCurve = .continuous
            sheetContainer.layer.cornerRadius = CGFloat(settings.sheetCornerRadius)
            sheetContainer.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            sheetContainer.clipsToBounds = true
            floatingDragHandle.isHidden = false
            if sheetGlassView == nil {
                if #available(iOS 26.0, *) {
                    let effect = UIGlassEffect(style: .regular)
                    effect.isInteractive = false
                    let glassView = UIVisualEffectView(effect: effect)
                    glassView.isUserInteractionEnabled = false
                    sheetContainer.insertSubview(glassView, at: 0)
                    sheetGlassView = glassView
                }
            }
        } else {
            sheetWidthConstraint?.isActive = false
            floatingCenterXConstraint?.isActive = false
            sheetLeadingConstraint?.isActive = true
            sheetTrailingConstraint?.isActive = true
            sheetContainer.layer.cornerRadius = 0
            sheetContainer.clipsToBounds = false
            sheetGlassView?.removeFromSuperview()
            sheetGlassView = nil
            sheetRimLayer.path = nil
            sheetContainer.backgroundColor = .clear
            floatingDragHandle.isHidden = true
        }
        view.layoutIfNeeded()
    }

    private func applyHeightConstraint() {
        // Tight height matching real iOS 27 keyboard — kills the empty top headroom!
        let targetHeight: CGFloat = isRegularPad ? 276 : 254
        if let existing = heightConstraint {
            existing.constant = targetHeight
        } else {
            let constraint = view.heightAnchor.constraint(equalToConstant: targetHeight)
            constraint.priority = .init(999)
            constraint.isActive = true
            heightConstraint = constraint
        }
        applySheetGeometry()
    }

    private func applyTheme() {
        let dark = isDarkTheme
        if isFloatingPadMode {
            sheetContainer.backgroundColor = dark
                ? UIColor(red: 0.08, green: 0.09, blue: 0.08, alpha: 0.62)
                : UIColor(white: 0.90, alpha: 0.56)
            sheetRimLayer.strokeColor = dark
                ? UIColor.white.withAlphaComponent(0.18).cgColor
                : UIColor.white.withAlphaComponent(0.75).cgColor
            if #available(iOS 26.0, *), let glassView = sheetGlassView {
                let effect = UIGlassEffect(style: .regular)
                effect.tintColor = dark ? UIColor(white: 0.08, alpha: 0.42) : UIColor(white: 0.94, alpha: 0.34)
                glassView.effect = effect
            }
        } else {
            sheetContainer.backgroundColor = .clear
            sheetRimLayer.strokeColor = UIColor.clear.cgColor
        }

        keyCalloutView.backgroundColor = .clear
        keyCalloutBlurView.effect = UIBlurEffect(style: dark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        keyCalloutBlurView.contentView.backgroundColor = dark
            ? UIColor(white: 0.30, alpha: 0.42)
            : UIColor.white.withAlphaComponent(0.70)
        keyCalloutLabel.textColor = dark ? .white : .label
        keyCalloutSubLabel.textColor = dark ? UIColor.white.withAlphaComponent(0.58) : .secondaryLabel
        swipeTrailLayer.strokeColor = dark
            ? UIColor.white.withAlphaComponent(0.65).cgColor
            : UIColor.systemBlue.withAlphaComponent(0.65).cgColor

        emojiDrawer.applyTheme(isDark: dark)
        if drawerMode == .clipboard {
            clipboardDrawer.update(
                items: clipboardStore.items,
                isDark: dark,
                hasFullAccess: hasFullAccess,
                statusMessage: clipboardStatusMessage
            )
        }
    }

    // MARK: - Key Construction & In-Place Updates
    private func returnKeyConfig() -> (label: String, image: String?) {
        let type = textDocumentProxy.returnKeyType ?? .default
        switch type {
        case .search, .google, .yahoo: return ("Search", "magnifyingglass")
        case .send: return ("Send", "arrow.up")
        case .done: return ("Done", "checkmark")
        case .go: return ("Go", "arrow.right")
        case .next: return ("Next", "arrow.forward")
        case .join: return ("Join", nil)
        case .route: return ("Route", nil)
        default: return ("Return", "return")
        }
    }

    private func currentRowsData() -> [[KeySpec]] {
        let ret = returnKeyConfig()
        if useFullPadLayout {
            return KeyboardLayoutData.iPadRows(
                for: currentPage,
                shiftState: shiftState,
                showCommaAndPeriod: settings.showCommaAndPeriod,
                returnLabel: ret.label,
                returnSystemImage: ret.image
            )
        }
        return KeyboardLayoutData.rows(
            for: currentPage,
            shiftState: shiftState,
            showCommaAndPeriod: settings.showCommaAndPeriod,
            returnLabel: ret.label,
            returnSystemImage: ret.image
        )
    }

    private func rebuildKeys() {
        activeSessions.removeAll()
        rowContainers.forEach { $0.removeFromSuperview() }
        rowContainers.removeAll()
        keyViews.removeAll()

        let rows = currentRowsData()
        for row in rows {
            let rowView = UIView()
            rowView.isUserInteractionEnabled = false
            rowView.backgroundColor = .clear
            keysSurface.insertSubview(rowView, at: 0)
            rowContainers.append(rowView)

            for spec in row {
                let keyView = KeyboardGlassKeyView(spec: spec)
                let isActiveShift = (spec.kind == .shift && shiftState != .lowercase)
                keyView.apply(
                    label: spec.label,
                    flickLabel: spec.flickLabel,
                    systemImage: spec.systemImage,
                    isDark: isDarkTheme,
                    isActiveModifier: isActiveShift,
                    usesNativeGlass: settings.useNativeGlassEffect
                )
                rowView.addSubview(keyView)
                keyViews.append(keyView)
            }
        }

        layoutKeyFrames()
    }

    private func refreshKeyColorsAndLabels() {
        for keyView in keyViews {
            keyView.apply(
                label: keyView.spec.label,
                flickLabel: keyView.spec.flickLabel,
                systemImage: keyView.spec.systemImage,
                isDark: isDarkTheme,
                isActiveModifier: keyView.spec.kind == .shift && shiftState != .lowercase,
                usesNativeGlass: settings.useNativeGlassEffect
            )
        }
    }

    /// Instant zero-allocation Shift / Auto-Cap update — never drops mid-typing taps!
    private func setShiftStateInPlace(_ newState: ShiftState) {
        guard shiftState != newState else { return }
        shiftState = newState
        guard currentPage == .letters else { return }
        for keyView in keyViews {
            keyView.updateForShiftState(shiftState, isDark: isDarkTheme)
        }
    }

    private func updateReturnKeyAppearance() {
        let ret = returnKeyConfig()
        guard let returnKey = keyViews.first(where: { $0.spec.kind == .returnKey }) else { return }
        returnKey.apply(
            label: ret.image == nil ? ret.label : "",
            systemImage: ret.image,
            isDark: isDarkTheme,
            isActiveModifier: false,
            usesNativeGlass: settings.useNativeGlassEffect
        )
    }

    private func layoutKeyFrames() {
        let bounds = keysSurface.bounds
        guard bounds.width > 10 && bounds.height > 10 else { return }
        let rowCount = rowContainers.count
        guard rowCount > 0 else { return }

        let sidePadding: CGFloat = useFullPadLayout ? 8.0 : 6.0
        let horizontalGap: CGFloat = useFullPadLayout ? 7.5 : 5.5
        let verticalGap: CGFloat = useFullPadLayout ? 8.5 : 9.5
        let usableWidth = bounds.width - sidePadding * 2
        let rowHeight = floor((bounds.height - verticalGap * CGFloat(rowCount - 1) - 4) / CGFloat(rowCount))
        let rowsData = currentRowsData()

        keyCentersByChar.removeAll(keepingCapacity: true)
        var letterWidthSum: CGFloat = 0
        var letterCount: CGFloat = 0

        for (rowIdx, rowView) in rowContainers.enumerated() where rowIdx < rowsData.count {
            let y = 2 + CGFloat(rowIdx) * (rowHeight + verticalGap)
            rowView.frame = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)

            let specs = rowsData[rowIdx]
            let subviews = rowView.subviews.compactMap { $0 as? KeyboardGlassKeyView }
            guard subviews.count == specs.count else { continue }

            let rowLeadingInset: CGFloat
            let rowTrailingInset: CGFloat
            if useFullPadLayout {
                rowLeadingInset = (currentPage == .letters && rowIdx == 1) ? sidePadding + 28 : sidePadding
                rowTrailingInset = sidePadding
            } else if currentPage == .letters && rowIdx == 1 {
                let inset = sidePadding + (usableWidth / 10.0) * 0.48
                rowLeadingInset = inset
                rowTrailingInset = inset
            } else {
                rowLeadingInset = sidePadding
                rowTrailingInset = sidePadding
            }

            let rowAvailableWidth = bounds.width - rowLeadingInset - rowTrailingInset
            let totalGaps = horizontalGap * CGFloat(max(0, specs.count - 1))
            let totalWeight = specs.reduce(0.0) { $0 + $1.widthWeight }
            let unitWidth = (rowAvailableWidth - totalGaps) / CGFloat(totalWeight)

            var x = rowLeadingInset
            for (idx, keyView) in subviews.enumerated() {
                let width = unitWidth * CGFloat(specs[idx].widthWeight)
                keyView.frame = CGRect(x: x, y: 0, width: width, height: rowHeight)
                x += width + horizontalGap

                if case .character(let ch) = keyView.spec.kind, ch.count == 1, let c = ch.lowercased().first {
                    let center = keyView.convert(CGPoint(x: width / 2, y: rowHeight / 2), to: keysSurface)
                    keyCentersByChar[c] = center
                    letterWidthSum += width
                    letterCount += 1
                }
            }
        }

        if letterCount > 0 {
            averageLetterKeyWidth = letterWidthSum / letterCount
        }
    }

    // MARK: - Nearest-Key Voronoi Hit Testing
    private func nearestKey(to point: CGPoint) -> KeyboardGlassKeyView? {
        guard !keyViews.isEmpty else { return nil }
        // First check exact hit for zero overhead.
        for keyView in keyViews {
            let rect = keyView.convert(keyView.bounds, to: keysSurface)
            if rect.contains(point) { return keyView }
        }
        // Fallback: closest key center (eliminates dead gaps between keys completely!).
        var best: KeyboardGlassKeyView?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for keyView in keyViews {
            let rect = keyView.convert(keyView.bounds, to: keysSurface)
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            let dist = dx * dx + dy * dy
            if dist < bestDist {
                bestDist = dist
                best = keyView
            }
        }
        return best
    }

    // MARK: - Unified Multi-Touch Responder
    private func surfaceTouchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        dismissAlternatives()

        for touch in touches {
            let point = touch.location(in: keysSurface)
            guard let key = nearestKey(to: point) else { continue }

            // True two-thumb rollover: if another finger is still pending on a character key,
            // immediately commit it BEFORE pressing the new key so typing order is always exact!
            for existing in activeSessions.values where existing.mode == .pending && !existing.committed {
                if case .character = existing.initialKey.spec.kind {
                    commitTap(for: existing)
                    existing.committed = true
                    existing.currentKey.setPressed(false)
                }
            }

            let session = TouchSession(id: ObjectIdentifier(touch), key: key, point: point)
            activeSessions[session.id] = session
            key.setPressed(true)

            if settings.enableHaptics {
                impactGenerator.impactOccurred(intensity: 0.50)
            }

            switch key.spec.kind {
            case .backspace:
                session.mode = .backspaceRepeat
                performBackspace()
                startBackspaceRepeat()

            case .character, .comma, .period:
                showCallout(for: key, showFlickHint: key.spec.flickLabel)
                scheduleLongPress(for: session)

            case .space:
                // Ready for tap OR horizontal cursor scrubbing.
                break

            case .shift, .modeSwitch, .returnKey, .dismiss:
                showCallout(for: key, showFlickHint: nil)
            }
        }
    }

    private func surfaceTouchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = activeSessions[id] else { continue }
            let point = touch.location(in: keysSurface)
            session.lastPoint = point

            let dx = point.x - session.startPoint.x
            let dy = point.y - session.startPoint.y
            let totalDist = hypot(dx, dy)

            // Spacebar trackpad cursor scrubbing.
            if session.initialKey.spec.kind == .space && (abs(dx) > 12 || session.mode == .cursorScrub) {
                session.mode = .cursorScrub
                hideCallout()
                let step: CGFloat = 10.5
                let delta = point.x - session.lastScrubX
                if abs(delta) >= step {
                    let offset = Int(delta / step)
                    textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
                    session.lastScrubX += CGFloat(offset) * step
                    if settings.enableHaptics {
                        impactGenerator.impactOccurred(intensity: 0.30)
                    }
                }
                continue
            }

            // Skip movement logic while repeating backspace or picking long-press popup.
            if session.mode == .backspaceRepeat || session.mode == .longPressPopup {
                continue
            }

            // Check DOWN-FLICK for quick numbers/symbols (works on BOTH iPhone & iPad!).
            if session.mode == .pending || session.mode == .flick {
                if let _ = session.initialKey.spec.flickLabel,
                   dy > 10 && dy > abs(dx) * 1.1 {
                    session.mode = .flick
                    cancelLongPressTimer()
                    hideCallout()
                    let progress = max(0, min(1, dy / 24.0))
                    session.initialKey.setFlickProgress(progress)
                    if dy > 18 && !session.flickTriggered {
                        session.flickTriggered = true
                        if settings.enableHaptics {
                            flickHapticGenerator.impactOccurred(intensity: 0.65)
                        }
                    }
                    continue
                }
            }

            // Check SWIPE TYPING (letters page only, moving sideways across keys!).
            if currentPage == .letters,
               case .character = session.initialKey.spec.kind,
               (session.mode == .swipe || (session.mode == .pending && totalDist > 24 && abs(dx) >= dy * 0.7)) {
                if session.mode != .swipe {
                    session.mode = .swipe
                    cancelLongPressTimer()
                    hideCallout()
                    session.initialKey.setPressed(false)
                }
                session.points.append(point)
                renderSwipeTrail(points: session.points)
                continue
            }

            // Small slide while still tapping — follow nearest key for preview accuracy.
            if session.mode == .pending, totalDist < 24, let hovered = nearestKey(to: point), hovered !== session.currentKey {
                if case .character = hovered.spec.kind {
                    session.currentKey.setPressed(false)
                    session.currentKey = hovered
                    hovered.setPressed(true)
                    showCallout(for: hovered, showFlickHint: hovered.spec.flickLabel)
                }
            }
        }
    }

    private func surfaceTouchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPressTimer()
        hideCallout()

        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = activeSessions.removeValue(forKey: id) else { continue }
            session.currentKey.setPressed(false)
            session.initialKey.setPressed(false)
            session.initialKey.setFlickProgress(0)

            if session.committed { continue }

            switch session.mode {
            case .backspaceRepeat:
                stopBackspaceRepeat()

            case .cursorScrub, .longPressPopup:
                break

            case .flick:
                if session.flickTriggered, let flickGlyph = session.initialKey.spec.flickLabel {
                    insertText(flickGlyph)
                    lastSwipedWordRangeLength = 0
                } else {
                    commitTap(for: session)
                }

            case .swipe:
                session.points.append(touch.location(in: keysSurface))
                fadeOutSwipeTrail()
                finishSwipeGesture(points: session.points)

            case .pending:
                commitTap(for: session)
            }
        }

        if activeSessions.isEmpty {
            stopBackspaceRepeat()
        }
        refreshSuggestions()
        refreshTopBar()
    }

    private func surfaceTouchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPressTimer()
        hideCallout()
        stopBackspaceRepeat()
        fadeOutSwipeTrail()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if let session = activeSessions.removeValue(forKey: id) {
                session.currentKey.setPressed(false)
                session.initialKey.setPressed(false)
                session.initialKey.setFlickProgress(0)
            }
        }
    }

    private func commitTap(for session: TouchSession) {
        let key = session.currentKey
        lastSwipedWordRangeLength = 0
        switch key.spec.kind {
        case .character(let text):
            lastAutocorrect = nil
            insertText(text)
            if shiftState == .shifted {
                setShiftStateInPlace(.lowercase)
            }

        case .comma:
            if !applyPendingAutocorrect(trailing: ",") {
                lastAutocorrect = nil
                insertText(",")
            }

        case .period:
            if !applyPendingAutocorrect(trailing: ".") {
                lastAutocorrect = nil
                insertText(".")
            }
            if settings.autoCapitalize && currentPage == .letters && shiftState == .lowercase {
                setShiftStateInPlace(.shifted)
            }

        case .space:
            handleSpaceTap()

        case .returnKey:
            if !applyPendingAutocorrect(trailing: "\n") {
                lastAutocorrect = nil
                insertText("\n")
            }
            updateAutoCapitalization(inPlace: true)

        case .shift:
            let now = Date()
            if now.timeIntervalSince(lastShiftTapTime) < 0.34 {
                setShiftStateInPlace(shiftState == .capsLocked ? .lowercase : .capsLocked)
            } else {
                setShiftStateInPlace(shiftState == .lowercase ? .shifted : .lowercase)
            }
            lastShiftTapTime = now

        case .backspace:
            break

        case .dismiss:
            dismissKeyboard()

        case .modeSwitch(let target, _):
            currentPage = target
            rebuildKeys()
        }
    }

    /// Replaces the currently typed word with `pendingAutocorrect.corrected` and appends `trailing`.
    /// Returns `true` if a correction was applied so Backspace can revert it in one tap!
    private func applyPendingAutocorrect(trailing: String) -> Bool {
        guard settings.enableAutocorrect,
              let pending = pendingAutocorrect,
              let before = textDocumentProxy.documentContextBeforeInput else {
            return false
        }
        let currentWord = SuggestionEngine.extractCurrentWord(from: before)
        guard currentWord == pending.original, currentWord != pending.corrected else {
            return false
        }
        for _ in 0..<currentWord.count {
            textDocumentProxy.deleteBackward()
        }
        let replacement = pending.corrected + trailing
        insertText(replacement)
        lastAutocorrect = (original: pending.original, corrected: pending.corrected, trailing: trailing)
        pendingAutocorrect = nil
        return true
    }

    // MARK: - Swipe Typing Trail & Decoding
    private func renderSwipeTrail(points: [CGPoint]) {
        guard points.count >= 2 else { return }
        let path = UIBezierPath()
        path.move(to: points[0])
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            path.addQuadCurve(to: mid, controlPoint: points[i - 1])
        }
        path.addLine(to: points.last!)
        swipeTrailLayer.path = path.cgPath
        swipeTrailLayer.opacity = 1.0
    }

    private func fadeOutSwipeTrail() {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.swipeTrailLayer.path = nil
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = swipeTrailLayer.opacity
        fade.toValue = 0.0
        fade.duration = 0.18
        swipeTrailLayer.add(fade, forKey: "fadeTrail")
        swipeTrailLayer.opacity = 0
        CATransaction.commit()
    }

    private func finishSwipeGesture(points: [CGPoint]) {
        let maxCount = useFullPadLayout ? 5 : 3
        let candidates = SwipeTypingEngine.shared.decode(
            path: points,
            keyCenters: keyCentersByChar,
            keyWidth: averageLetterKeyWidth,
            maxResults: maxCount
        )
        guard let best = candidates.first else { return }

        var word = best
        if shiftState == .capsLocked {
            word = word.uppercased()
        } else if shiftState == .shifted {
            word = word.prefix(1).uppercased() + word.dropFirst()
        }

        // Insert leading space automatically when continuing after a word.
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let needsSpace = !before.isEmpty && !before.hasSuffix(" ") && !before.hasSuffix("\n")
        let insertion = (needsSpace ? " " : "") + word
        insertText(insertion)
        lastSwipedWordRangeLength = word.count
        currentSuggestions = candidates

        if shiftState == .shifted {
            setShiftStateInPlace(.lowercase)
        }
        refreshTopBar()
    }

    // MARK: - Text Actions
    private func insertText(_ text: String) {
        textDocumentProxy.insertText(text)
        historyTracker.recordInsert(text)
    }

    private func handleSpaceTap() {
        let now = Date()
        if settings.doubleSpacePeriod,
           now.timeIntervalSince(lastSpaceTapTime) < 0.32,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           !before.hasSuffix(". "),
           !before.hasSuffix("  ") {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            historyTracker.recordInsert(".")
            lastSpaceTapTime = .distantPast
            if settings.autoCapitalize && currentPage == .letters {
                setShiftStateInPlace(.shifted)
            }
            return
        }

        if applyPendingAutocorrect(trailing: " ") {
            lastSpaceTapTime = now
            updateAutoCapitalization(inPlace: true)
            return
        }

        lastAutocorrect = nil
        insertText(" ")
        lastSpaceTapTime = now
        updateAutoCapitalization(inPlace: true)
    }

    private func performBackspace() {
        // iOS-style one-tap Backspace undo right after an autocorrection!
        if let auto = lastAutocorrect,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(auto.corrected + auto.trailing) {
            for _ in 0..<(auto.corrected.count + auto.trailing.count) {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(auto.original)
            AutocorrectEngine.shared.ignoreForSession(auto.original)
            lastAutocorrect = nil
            pendingAutocorrect = nil
            lastSwipedWordRangeLength = 0
            updateAutoCapitalization(inPlace: true)
            refreshSuggestions()
            refreshTopBar()
            return
        }

        lastAutocorrect = nil
        if let before = textDocumentProxy.documentContextBeforeInput, let last = before.last {
            historyTracker.recordDelete(String(last))
        }
        textDocumentProxy.deleteBackward()
        lastSwipedWordRangeLength = 0
        updateAutoCapitalization(inPlace: true)
        refreshSuggestions()
        refreshTopBar()
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        backspaceTicks = 0
        backspaceTimer = Timer.scheduledTimer(withTimeInterval: 0.36, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.backspaceTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.backspaceTicks += 1
                        self.performBackspace()
                        if self.backspaceTicks > 16 {
                            self.performBackspace()
                        }
                    }
                }
            }
        }
    }

    private func stopBackspaceRepeat() {
        backspaceTimer?.invalidate()
        backspaceTimer = nil
    }

    private func updateAutoCapitalization(inPlace: Bool) {
        guard settings.autoCapitalize, currentPage == .letters, shiftState != .capsLocked else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || before.hasSuffix("\n") || before.hasSuffix(". ") || before.hasSuffix("! ") || before.hasSuffix("? ") {
            if inPlace {
                setShiftStateInPlace(.shifted)
            } else {
                shiftState = .shifted
            }
        }
    }

    private func refreshSuggestions() {
        if lastSwipedWordRangeLength > 0 && !currentSuggestions.isEmpty {
            pendingAutocorrect = nil
            return
        }
        let count = useFullPadLayout ? 5 : 3
        let before = textDocumentProxy.documentContextBeforeInput
        var suggestions = suggestionEngine.suggestions(for: before, maxCount: count)
        pendingAutocorrect = nil

        if settings.enableAutocorrect,
           let before,
           !before.isEmpty,
           !before.hasSuffix(" "),
           !before.hasSuffix("\n") {
            let currentWord = SuggestionEngine.extractCurrentWord(from: before)
            if let fix = AutocorrectEngine.shared.correction(for: currentWord) {
                pendingAutocorrect = (original: currentWord, corrected: fix)
                let quotedLiteral = "“\(currentWord)”"
                var rebuilt: [String] = [quotedLiteral, fix]
                for item in suggestions where item.caseInsensitiveCompare(fix) != .orderedSame && item.caseInsensitiveCompare(currentWord) != .orderedSame {
                    rebuilt.append(item)
                    if rebuilt.count >= count { break }
                }
                while rebuilt.count < count {
                    rebuilt.append("")
                }
                suggestions = Array(rebuilt.prefix(count))
            }
        }
        currentSuggestions = suggestions
    }

    private func refreshTopBar() {
        topBarView.update(
            mode: settings.topBarMode,
            leftActions: settings.leftPinnedActions,
            rightActions: settings.rightPinnedActions,
            suggestions: currentSuggestions,
            highlightedSuggestionIndex: pendingAutocorrect != nil ? 1 : nil,
            maxSuggestions: useFullPadLayout ? 5 : 3,
            showFloatToggle: isRegularPad,
            isFloating: isFloatingPadMode,
            isDark: isDarkTheme,
            clipboardCount: clipboardStore.items.count,
            canUndo: historyTracker.canUndo,
            canRedo: historyTracker.canRedo,
            isClipboardActive: drawerMode == .clipboard,
            isEmojiActive: drawerMode == .emoji
        )
    }

    // MARK: - Key Preview Callout (ALL keys!) & Long-Press Alternatives
    private func showCallout(for keyView: KeyboardGlassKeyView, showFlickHint: String?) {
        guard settings.enableKeyPopups else { return }
        let text: String
        switch keyView.spec.kind {
        case .character(let ch): text = ch
        case .comma: text = ","
        case .period: text = "."
        case .modeSwitch(_, let label): text = label
        case .shift: text = "⇧"
        case .backspace: text = "⌫"
        case .space: text = "␣"
        case .returnKey: text = "↵"
        case .dismiss: text = "⌄"
        }

        let rect = keyView.convert(keyView.bounds, to: view)
        // Wide, tall, soft-rounded bubble matching Screenshot 2 — ALWAYS clamped cleanly
        // inside y >= 2 so iOS's extension host window never slices the top edge off!
        let calloutWidth = max(52, min(72, rect.width * 1.48))
        let desiredHeight: CGFloat = 62
        let spaceAbove = rect.minY - 6
        let calloutHeight = min(desiredHeight, max(44, spaceAbove))
        let rawY = rect.minY - calloutHeight - 5
        let clampedY = max(2, rawY)
        let clampedX = max(4, min(view.bounds.width - calloutWidth - 4, rect.midX - calloutWidth / 2))

        keyCalloutView.frame = CGRect(x: clampedX, y: clampedY, width: calloutWidth, height: calloutHeight)
        keyCalloutBlurView.frame = keyCalloutView.bounds
        let cornerR: CGFloat = min(16, calloutHeight * 0.28)
        keyCalloutView.layer.cornerRadius = cornerR
        keyCalloutBlurView.layer.cornerRadius = cornerR

        if let hint = showFlickHint, calloutHeight >= 46 {
            keyCalloutLabel.frame = CGRect(x: 0, y: 2, width: calloutWidth, height: calloutHeight - 15)
            keyCalloutSubLabel.frame = CGRect(x: 0, y: calloutHeight - 16, width: calloutWidth, height: 13)
            keyCalloutSubLabel.text = "↓ \(hint)"
            keyCalloutSubLabel.isHidden = false
        } else {
            keyCalloutLabel.frame = keyCalloutBlurView.bounds
            keyCalloutSubLabel.isHidden = true
        }
        keyCalloutLabel.font = .systemFont(ofSize: calloutHeight < 50 ? 28 : 32, weight: .regular)
        keyCalloutLabel.text = text
        keyCalloutView.isHidden = false
    }

    private func hideCallout() {
        keyCalloutView.isHidden = true
    }

    private func scheduleLongPress(for session: TouchSession) {
        cancelLongPressTimer()
        guard !session.initialKey.spec.alternatives.isEmpty else { return }
        let sessionID = session.id
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, let live = self.activeSessions[sessionID], live.mode == .pending else { return }
                live.mode = .longPressPopup
                self.presentAlternatives(for: live.initialKey)
            }
        }
    }

    private func cancelLongPressTimer() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func presentAlternatives(for keyView: KeyboardGlassKeyView) {
        dismissAlternatives()
        hideCallout()

        let alts = keyView.spec.alternatives
        let itemWidth: CGFloat = alts.contains(where: { $0.count > 2 }) ? 52 : 36
        let stripWidth = CGFloat(alts.count) * itemWidth + 12
        let stripHeight: CGFloat = 44
        let keyRect = keyView.convert(keyView.bounds, to: view)

        let popup = UIView(frame: CGRect(
            x: max(6, min(view.bounds.width - stripWidth - 6, keyRect.midX - stripWidth / 2)),
            y: max(4, keyRect.minY - stripHeight - 8),
            width: stripWidth,
            height: stripHeight
        ))
        popup.backgroundColor = isDarkTheme ? UIColor(white: 0.24, alpha: 0.96) : UIColor.white.withAlphaComponent(0.98)
        popup.layer.cornerRadius = 12
        popup.layer.cornerCurve = .continuous
        popup.layer.shadowColor = UIColor.black.cgColor
        popup.layer.shadowOpacity = 0.28
        popup.layer.shadowOffset = CGSize(width: 0, height: 6)
        popup.layer.shadowRadius = 12

        let stack = UIStackView(frame: popup.bounds.insetBy(dx: 6, dy: 4))
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2

        for alt in alts {
            let button = UIButton(type: .system)
            button.setTitle(alt, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: alt.count > 2 ? 13 : 19, weight: .medium)
            button.setTitleColor(isDarkTheme ? .white : .label, for: .normal)
            button.addAction(UIAction { [weak self] _ in
                self?.insertText(alt)
                self?.dismissAlternatives()
                self?.refreshSuggestions()
                self?.refreshTopBar()
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }

        popup.addSubview(stack)
        view.addSubview(popup)
        alternatePopupView = popup
    }

    private func dismissAlternatives() {
        alternatePopupView?.removeFromSuperview()
        alternatePopupView = nil
    }

    // MARK: - iPad Floating Gestures
    @objc private func handlePinchFloating(_ gesture: UIPinchGestureRecognizer) {
        guard isRegularPad, gesture.state == .ended else { return }
        if gesture.scale < 0.82 && !settings.iPadFloatingMode {
            settings.iPadFloatingMode = true
            SharedStore.shared.saveSettings(settings)
            applySheetGeometry()
            rebuildKeys()
            refreshSuggestions()
            refreshTopBar()
        } else if gesture.scale > 1.18 && settings.iPadFloatingMode {
            settings.iPadFloatingMode = false
            SharedStore.shared.saveSettings(settings)
            applySheetGeometry()
            rebuildKeys()
            refreshSuggestions()
            refreshTopBar()
        }
    }

    @objc private func handleFloatingDrag(_ gesture: UIPanGestureRecognizer) {
        guard isFloatingPadMode else { return }
        let translation = gesture.translation(in: view)
        let maxOffset = max(0, (view.bounds.width - 332) / 2 - 12)
        switch gesture.state {
        case .changed:
            let next = max(-maxOffset, min(maxOffset, floatingOffsetX + translation.x))
            floatingCenterXConstraint?.constant = next
        case .ended, .cancelled:
            floatingOffsetX = floatingCenterXConstraint?.constant ?? 0
        default:
            break
        }
    }

    // MARK: - Drawers
    private func toggleDrawer(_ mode: DrawerMode) {
        dismissAlternatives()
        drawerMode = (drawerMode == mode) ? .none : mode
        keysSurface.isHidden = (drawerMode != .none)
        clipboardDrawer.isHidden = (drawerMode != .clipboard)
        emojiDrawer.isHidden = (drawerMode != .emoji)

        if drawerMode == .clipboard {
            clipboardStore.reload()
            clipboardDrawer.update(
                items: clipboardStore.items,
                isDark: isDarkTheme,
                hasFullAccess: hasFullAccess,
                statusMessage: clipboardStatusMessage
            )
        } else if drawerMode == .emoji {
            emojiDrawer.applyTheme(isDark: isDarkTheme)
        }
        refreshTopBar()
    }

    private func captureCurrentPasteboard(silent: Bool) {
        guard hasFullAccess else {
            if !silent {
                clipboardStatusMessage = "Enable Allow Full Access in Settings → General → Keyboard → Keyboards → nativekey."
                clipboardDrawer.update(
                    items: clipboardStore.items,
                    isDark: isDarkTheme,
                    hasFullAccess: false,
                    statusMessage: clipboardStatusMessage
                )
            }
            return
        }

        if let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clipboardStore.add(text, sourceNote: "Clipboard")
            clipboardStatusMessage = silent ? nil : "Saved current clipboard locally."
        } else if !silent {
            clipboardStatusMessage = "Clipboard is empty or contains non-text content."
        }

        if drawerMode == .clipboard {
            clipboardDrawer.update(
                items: clipboardStore.items,
                isDark: isDarkTheme,
                hasFullAccess: hasFullAccess,
                statusMessage: clipboardStatusMessage
            )
        }
    }

    // MARK: - KeyboardTopBarDelegate
    func topBarDidTapSuggestion(_ suggestion: String) {
        dismissAlternatives()

        // Tapping the quoted literal word ("teh") keeps it verbatim and skips autocorrect for this session!
        if suggestion.hasPrefix("“") && suggestion.hasSuffix("”") {
            let literal = String(suggestion.dropFirst().dropLast())
            AutocorrectEngine.shared.ignoreForSession(literal)
            pendingAutocorrect = nil
            lastAutocorrect = nil
            insertText(" ")
            refreshSuggestions()
            refreshTopBar()
            return
        }

        if lastSwipedWordRangeLength > 0 {
            for _ in 0..<lastSwipedWordRangeLength {
                textDocumentProxy.deleteBackward()
            }
            insertText(suggestion + " ")
            lastSwipedWordRangeLength = 0
        } else {
            if let before = textDocumentProxy.documentContextBeforeInput,
               !before.isEmpty,
               !before.hasSuffix(" "),
               !before.hasSuffix("\n") {
                let currentWord = SuggestionEngine.extractCurrentWord(from: before)
                for _ in 0..<currentWord.count {
                    textDocumentProxy.deleteBackward()
                }
            }
            insertText(suggestion + " ")
        }
        pendingAutocorrect = nil
        lastAutocorrect = nil
        refreshSuggestions()
        refreshTopBar()
    }

    func topBarDidTapAction(_ action: TopBarAction) {
        dismissAlternatives()
        if settings.enableHaptics {
            impactGenerator.impactOccurred(intensity: 0.45)
        }

        switch action {
        case .clipboard:
            toggleDrawer(.clipboard)
        case .undo:
            guard let op = historyTracker.popUndo() else { return }
            switch op {
            case .inserted(let inserted):
                for _ in 0..<inserted.count { textDocumentProxy.deleteBackward() }
            case .deleted(let deleted):
                textDocumentProxy.insertText(deleted)
            }
            refreshSuggestions()
            refreshTopBar()
        case .redo:
            guard let op = historyTracker.popRedo() else { return }
            switch op {
            case .inserted(let inserted):
                textDocumentProxy.insertText(inserted)
            case .deleted(let deleted):
                for _ in 0..<deleted.count { textDocumentProxy.deleteBackward() }
            }
            refreshSuggestions()
            refreshTopBar()
        case .paste:
            guard hasFullAccess else {
                drawerMode = .none
                toggleDrawer(.clipboard)
                return
            }
            if let text = UIPasteboard.general.string, !text.isEmpty {
                clipboardStore.add(text, sourceNote: "Pasted")
                insertText(text)
                refreshSuggestions()
                refreshTopBar()
            }
        case .copy:
            guard hasFullAccess else {
                drawerMode = .none
                toggleDrawer(.clipboard)
                return
            }
            if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
                UIPasteboard.general.string = selected
                clipboardStore.add(selected, sourceNote: "Copied")
                clipboardStatusMessage = "Copied selection to clipboard history."
            } else if let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty {
                let word = SuggestionEngine.extractCurrentWord(from: before)
                if !word.isEmpty {
                    UIPasteboard.general.string = word
                    clipboardStore.add(word, sourceNote: "Copied")
                    clipboardStatusMessage = "Copied “\(word)” to clipboard history."
                }
            }
        case .selectAll:
            if let before = textDocumentProxy.documentContextBeforeInput {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -before.count)
            }
        case .cursorLeft:
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
        case .cursorRight:
            textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
        case .emoji:
            toggleDrawer(.emoji)
        case .predictions:
            settings.topBarMode = settings.topBarMode == .predictions ? .hybrid : .predictions
            SharedStore.shared.saveSettings(settings)
            refreshTopBar()
        case .dismiss:
            dismissKeyboard()
        }
    }

    // MARK: - ClipboardDrawerDelegate
    func clipboardDrawerDidSelect(text: String) {
        insertText(text)
        toggleDrawer(.clipboard)
        refreshSuggestions()
        refreshTopBar()
    }

    func clipboardDrawerDidRequestCapturePasteboard() {
        captureCurrentPasteboard(silent: false)
    }

    func clipboardDrawerDidTogglePin(_ item: ClipboardItem) {
        clipboardStore.togglePin(item)
        clipboardDrawer.update(items: clipboardStore.items, isDark: isDarkTheme, hasFullAccess: hasFullAccess, statusMessage: nil)
    }

    func clipboardDrawerDidDelete(_ item: ClipboardItem) {
        clipboardStore.delete(item)
        clipboardDrawer.update(items: clipboardStore.items, isDark: isDarkTheme, hasFullAccess: hasFullAccess, statusMessage: nil)
    }

    func clipboardDrawerDidRequestClearUnpinned() {
        clipboardStore.clearUnpinned()
        clipboardDrawer.update(items: clipboardStore.items, isDark: isDarkTheme, hasFullAccess: hasFullAccess, statusMessage: "Cleared unpinned clips.")
    }

    func clipboardDrawerDidClose() {
        toggleDrawer(.clipboard)
    }

    // MARK: - EmojiDrawerDelegate
    func emojiDrawerDidSelect(_ emoji: String) {
        insertText(emoji)
    }

    func emojiDrawerDidTapBackspace() {
        performBackspace()
    }

    func emojiDrawerDidClose() {
        toggleDrawer(.emoji)
    }
}
