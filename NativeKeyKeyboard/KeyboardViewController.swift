import UIKit
import UniformTypeIdentifiers

/// Multi-touch surface that routes raw `UITouch` events straight to `KeyboardViewController`
/// with zero `UIControl` drag-exit cancellations, supporting true two-thumb rollover,
/// nearest-key Voronoi hit-testing, pull-down flicks, and smooth swipe typing.
final class KeyboardKeysSurface: UIView {
    var onTouchesBegan: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesMoved: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesEnded: ((Set<UITouch>, UIEvent?) -> Void)?
    var onTouchesCancelled: ((Set<UITouch>, UIEvent?) -> Void)?
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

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
final class KeyboardViewController: UIInputViewController, KeyboardTopBarDelegate, ClipboardDrawerDelegate, EmojiDrawerDelegate, SettingsDrawerDelegate {
    private enum DrawerMode {
        case none
        case clipboard
        case emoji
        case settings
    }

    private enum TouchMode {
        case pending
        case flick
        case swipe
        case cursorScrub
        case longPressPopup
        case backspaceRepeat
        case backspaceScrub
    }

    private struct BackspaceScrubState {
        let documentID: UUID?
        let beforeText: String
        let stops: [Int]
        let row: UIView
        var selectedStopIndex: Int = 0
        var selectedDeleteCount: Int {
            guard selectedStopIndex >= 0 && selectedStopIndex < stops.count else { return 0 }
            return stops[selectedStopIndex]
        }
    }

    private final class TouchSession {
        let id: ObjectIdentifier
        var initialKey: KeyboardGlassKeyView
        var currentKey: KeyboardGlassKeyView
        let startPoint: CGPoint
        let startTime: CFTimeInterval
        let document: UUID?
        var lastPoint: CGPoint
        var points: [CGPoint]
        var mode: TouchMode = .pending
        var flickTriggered = false
        var backspaceRepeatFired = false
        var lastScrubX: CGFloat
        var committed = false

        init(id: ObjectIdentifier, key: KeyboardGlassKeyView, point: CGPoint, document: UUID?) {
            self.id = id
            self.document = document
            self.initialKey = key
            self.currentKey = key
            self.startPoint = point
            self.startTime = CACurrentMediaTime()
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
    private var shiftState: ShiftState = .lowercase
    private var showingPredictions = false
    private var drawerMode: DrawerMode = .none
    private var clipboardStatusMessage: String?
    private var lastSpaceTapTime: Date = .distantPast
    private var lastShiftTapTime: Date = .distantPast
    /// The user chose the Shift state, so a late text callback from the host must not undo it.
    private var isShiftManual = false
    private var currentSuggestions: [String] = ["I", "The", "I'm"]
    private var autocorrectEngine: AutocorrectEngine?
    private var typedWordDocument: UUID?
    private var pendingAutocorrect: (original: String, corrected: String)?
    private var lastAutocorrect: (original: String, corrected: String, trailing: String)?
    // Keep only in-memory fingerprints of the host's visible context.
    private struct EditContext: Equatable {
        let document: UUID
        let before: Int
        let after: Int?
    }

    private var historyContext: EditContext?
    private var suggestionContext: EditContext?
    private var autoSpaceContext: EditContext?
    private var swipedWord: String?
    private var activeSessions: [ObjectIdentifier: TouchSession] = [:]
    // Cached per-field traits & spell-check results eliminate synchronous XPC/UITextChecker stalls per keystroke.
    private static let documentIdentifierSelector = NSSelectorFromString("documentIdentifier")
    private var cachedTraitsDocID: UUID?
    private var cachedHasSelection: Bool = false
    private var cachedAutocorrectAllowed: Bool = true
    private var cachedAutocapType: UITextAutocapitalizationType = .sentences
    private var spellCheckCache: [String: Bool] = [:]
    private var pendingRefreshScheduled: Bool = false
    private var lastLocalMutationTime: CFTimeInterval = 0

    // MARK: - Layout & Views
    private let sheetContainer = UIView()
    private var sheetGlassView: UIVisualEffectView?
    private let sheetRimLayer = CAShapeLayer()
    private let topBarContainer = UIStackView()
    private let topBarView = KeyboardTopBarView()
    private let inputModeButton = UIButton(type: .system)
    private let keysSurface = KeyboardKeysSurface()
    private let clipboardDrawer = ClipboardDrawerView()
    private let emojiDrawer = EmojiDrawerView()
    private let settingsDrawer = SettingsDrawerView()
    private let backspaceScrubBar = BackspaceScrubBarView()
    private let deletePreviewView = UIView()
    private let deletePreviewLabel = UILabel()
    private var backspaceScrubState: BackspaceScrubState?
    private let swipeTrailLayer = CAShapeLayer()

    private var heightConstraint: NSLayoutConstraint?
    private var topBarHeightConstraint: NSLayoutConstraint?
    private var topBarTopConstraint: NSLayoutConstraint?
    private var sheetLeadingConstraint: NSLayoutConstraint?
    private var sheetTrailingConstraint: NSLayoutConstraint?
    private var sheetWidthConstraint: NSLayoutConstraint?
    private var floatingCenterXConstraint: NSLayoutConstraint?
    private let floatingDragHandle = UIView()
    private let floatingDragPill = UIView()
    private var floatingOffsetX: CGFloat = 0
    private var keyViews: [KeyboardGlassKeyView] = []
    private var cachedKeyRects: [CGRect] = []
    private var cachedKeyCenters: [CGPoint] = []
    private var cachedKeyLetterIndices: [Int] = []
    private var shadowBefore: String = ""
    private var shadowDocumentID: UUID?
    private var keyCentersByChar: [Character: CGPoint] = [:]
    private var averageLetterKeyWidth: CGFloat = 34
    private var rowContainers: [UIView] = []
    private var builtRows: [[KeySpec]] = []
    private var builtFullPadLayout = false
    private var laidOutSize: CGSize = .zero
    private var appliedDark: Bool?
    private let spellChecker = UITextChecker()
    private var lastRollover: Date = .distantPast

    // Key preview callout (shown for ALL keys!) & long-press alternates
    private let keyCalloutView = UIView()
    private let keyCalloutBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let keyCalloutLabel = UILabel()
    private let keyCalloutSubLabel = UILabel()
    private var alternatePopupView: UIView?
    private var alternateButtons: [UIButton] = []
    private var highlightedAlternate: Int?
    private weak var calloutKey: KeyboardGlassKeyView?
    private var shownReturnLabel: String?
    private var longPressTask: Task<Void, Never>?
    private var longPressOwner: ObjectIdentifier?
    private var backspaceTask: Task<Void, Never>?
    private var backspaceOwner: ObjectIdentifier?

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

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: KeyboardViewController, _) in
            controller.applyTheme()
            controller.refreshKeyColorsAndLabels()
            controller.refreshTopBar()
        }
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (controller: KeyboardViewController, _) in
            controller.applyHeightConstraint()
        }

        // Defer non-critical engine warm-up so cold launches (especially in Spotlight / rapid app
        // switches) stay fast and avoid iOS watchdog timeouts or Jetsam fallbacks to Apple's keyboard.
        if settings.effectiveAutocorrectIntensity != .off {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                _ = AutocorrectEngine.shared
            }
        }
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 1.0) {
            _ = SwipeTypingEngine.shared
        }

        ensureSettingsActionAccessible(&settings)
        applyHeightConstraint()
        applyTheme()
        rebuildKeys()
        updateAutoCapitalization()
        refreshTopBar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        var newSettings = SharedStore.shared.loadSettings()
        ensureSettingsActionAccessible(&newSettings)
        // Start on the keys, not on a drawer or page left over from the previous field.
        if drawerMode != .none { toggleDrawer(drawerMode) }
        let startPage: KeyboardPage = textDocumentProxy.keyboardType == .numbersAndPunctuation ? .numbers : .letters
        let needsRebuild = keyViews.isEmpty || currentPage != startPage ||
            newSettings.showCommaAndPeriod != settings.showCommaAndPeriod ||
            newSettings.iPadFloatingMode != settings.iPadFloatingMode
        settings = newSettings
        currentPage = startPage
        showingPredictions = false
        invalidateFieldTraitsCache()
        refreshFieldTraitsIfNeeded()
        inputModeButton.isHidden = !needsInputModeSwitchKey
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
        updateAutoCapitalization()
        refreshSuggestions()
        refreshTopBar()

        // Once per copied item, so a clip the user deleted does not come back on the next open.
        if settings.autoCaptureClipboard && hasFullAccess {
            let key = "nativekey.lastCapturedChangeCount", count = UIPasteboard.general.changeCount
            if SharedStore.shared.userDefaults.integer(forKey: key) != count {
                SharedStore.shared.userDefaults.set(count, forKey: key)
                captureCurrentPasteboard(silent: true)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        resetEditingState()
        autocorrectEngine?.clearSessionIgnores()
        cancelActiveTouches()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        dismissAlternatives()
        hideCallout()
        cancelActiveTouches()
        swipeTrailLayer.path = nil
        swipeTrailLayer.opacity = 0
        autocorrectEngine?.clearSessionIgnores()
        spellCheckCache.removeAll(keepingCapacity: false)
        shadowBefore = ""
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if inputModeButton.isHidden == needsInputModeSwitchKey {
            inputModeButton.isHidden = !needsInputModeSwitchKey
        }
        if isFloatingPadMode {
            let maxOffset = max(0, (view.bounds.width - 332) / 2 - 12)
            if abs(floatingOffsetX) > maxOffset {
                floatingOffsetX = min(maxOffset, max(-maxOffset, floatingOffsetX))
                floatingCenterXConstraint?.constant = floatingOffsetX
            }
            let cornerRadius = CGFloat(settings.sheetCornerRadius)
            sheetContainer.layer.cornerRadius = cornerRadius
            sheetGlassView?.frame = sheetContainer.bounds
            let rimPath = UIBezierPath(roundedRect: sheetContainer.bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: cornerRadius)
            sheetRimLayer.path = rimPath.cgPath
            sheetRimLayer.frame = sheetContainer.bounds
        } else {
            sheetRimLayer.path = nil
        }

    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        laidOutSize = .zero
        keysSurface.setNeedsLayout()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        let docID = safeDocumentID(of: textDocumentProxy)
        if let docID, docID == cachedTraitsDocID,
           (CACurrentMediaTime() - lastLocalMutationTime) < 0.25 {
            // Host echo of our own rapid keystroke in the same field: keep cached traits warm
            // so the next letter stays on the 1-XPC fast path, and coalesce refreshes off-path.
            scheduleDeferredRefresh()
            return
        }
        invalidateFieldTraitsCache()
        cachedHasSelection = (textDocumentProxy.selectedText?.isEmpty == false)
        validateHistory()
        updateAutoCapitalization()
        if shouldShowTopBar || settings.effectiveAutocorrectIntensity != .off {
            refreshSuggestions()
        }
        updateReturnKeyAppearance()
        // Hosts such as Spotlight ask for a dark keyboard per field, whatever the system theme.
        if appliedDark != isDarkTheme {
            applyTheme()
            refreshKeyColorsAndLabels()
        }
        if shouldShowTopBar {
            refreshTopBar()
        }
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

        if isRegularPad {
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchFloating(_:)))
            // Two thumbs typing fast can look like a pinch, so it must not cancel their touches.
            pinch.cancelsTouchesInView = false
            pinch.delaysTouchesEnded = false
            sheetContainer.addGestureRecognizer(pinch)
        }

        sheetRimLayer.fillColor = UIColor.clear.cgColor
        sheetRimLayer.lineWidth = 0.85
        sheetContainer.layer.addSublayer(sheetRimLayer)

        floatingDragHandle.translatesAutoresizingMaskIntoConstraints = false
        floatingDragHandle.isHidden = true
        floatingDragPill.layer.cornerRadius = 2.5
        floatingDragPill.frame = CGRect(x: 38, y: 5, width: 44, height: 5)
        floatingDragHandle.addSubview(floatingDragPill)
        let handlePan = UIPanGestureRecognizer(target: self, action: #selector(handleFloatingDrag(_:)))
        floatingDragHandle.addGestureRecognizer(handlePan)
        sheetContainer.addSubview(floatingDragHandle)
        NSLayoutConstraint.activate([
            floatingDragHandle.centerXAnchor.constraint(equalTo: sheetContainer.centerXAnchor),
            floatingDragHandle.bottomAnchor.constraint(equalTo: sheetContainer.bottomAnchor, constant: 0),
            floatingDragHandle.widthAnchor.constraint(equalToConstant: 120),
            floatingDragHandle.heightAnchor.constraint(equalToConstant: 15)
        ])
    }

    private func setupTopBar() {
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.delegate = self
        let topBarHold = UILongPressGestureRecognizer(target: self, action: #selector(handleTopBarLongPress(_:)))
        topBarHold.minimumPressDuration = 0.45
        topBarView.addGestureRecognizer(topBarHold)
        topBarView.onToggleFloating = { [weak self] in
            guard let self, self.isRegularPad else { return }
            self.toggleFloating()
        }
        // Some hosts do not supply a system globe below the extension.
        inputModeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        inputModeButton.accessibilityLabel = "Next keyboard"
        inputModeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        inputModeButton.isHidden = !needsInputModeSwitchKey
        let buttonWidth = inputModeButton.widthAnchor.constraint(equalToConstant: 40)
        buttonWidth.priority = .defaultHigh
        buttonWidth.isActive = true

        topBarContainer.arrangedSubviews.forEach { topBarContainer.removeArrangedSubview($0); $0.removeFromSuperview() }
        topBarContainer.axis = .horizontal
        topBarContainer.alignment = .fill
        topBarContainer.distribution = .fill
        topBarContainer.spacing = 0
        topBarContainer.addArrangedSubview(inputModeButton)
        topBarContainer.addArrangedSubview(topBarView)
        topBarContainer.translatesAutoresizingMaskIntoConstraints = false
        sheetContainer.addSubview(topBarContainer)
        let tbTop = topBarContainer.topAnchor.constraint(equalTo: sheetContainer.topAnchor, constant: 4)
        let tbHeight = topBarContainer.heightAnchor.constraint(equalToConstant: 40)
        topBarTopConstraint = tbTop
        topBarHeightConstraint = tbHeight
        NSLayoutConstraint.activate([
            tbTop,
            topBarContainer.leadingAnchor.constraint(equalTo: sheetContainer.safeAreaLayoutGuide.leadingAnchor),
            topBarContainer.trailingAnchor.constraint(equalTo: sheetContainer.safeAreaLayoutGuide.trailingAnchor),
            tbHeight
        ])
    }

    private func setupKeysSurface() {
        keysSurface.translatesAutoresizingMaskIntoConstraints = false
        keysSurface.clipsToBounds = true
        sheetContainer.addSubview(keysSurface)

        // `viewDidLayoutSubviews` runs before this nested view is resized, so laying keys out there
        // used stale bounds and left blank keys after the first show, a rotation or a resize.
        keysSurface.onLayout = { [weak self] in
            guard let self else { return }
            self.layoutKeyFrames()
            self.swipeTrailLayer.frame = self.keysSurface.bounds
        }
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

        keysSurface.addSubview(backspaceScrubBar)

        deletePreviewView.translatesAutoresizingMaskIntoConstraints = false
        deletePreviewView.isUserInteractionEnabled = false
        deletePreviewView.layer.cornerCurve = .continuous
        deletePreviewView.layer.cornerRadius = 15
        deletePreviewView.layer.borderWidth = 0.7
        deletePreviewView.alpha = 0
        deletePreviewView.isHidden = true
        sheetContainer.addSubview(deletePreviewView)

        deletePreviewLabel.translatesAutoresizingMaskIntoConstraints = false
        deletePreviewLabel.font = .systemFont(ofSize: 15, weight: .regular)
        deletePreviewLabel.textAlignment = .center
        deletePreviewLabel.lineBreakMode = .byTruncatingHead
        deletePreviewView.addSubview(deletePreviewLabel)

        NSLayoutConstraint.activate([
            deletePreviewView.leadingAnchor.constraint(equalTo: sheetContainer.leadingAnchor, constant: 12),
            deletePreviewView.trailingAnchor.constraint(equalTo: sheetContainer.trailingAnchor, constant: -12),
            deletePreviewView.topAnchor.constraint(equalTo: sheetContainer.topAnchor, constant: 6),
            deletePreviewView.heightAnchor.constraint(equalToConstant: 32),

            deletePreviewLabel.leadingAnchor.constraint(equalTo: deletePreviewView.leadingAnchor, constant: 12),
            deletePreviewLabel.trailingAnchor.constraint(equalTo: deletePreviewView.trailingAnchor, constant: -12),
            deletePreviewLabel.centerYAnchor.constraint(equalTo: deletePreviewView.centerYAnchor),

            keysSurface.topAnchor.constraint(equalTo: topBarContainer.bottomAnchor, constant: 2),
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

        settingsDrawer.translatesAutoresizingMaskIntoConstraints = false
        settingsDrawer.delegate = self
        settingsDrawer.isHidden = true
        sheetContainer.addSubview(settingsDrawer)

        NSLayoutConstraint.activate([
            clipboardDrawer.topAnchor.constraint(equalTo: topBarContainer.bottomAnchor),
            clipboardDrawer.leadingAnchor.constraint(equalTo: topBarContainer.leadingAnchor),
            clipboardDrawer.trailingAnchor.constraint(equalTo: topBarContainer.trailingAnchor),
            clipboardDrawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor),

            emojiDrawer.topAnchor.constraint(equalTo: topBarContainer.bottomAnchor),
            emojiDrawer.leadingAnchor.constraint(equalTo: topBarContainer.leadingAnchor),
            emojiDrawer.trailingAnchor.constraint(equalTo: topBarContainer.trailingAnchor),
            emojiDrawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor),

            settingsDrawer.topAnchor.constraint(equalTo: topBarContainer.bottomAnchor),
            settingsDrawer.leadingAnchor.constraint(equalTo: topBarContainer.leadingAnchor),
            settingsDrawer.trailingAnchor.constraint(equalTo: topBarContainer.trailingAnchor),
            settingsDrawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor)
        ])
    }

    private func setupCallout() {
        keyCalloutView.isHidden = true
        keyCalloutView.isUserInteractionEnabled = false
        keyCalloutView.layer.cornerRadius = 15
        keyCalloutView.layer.cornerCurve = .continuous
        keyCalloutView.layer.borderWidth = 0.6
        keyCalloutView.layer.shadowColor = UIColor.black.cgColor
        keyCalloutView.layer.shadowOpacity = 0.28
        keyCalloutView.layer.shadowOffset = CGSize(width: 0, height: 4)
        keyCalloutView.layer.shadowRadius = 8

        // Zero-cost crisp frosted surface (no live UIBlurEffect backdrop pass per keystroke in Spotlight!).
        keyCalloutBlurView.effect = nil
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
        case .system:
            return traitCollection.userInterfaceStyle == .dark || textDocumentProxy.keyboardAppearance == .dark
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
            if !settings.useNativeGlassEffect {
                sheetGlassView?.removeFromSuperview()
                sheetGlassView = nil
            } else if sheetGlassView == nil {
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
        sheetContainer.bringSubviewToFront(floatingDragHandle)
        view.layoutIfNeeded()
    }

    private var shouldShowTopBar: Bool {
        settings.showTopBar || drawerMode != .none
    }

    private func applyHeightConstraint() {
        let barVisible = shouldShowTopBar
        topBarContainer.isHidden = !barVisible
        topBarHeightConstraint?.constant = barVisible ? 40 : 0
        topBarTopConstraint?.constant = barVisible ? 4 : 2

        // A landscape iPhone is short, so use the system keyboard's compact height there.
        let baseHeight: CGFloat = isRegularPad ? 276 : (traitCollection.verticalSizeClass == .compact ? 206 : 254)
        let targetHeight: CGFloat = barVisible ? baseHeight : (baseHeight - 40)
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
        appliedDark = dark
        view.overrideUserInterfaceStyle = dark ? .dark : .light
        floatingDragPill.backgroundColor = UIColor.label.withAlphaComponent(0.32)
        inputModeButton.tintColor = dark ? .white : .black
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
            // The system backdrop follows the host. A forced theme needs its own, or key text is unreadable.
            let matchesBackdrop = settings.appearance == .system || dark == (traitCollection.userInterfaceStyle == .dark)
            sheetContainer.backgroundColor = matchesBackdrop ? .clear : UIColor(white: dark ? 0.12 : 0.84, alpha: 0.96)
            sheetRimLayer.strokeColor = UIColor.clear.cgColor
        }

        keyCalloutView.backgroundColor = dark
            ? UIColor(white: 0.24, alpha: 0.96)
            : UIColor(white: 0.99, alpha: 0.98)
        keyCalloutView.layer.borderColor = dark
            ? UIColor.white.withAlphaComponent(0.18).cgColor
            : UIColor.black.withAlphaComponent(0.10).cgColor
        keyCalloutBlurView.effect = nil
        keyCalloutBlurView.contentView.backgroundColor = .clear
        keyCalloutLabel.textColor = dark ? .white : .label
        keyCalloutSubLabel.textColor = dark ? UIColor.white.withAlphaComponent(0.58) : .secondaryLabel
        swipeTrailLayer.strokeColor = dark
            ? UIColor.white.withAlphaComponent(0.65).cgColor
            : UIColor.systemBlue.withAlphaComponent(0.65).cgColor

        emojiDrawer.applyTheme(isDark: dark)
        backspaceScrubBar.applyTheme(isDark: dark)
        deletePreviewView.backgroundColor = dark
            ? UIColor(white: 0.14, alpha: 0.94)
            : UIColor.white.withAlphaComponent(0.95)
        deletePreviewView.layer.borderColor = dark
            ? UIColor.white.withAlphaComponent(0.22).cgColor
            : UIColor.black.withAlphaComponent(0.10).cgColor
        if drawerMode == .clipboard {
            clipboardDrawer.update(
                items: clipboardStore.items,
                isDark: dark,
                hasFullAccess: hasFullAccess,
                statusMessage: clipboardStatusMessage
            )
        } else if drawerMode == .settings {
            settingsDrawer.update(settings: settings, isDark: dark)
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

    private func visibleFlickLabel(for spec: KeySpec) -> String? {
        guard settings.enableKeyFlicks, let flick = spec.flickLabel else { return nil }
        if !settings.showSymbolFlickHints {
            guard flick.count == 1, let ch = flick.first, ch.isNumber else { return nil }
        }
        return flick
    }

    /// Drops every in-flight touch and undoes its temporary visuals. Anything that discards sessions
    /// must come through here, or a delete slide leaves the top bar and Row 3 invisible.
    private func cancelActiveTouches() {
        cancelLongPress()
        stopBackspaceRepeat()
        hideCallout()
        dismissAlternatives()
        if backspaceScrubState != nil { finishBackspaceScrub(commit: false) }
        for session in activeSessions.values {
            session.currentKey.setPressed(false)
            session.initialKey.setPressed(false)
            session.initialKey.resetFlick(committed: false)
        }
        activeSessions.removeAll()
        swipeTrailLayer.removeAllAnimations()
        swipeTrailLayer.path = nil
        swipeTrailLayer.opacity = 0
    }

    private func rebuildKeys() {
        cancelActiveTouches()
        rowContainers.forEach { $0.removeFromSuperview() }
        rowContainers.removeAll()
        keyViews.removeAll()
        cachedKeyRects.removeAll()
        cachedKeyCenters.removeAll()
        cachedKeyLetterIndices.removeAll()

        builtFullPadLayout = useFullPadLayout
        builtRows = currentRowsData()
        laidOutSize = .zero
        shownReturnLabel = nil
        for row in builtRows {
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
                    flickLabel: visibleFlickLabel(for: spec),
                    systemImage: spec.systemImage,
                    isDark: isDarkTheme,
                    isActiveModifier: isActiveShift,
                    usesNativeGlass: settings.useNativeGlassEffect
                )
                rowView.addSubview(keyView)
                keyViews.append(keyView)
            }
        }

        updateReturnKeyAppearance()
        layoutKeyFrames()
    }

    private func refreshKeyColorsAndLabels() {
        for keyView in keyViews {
            keyView.apply(
                label: keyView.spec.label,
                flickLabel: visibleFlickLabel(for: keyView.spec),
                systemImage: keyView.spec.systemImage,
                isDark: isDarkTheme,
                isActiveModifier: keyView.spec.kind == .shift && shiftState != .lowercase,
                usesNativeGlass: settings.useNativeGlassEffect
            )
            // Shift changes its icon in place, so its spec still holds the icon it was built with.
            if keyView.spec.kind == .shift {
                keyView.updateForShiftState(shiftState, isDark: isDarkTheme)
            }
        }
        shownReturnLabel = nil
        updateReturnKeyAppearance()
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
        guard ret.label != shownReturnLabel,
              let returnKey = keyViews.first(where: { $0.spec.kind == .returnKey }) else { return }
        shownReturnLabel = ret.label
        returnKey.accessibilityLabel = ret.label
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
        // The iPad idiom can arrive after the keys were built. Rebuilding lays them out again.
        if builtFullPadLayout != useFullPadLayout {
            rebuildKeys()
            return
        }
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        dismissAlternatives()

        let sidePadding: CGFloat = useFullPadLayout ? 8.0 : 6.0
        let horizontalGap: CGFloat = useFullPadLayout ? 7.5 : 5.5
        let verticalGap: CGFloat = bounds.height < 180
            ? min(7.0, bounds.height * 0.045)
            : (useFullPadLayout ? 8.5 : 9.5)
        let safeLeft = sheetContainer.safeAreaInsets.left
        let safeRight = sheetContainer.safeAreaInsets.right
        let usableWidth = bounds.width - safeLeft - safeRight - sidePadding * 2
        // Guard against transient oversized host heights (e.g. Spotlight opening frame)
        // that would otherwise inflate rows and clip Row 4 off the bottom of the keyboard.
        let viewAvailable = view.bounds.height - topBarContainer.frame.maxY - 4
        let effectiveHeight = (viewAvailable > 10) ? min(bounds.height, viewAvailable) : bounds.height
        let rawRowHeight = floor((effectiveHeight - verticalGap * CGFloat(rowCount - 1) - 4) / CGFloat(rowCount))
        let maxRowHeight: CGFloat = useFullPadLayout ? 56.0 : 46.0
        let rowHeight = max(8.0, min(maxRowHeight, rawRowHeight))

        keyCentersByChar.removeAll(keepingCapacity: true)
        var letterWidthSum: CGFloat = 0
        var letterCount: CGFloat = 0

        for (rowIdx, rowView) in rowContainers.enumerated() {
            let y = 2 + CGFloat(rowIdx) * (rowHeight + verticalGap)
            rowView.frame = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            if backspaceScrubState?.row === rowView { backspaceScrubBar.frame = rowView.frame }

            let specs = builtRows[rowIdx]
            let subviews = rowView.subviews.compactMap { $0 as? KeyboardGlassKeyView }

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

            let rowAvailableWidth = bounds.width - safeLeft - safeRight - rowLeadingInset - rowTrailingInset
            let totalGaps = horizontalGap * CGFloat(max(0, specs.count - 1))
            let totalWeight = specs.reduce(0.0) { $0 + $1.widthWeight }
            let unitWidth = (rowAvailableWidth - totalGaps) / CGFloat(totalWeight)

            var x = safeLeft + rowLeadingInset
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

        // Build GAPLESS ergonomic hit rects + cached centers & letter indices covering 100% of keysSurface:
        // - Horizontal gaps are split 50/50 between neighbors; edge keys extend flush to 0 / bounds.width
        // - Vertical gaps are split 50/50 between rows; top row extends to 0, bottom row extends to bounds.height
        cachedKeyRects.removeAll(keepingCapacity: true)
        cachedKeyRects.reserveCapacity(keyViews.count)
        cachedKeyCenters.removeAll(keepingCapacity: true)
        cachedKeyCenters.reserveCapacity(keyViews.count)
        cachedKeyLetterIndices.removeAll(keepingCapacity: true)
        cachedKeyLetterIndices.reserveCapacity(keyViews.count)
        let rowCountLocal = rowContainers.count
        for (rowIdx, rowView) in rowContainers.enumerated() {
            let rowKeys = rowView.subviews.compactMap { $0 as? KeyboardGlassKeyView }
            guard !rowKeys.isEmpty else { continue }

            let hitMinY: CGFloat
            if rowIdx == 0 {
                hitMinY = 0
            } else {
                hitMinY = (rowContainers[rowIdx - 1].frame.maxY + rowView.frame.minY) * 0.5
            }
            let hitMaxY: CGFloat
            if rowIdx == rowCountLocal - 1 {
                hitMaxY = bounds.height
            } else {
                hitMaxY = (rowView.frame.maxY + rowContainers[rowIdx + 1].frame.minY) * 0.5
            }

            for (idx, keyView) in rowKeys.enumerated() {
                let frame = keyView.frame
                let hitMinX: CGFloat = (idx == 0) ? 0 : (rowKeys[idx - 1].frame.maxX + frame.minX) * 0.5
                let hitMaxX: CGFloat = (idx == rowKeys.count - 1) ? bounds.width : (frame.maxX + rowKeys[idx + 1].frame.minX) * 0.5
                cachedKeyRects.append(CGRect(
                    x: hitMinX,
                    y: hitMinY,
                    width: max(1, hitMaxX - hitMinX),
                    height: max(1, hitMaxY - hitMinY)
                ))
                cachedKeyCenters.append(CGPoint(
                    x: rowView.frame.minX + frame.midX,
                    y: rowView.frame.minY + frame.midY
                ))
                if case .character(let ch) = keyView.spec.kind,
                   ch.count == 1,
                   let ascii = ch.lowercased().first?.asciiValue,
                   ascii >= 97 && ascii <= 122 {
                    cachedKeyLetterIndices.append(Int(ascii - 97))
                } else {
                    cachedKeyLetterIndices.append(-1)
                }
            }
        }
    }

    // MARK: - Adaptive Dynamic Key-Target Hit Testing (AOSP LatinIME + CHI 2010 Bayesian Resizing)
    private func invalidateFieldTraitsCache() {
        cachedTraitsDocID = nil
        cachedHasSelection = false
    }

    /// Safely reads `UITextDocumentProxy.documentIdentifier`.
    /// Apple declares `documentIdentifier` as non-null `UUID` in Swift, yet UIKit can return `nil`
    /// during Spotlight and rapid focus transitions — calling the Swift getter directly crashes with
    /// `EXC_BREAKPOINT` inside `UUID._unconditionallyBridgeFromObjectiveC(nil)`.
    private func safeDocumentID(of proxy: UITextDocumentProxy) -> UUID? {
        guard let obj = proxy as? NSObject,
              obj.responds(to: Self.documentIdentifierSelector),
              let result = obj.perform(Self.documentIdentifierSelector)?.takeUnretainedValue() else {
            return nil
        }
        return result as? UUID
    }

    private func refreshFieldTraitsIfNeeded(docID knownDocID: UUID? = nil) {
        let proxy = textDocumentProxy
        guard let docID = knownDocID ?? safeDocumentID(of: proxy) else {
            cachedTraitsDocID = nil
            cachedAutocorrectAllowed = false
            return
        }
        guard cachedTraitsDocID != docID else { return }
        cachedTraitsDocID = docID
        cachedAutocapType = proxy.autocapitalizationType ?? .sentences
        let allowed: Bool
        if proxy.autocorrectionType == .no || proxy.isSecureTextEntry == true {
            allowed = false
        } else {
            switch proxy.keyboardType {
            case .URL, .emailAddress, .webSearch, .numberPad, .decimalPad,
                 .phonePad, .namePhonePad, .asciiCapableNumberPad:
                allowed = false
            default:
                allowed = true
            }
        }
        cachedAutocorrectAllowed = allowed
    }

    private func isAutocorrectAllowedForField() -> Bool {
        refreshFieldTraitsIfNeeded()
        return cachedAutocorrectAllowed
    }

    private func nearestKey(to point: CGPoint, adaptive: Bool = false) -> KeyboardGlassKeyView? {
        guard !keyViews.isEmpty,
              cachedKeyRects.count == keyViews.count,
              cachedKeyCenters.count == keyViews.count,
              cachedKeyLetterIndices.count == keyViews.count else { return nil }
        let clampedX = max(0, min(keysSurface.bounds.width - 0.5, point.x))
        let clampedY = max(0, min(keysSurface.bounds.height - 0.5, point.y))
        let clamped = CGPoint(x: clampedX, y: clampedY)

        func priors() -> [Float]? {
            guard adaptive, currentPage == .letters,
                  settings.effectiveAutocorrectIntensity != .off,
                  let engine = autocorrectEngine,
                  cachedTraitsDocID != nil,
                  shadowDocumentID == cachedTraitsDocID,
                  cachedAutocorrectAllowed else { return nil }
            let prefix = SuggestionEngine.extractCurrentWord(from: shadowBefore)
            return prefix.isEmpty ? nil : engine.nextLetterPriors(after: prefix)
        }

        if let idx = KeyTargetResolver.resolveKeyIndex(
            at: clamped,
            hitRects: cachedKeyRects,
            centers: cachedKeyCenters,
            letterIndices: cachedKeyLetterIndices,
            keyWidth: averageLetterKeyWidth,
            nextLetterPriors: priors()
        ) {
            return keyViews[idx]
        }
        return keyViews.first
    }

    // MARK: - Unified Multi-Touch Responder
    private func surfaceTouchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        dismissAlternatives()

        for touch in touches {
            // True two-thumb rollover: commit any pending key (or already-triggered flick) in strict
            // chronological touch-down order BEFORE resolving the new key so rapid typing across
            // letters, numbers, symbols, comma, period and space never reorders!
            let orderedSessions = activeSessions.values
                .filter { !$0.committed }
                .sorted { $0.startTime < $1.startTime }
            for existing in orderedSessions {
                if existing.mode == .flick && existing.flickTriggered,
                   let flickGlyph = visibleFlickLabel(for: existing.initialKey.spec) {
                    lastRollover = Date()
                    existing.committed = true
                    existing.initialKey.setPressed(false)
                    existing.initialKey.resetFlick(committed: true)
                    if flickGlyph == "!" || flickGlyph == "?" {
                        insertPunctuation(flickGlyph)
                    } else {
                        insertKeyText(flickGlyph)
                    }
                    scheduleDeferredRefresh()
                    continue
                }
                guard existing.mode == .pending else { continue }
                switch existing.initialKey.spec.kind {
                case .backspace, .dismiss:
                    break
                case .shift:
                    // Chording Shift + letter at an auto-capitalized sentence start should KEEP
                    // Shift active instead of toggling it off to lowercase (matches native iOS).
                    lastRollover = Date()
                    existing.committed = true
                    existing.currentKey.setPressed(false)
                    let incomingPoint = touch.location(in: keysSurface)
                    let incomingIsLetter: Bool = {
                        guard let target = nearestKey(to: incomingPoint, adaptive: false),
                              case .character = target.spec.kind else { return false }
                        return true
                    }()
                    if incomingIsLetter && shiftState == .shifted {
                        isShiftManual = true
                    } else {
                        commitTap(for: existing)
                    }
                    scheduleDeferredRefresh()
                default:
                    lastRollover = Date()
                    existing.committed = true
                    existing.currentKey.setPressed(false)
                    commitTap(for: existing)
                    // Defer suggestion/autocorrect refresh off the critical touchesBegan path
                    // so rapid overlapping thumb taps never stall or drop!
                    scheduleDeferredRefresh()
                }
            }

            let point = touch.location(in: keysSurface)
            guard let key = nearestKey(to: point, adaptive: currentPage == .letters) else { continue }

            let session = TouchSession(id: ObjectIdentifier(touch), key: key, point: point, document: cachedTraitsDocID)
            activeSessions[session.id] = session
            key.setPressed(true)

            if settings.enableHaptics {
                impactGenerator.impactOccurred(intensity: 0.50)
            }

            switch key.spec.kind {
            case .backspace:
                session.mode = .backspaceRepeat
                session.backspaceRepeatFired = false
                startBackspaceRepeat(for: session.id)

            case .character, .comma, .period:
                showCallout(for: key, showFlickHint: visibleFlickLabel(for: key.spec))
                scheduleLongPress(for: session)

            case .space:
                // Ready for tap OR horizontal cursor scrubbing.
                break

            case .modeSwitch:
                // No callout popup on modifier keys (matches native iOS 27); long-press opens Quick Settings.
                scheduleModeSwitchSettingsPress(for: session)

            case .shift, .returnKey, .dismiss:
                // Native iOS 27 shows press-down scale only on modifier/action keys.
                break
            }
        }
    }

    private func surfaceTouchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = activeSessions[id], !session.committed else { continue }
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
                    moveCursor(by: offset)
                    session.lastScrubX += CGFloat(offset) * step
                    if settings.enableHaptics {
                        impactGenerator.impactOccurred(intensity: 0.30)
                    }
                }
                continue
            }

            // Two-way non-destructive Backspace Delete Scrubber (inspired by @peterdev934).
            if session.initialKey.spec.kind == .backspace {
                if session.mode == .backspaceScrub {
                    updateBackspaceScrub(for: session, currentPoint: point)
                    continue
                }
                if session.mode == .backspaceRepeat && dx < -10 {
                    if startBackspaceScrub(for: session, currentPoint: point) {
                        continue
                    }
                }
            }

            if session.mode == .longPressPopup, totalDist > 10 || highlightedAlternate != nil {
                highlightAlternate(at: touch.location(in: view))
            }

            // Skip movement logic while repeating backspace or picking long-press popup.
            if session.mode == .backspaceRepeat || session.mode == .longPressPopup {
                continue
            }

            // Record full coalesced 240 Hz ProMotion samples while moving on letters so SHARK2
            // receives silky, corner-accurate swipe curves even during rapid drags.
            if currentPage == .letters, case .character = session.initialKey.spec.kind {
                let samples = event?.coalescedTouches(for: touch) ?? [touch]
                for sample in samples {
                    let sPt = sample.location(in: keysSurface)
                    if let lastSaved = session.points.last {
                        if hypot(sPt.x - lastSaved.x, sPt.y - lastSaved.y) >= 1.5 {
                            session.points.append(sPt)
                        }
                    } else {
                        session.points.append(sPt)
                    }
                }
            }

            if session.mode == .swipe {
                renderSwipeTrail(points: session.points)
                continue
            }

            // SWIPE TYPING takes priority whenever the finger travels decisively across keys —
            // including promoting out of `.flick` so vertical swipes like Q→A→S NEVER insert digits,
            // while raising the threshold so fast thumb glides during 60–90 WPM typing never drop letters.
            let rowHeight = max(36.0, session.initialKey.bounds.height)
            let swipeStartThreshold = max(44.0, averageLetterKeyWidth * 1.18)
            let flickMaxLateral = max(13.0, averageLetterKeyWidth * 0.36)
            let flickMaxDrop = rowHeight * 0.92
            let hoveredKey = nearestKey(to: point)
            let crossedOtherKey = (hoveredKey != nil && hoveredKey !== session.initialKey)

            if currentPage == .letters, case .character = session.initialKey.spec.kind {
                let elapsed = CACurrentMediaTime() - session.startTime
                let movedLaterally = abs(dx) > flickMaxLateral
                let droppedPastRow = dy > flickMaxDrop
                // Fast thumb tap-lifts (< 130 ms, < 1.55× key width) stay taps instead of hijacking into `.swipe`.
                let fastTapGlide = elapsed < 0.13 && totalDist < max(56.0, averageLetterKeyWidth * 1.55)
                let shouldPromoteFromFlick = (session.mode == .flick) && !fastTapGlide &&
                    (movedLaterally || droppedPastRow || totalDist > swipeStartThreshold * 1.10)
                let shouldStartSwipe = (session.mode == .pending) && !fastTapGlide &&
                    ((totalDist > swipeStartThreshold && crossedOtherKey) || !settings.enableKeyFlicks && totalDist > 30 && crossedOtherKey)

                if shouldPromoteFromFlick || shouldStartSwipe {
                    session.mode = .swipe
                    session.flickTriggered = false
                    session.initialKey.resetFlick(committed: false)
                    if longPressOwner == id { cancelLongPress() }
                    hideCallout()
                    session.initialKey.setPressed(false)
                    if session.points.count < 2 {
                        session.points = [session.startPoint, point]
                    }
                    renderSwipeTrail(points: session.points)
                    continue
                }
            }

            // Check STRICT VERTICAL DOWN-FLICK (stays tight within a single key column & single row height).
            if settings.enableKeyFlicks && (session.mode == .pending || session.mode == .flick) {
                if visibleFlickLabel(for: session.initialKey.spec) != nil,
                   dy > 15 && dy <= flickMaxDrop && abs(dx) < flickMaxLateral && dy > abs(dx) * 2.2 {
                    session.mode = .flick
                    if longPressOwner == id { cancelLongPress() }
                    hideCallout()
                    let progress = max(0, min(1, (dy - 10) / 18.0))
                    session.initialKey.setFlickProgress(progress)
                    if dy > 22 && !session.flickTriggered {
                        session.flickTriggered = true
                        if settings.enableHaptics {
                            flickHapticGenerator.impactOccurred(intensity: 0.65)
                        }
                    }
                    continue
                }
            }

            // Sliding back up takes the flick back, so releasing types the letter.
            if session.mode == .flick && dy <= 15 {
                session.mode = .pending
                session.flickTriggered = false
                session.initialKey.setFlickProgress(0)
            }

            // Slide-follow while still tapping across ANY character/number/symbol/punctuation key,
            // requiring deep interior penetration so lifting diagonally near a border never flips keys (e.g. i -> j).
            if session.mode == .pending,
               let hovered = hoveredKey,
               hovered !== session.currentKey,
               let idx = keyViews.firstIndex(where: { $0 === hovered }) {
                let isSwitchableSource: Bool = {
                    switch session.initialKey.spec.kind {
                    case .character, .comma, .period: return true
                    default: return false
                    }
                }()
                guard isSwitchableSource else { continue }
                switch hovered.spec.kind {
                case .character, .comma, .period:
                    let rect = cachedKeyRects[idx]
                    let innerRect = rect.insetBy(dx: rect.width * 0.25, dy: rect.height * 0.25)
                    if innerRect.contains(point) {
                        session.currentKey.setPressed(false)
                        session.currentKey = hovered
                        hovered.setPressed(true)
                        showCallout(for: hovered, showFlickHint: visibleFlickLabel(for: hovered.spec))
                        scheduleLongPress(for: session)
                    }
                default:
                    break
                }
            }
        }
    }

    private func surfaceTouchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var didMutate = false
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = activeSessions.removeValue(forKey: id) else { continue }
            if longPressOwner == id { cancelLongPress() }
            // Lifting one thumb must not hide the preview of the key under the other.
            if calloutKey === session.currentKey { hideCallout() }
            session.currentKey.setPressed(false)
            session.initialKey.setPressed(false)
            let committedFlick = (session.mode == .flick && session.flickTriggered)
            session.initialKey.resetFlick(committed: committedFlick)

            if session.committed { continue }

            switch session.mode {
            case .backspaceRepeat:
                let repeatFired = session.backspaceRepeatFired
                if backspaceOwner == id { stopBackspaceRepeat() }
                // Focus may have moved to another field while the key was held.
                // Compare directly so nil == nil still deletes inside Spotlight/transient fields.
                if !repeatFired, safeDocumentID(of: textDocumentProxy) == session.document {
                    performBackspace()
                }

            case .backspaceScrub:
                finishBackspaceScrub(commit: true)

            case .cursorScrub:
                break

            case .longPressPopup:
                if let index = highlightedAlternate, alternateButtons.indices.contains(index),
                   let text = alternateButtons[index].currentTitle {
                    insertAlternate(text)
                }

            case .flick:
                if session.flickTriggered, let flickGlyph = visibleFlickLabel(for: session.initialKey.spec) {
                    if flickGlyph == "!" || flickGlyph == "?" {
                        insertPunctuation(flickGlyph)
                    } else {
                        insertKeyText(flickGlyph)
                    }
                } else {
                    commitTap(for: session)
                }
                didMutate = true

            case .swipe:
                let endPoint = touch.location(in: keysSurface)
                session.points.append(endPoint)
                fadeOutSwipeTrail()
                let span = hypot(endPoint.x - session.startPoint.x, endPoint.y - session.startPoint.y)
                var arcLen: CGFloat = 0
                if session.points.count >= 2 {
                    for i in 1..<session.points.count {
                        arcLen += hypot(
                            session.points[i].x - session.points[i - 1].x,
                            session.points[i].y - session.points[i - 1].y
                        )
                    }
                }
                let minSwipeSpan = max(42.0, averageLetterKeyWidth * 1.15)
                let minSwipeArc = max(48.0, averageLetterKeyWidth * 1.35)
                if (span >= minSwipeSpan || arcLen >= minSwipeArc) && finishSwipeGesture(points: session.points) {
                    // Accepted SHARK2 swipe word.
                } else {
                    // Never drop or mis-decode an accidental short glide during rapid tap typing.
                    commitTap(for: session)
                }
                didMutate = true

            case .pending:
                commitTap(for: session)
                didMutate = true
            }
        }

        if activeSessions.isEmpty {
            stopBackspaceRepeat()
            hideCallout()
        }
        if didMutate {
            scheduleDeferredRefresh()
        }
    }

    private func surfaceTouchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        hideCallout()
        fadeOutSwipeTrail()
        var didMutate = false
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if longPressOwner == id { cancelLongPress() }
            if backspaceOwner == id { stopBackspaceRepeat() }
            if let session = activeSessions.removeValue(forKey: id) {
                if session.mode == .backspaceScrub {
                    finishBackspaceScrub(commit: false)
                }
                if session.mode == .longPressPopup { dismissAlternatives() }
                // Host/system edge gestures (e.g. Spotlight, home bar) occasionally cancel genuine
                // taps on the top/bottom rows — commit short pending taps instead of dropping them!
                let travel = hypot(session.lastPoint.x - session.startPoint.x, session.lastPoint.y - session.startPoint.y)
                if !session.committed && session.mode == .pending && travel < 28 {
                    switch session.currentKey.spec.kind {
                    case .character, .comma, .period, .space:
                        commitTap(for: session)
                        didMutate = true
                    default:
                        break
                    }
                }
                session.currentKey.setPressed(false)
                session.initialKey.setPressed(false)
                session.initialKey.setFlickProgress(0)
            }
        }
        if didMutate {
            scheduleDeferredRefresh()
        }
    }

    private func commitTap(for session: TouchSession) {
        let key = session.currentKey
        swipedWord = nil
        switch key.spec.kind {
        case .character(let text):
            insertKeyText(text)
            typedWordDocument = cachedTraitsDocID ?? safeDocumentID(of: textDocumentProxy)
            if shiftState == .shifted {
                setShiftStateInPlace(.lowercase)
            }

        case .comma:
            insertPunctuation(",")

        case .period:
            insertPunctuation(".")

        case .space:
            handleSpaceTap()

        case .returnKey:
            insertKeyText("\n")
            updateAutoCapitalization()

        case .shift:
            let now = Date()
            if now.timeIntervalSince(lastShiftTapTime) < 0.34 {
                setShiftStateInPlace(shiftState == .capsLocked ? .lowercase : .capsLocked)
            } else {
                setShiftStateInPlace(shiftState == .lowercase ? .shifted : .lowercase)
            }
            lastShiftTapTime = now
            isShiftManual = true

        case .backspace:
            break

        case .dismiss:
            dismissKeyboard()

        case .modeSwitch(let target, _):
            currentPage = target
            rebuildKeys()
            updateAutoCapitalization()
        }
    }

    /// Inserts one key's text. Punctuation from any page, flick or popup ends the word and corrects it.
    private func insertKeyText(_ text: String) {
        if ".,?!;:)…\n".contains(text), applyPendingAutocorrect(trailing: text) { return }
        insertText(text)
    }

    /// The correction for `word`, which ends `before`, or nil when it should stay as typed.
    private func autocorrection(for word: String, in before: String, intensity: AutocorrectIntensity) -> String? {
        if autocorrectEngine == nil { autocorrectEngine = .shared }
        return autocorrectEngine?.correction(for: word, intensity: intensity) { word in
            // A capital in the middle of a sentence is a name.
            let lead = before.dropLast(word.count).trimmingCharacters(in: .whitespaces)
            if word.first?.isUppercase == true, let last = lead.last, !".!?\n".contains(last) { return true }
            if word.count <= 2 { return false }
            if let cached = self.spellCheckCache[word] { return cached }
            let range = NSRange(location: 0, length: word.utf16.count)
            let valid = ["en_US", "en_GB"].contains { language in
                self.spellChecker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location == NSNotFound
            }
            if self.spellCheckCache.count >= 512 {
                self.spellCheckCache.removeAll(keepingCapacity: true)
            }
            self.spellCheckCache[word] = valid
            return valid
        }
    }

    /// Replaces the currently typed word with its autocorrection and appends `trailing`.
    /// Works reliably even when a host app (e.g. Spotlight, Messages) lags a frame flushing
    /// `documentContextBeforeInput`, and records the replacement so Backspace reverts in one tap!
    private func applyPendingAutocorrect(trailing: String) -> Bool {
        let autoIntensity = settings.effectiveAutocorrectIntensity
        guard autoIntensity != .off,
              isAutocorrectAllowedForField(),
              textDocumentProxy.documentContextAfterInput?.first?.isLetter != true else {
            return false
        }
        let docID = safeDocumentID(of: textDocumentProxy)
        let hostBefore = textDocumentProxy.documentContextBeforeInput
        let before = (hostBefore?.isEmpty == false) ? (hostBefore ?? "") : (docID != nil && shadowDocumentID == docID ? shadowBefore : "")
        guard let currentWord = AutocorrectEngine.candidate(in: before) else {
            return false
        }
        let fix: String?
        if let pending = pendingAutocorrect, pending.original == currentWord {
            fix = pending.corrected
        } else {
            guard let docID, typedWordDocument == docID else { return false }
            fix = autocorrection(for: currentWord, in: before, intensity: autoIntensity)
        }
        // "i." may be the start of "i.e.", so leave it alone.
        if currentWord == "i" && trailing == "." { return false }
        guard let corrected = fix, currentWord != corrected,
              replaceSuffix(currentWord, with: corrected + trailing) else {
            return false
        }
        lastAutocorrect = (original: currentWord, corrected: corrected, trailing: trailing)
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
        swipeTrailLayer.removeAnimation(forKey: "fadeTrail")
        swipeTrailLayer.path = path.cgPath
        swipeTrailLayer.opacity = 1.0
    }

    private func fadeOutSwipeTrail() {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // A new swipe may already be drawing on this layer.
            guard let self, self.swipeTrailLayer.opacity == 0 else { return }
            self.swipeTrailLayer.path = nil
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = swipeTrailLayer.opacity
        fade.toValue = 0.0
        fade.duration = 0.18
        swipeTrailLayer.add(fade, forKey: "fadeTrail")
        swipeTrailLayer.opacity = 0
        CATransaction.commit()
    }

    @discardableResult
    private func finishSwipeGesture(points: [CGPoint]) -> Bool {
        let maxCount = useFullPadLayout ? 5 : 3
        let candidates = SwipeTypingEngine.shared.decode(
            path: points,
            keyCenters: keyCentersByChar,
            keyWidth: averageLetterKeyWidth,
            maxResults: maxCount
        ).map { word -> String in
            if shiftState == .capsLocked { return word.uppercased() }
            if shiftState == .shifted { return word.prefix(1).uppercased() + word.dropFirst() }
            return word
        }
        guard let word = candidates.first else {
            return false
        }

        // Insert leading space automatically when continuing after a word, correcting that word first.
        let docID = safeDocumentID(of: textDocumentProxy)
        let hostBefore = textDocumentProxy.documentContextBeforeInput
        let before = (hostBefore?.isEmpty == false) ? (hostBefore ?? "") : (docID != nil && shadowDocumentID == docID ? shadowBefore : "")
        let needsSpace = needsSpaceBeforeWord(in: before) && !applyPendingAutocorrect(trailing: " ")
        insertText((needsSpace ? " " : "") + word)
        swipedWord = word
        suggestionContext = historyContext
        currentSuggestions = candidates

        if shiftState == .shifted {
            setShiftStateInPlace(.lowercase)
        }
        if shouldShowTopBar {
            refreshTopBar()
        }
        return true
    }

    // MARK: - Text Actions
    private func needsSpaceBeforeWord(in before: String) -> Bool {
        guard let last = before.last, !last.isWhitespace, !"([{<“‘«-/@#_".contains(last) else { return false }
        // A straight quote opens when it follows a space, and closes otherwise.
        guard last == "\"" || last == "'" else { return true }
        return before.dropLast().last?.isWhitespace == false
    }

    private func syncShadowBefore(_ text: String?, document: UUID?) {
        shadowDocumentID = document
        if let text {
            shadowBefore = text.count > 80 ? String(text.suffix(80)) : text
        } else {
            shadowBefore = ""
        }
    }

    private func readEditSnapshot(updateShadow: Bool = true) -> (context: EditContext?, before: String?, after: String?) {
        let proxy = textDocumentProxy
        guard proxy.selectedText?.isEmpty != false else { return (nil, nil, nil) }
        let before = proxy.documentContextBeforeInput
        guard before != nil || !proxy.hasText else { return (nil, nil, nil) }
        let after = proxy.documentContextAfterInput
        guard let docID = safeDocumentID(of: proxy) else {
            return (nil, before, after)
        }
        if updateShadow {
            syncShadowBefore(before, document: docID)
        }
        let ctx = EditContext(document: docID, before: (before ?? "").hashValue, after: after?.hashValue)
        return (ctx, before, after)
    }

    private var editContext: EditContext? {
        readEditSnapshot().context
    }

    private func clearPendingEdits() {
        typedWordDocument = nil
        swipedWord = nil
        lastAutocorrect = nil
        pendingAutocorrect = nil
        lastSpaceTapTime = .distantPast
        isShiftManual = false
    }

    private func resetEditingState() {
        historyTracker.reset()
        historyContext = nil
        suggestionContext = nil
        clearPendingEdits()
    }

    private func validateHistory() {
        if let historyContext, historyContext != editContext {
            resetEditingState()
        }
    }

    private func moveCursor(by offset: Int) {
        resetEditingState()
        shadowBefore = ""
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        updateAutoCapitalization()
        refreshSuggestions()
        refreshTopBar()
    }

    private func insertText(_ text: String) {
        // Ultra-fast single-character path: when field identity and selection state are already
        // cached (updated on viewWillAppear/textDidChange), call ONLY proxy.insertText(text) —
        // zero pre-insert and zero post-insert synchronous XPC round-trips!
        if text.count == 1, text != "\n",
           !cachedHasSelection,
           let docID = cachedTraitsDocID,
           shadowDocumentID == docID {
            clearPendingEdits()
            lastLocalMutationTime = CACurrentMediaTime()
            textDocumentProxy.insertText(text)
            let nextBefore = shadowBefore + text
            syncShadowBefore(nextBefore, document: docID)
            historyTracker.recordInsert(text)
            historyContext = EditContext(document: docID, before: nextBefore.hashValue, after: nil)
            return
        }

        let pre = readEditSnapshot()
        if let historyContext, historyContext != pre.context {
            resetEditingState()
        }
        clearPendingEdits()
        if text != "\n" { lastLocalMutationTime = CACurrentMediaTime() }
        textDocumentProxy.insertText(text)
        guard let original = pre.context else {
            resetEditingState()
            return
        }
        // Fast path for single-character typing: avoid a second synchronous 5-XPC
        // `readEditSnapshot()` round-trip right after `insertText`.
        let nextBefore = (pre.before ?? "") + text
        if pre.before != nil, text.count == 1, text != "\n" {
            syncShadowBefore(nextBefore, document: original.document)
            historyTracker.recordInsert(text)
            historyContext = EditContext(
                document: original.document,
                before: nextBefore.hashValue,
                after: pre.after?.hashValue
            )
            return
        }
        let post = readEditSnapshot(updateShadow: false)
        guard let context = post.context, original.document == context.document else {
            resetEditingState()
            return
        }
        // Prefer local shadow if the host app (e.g. Spotlight) hasn't reflected the insert yet.
        let bestBefore = (post.before == pre.before) ? nextBefore : (post.before ?? nextBefore)
        syncShadowBefore(bestBefore, document: original.document)
        historyTracker.recordInsert(text)
        historyContext = context
    }

    // A suggestion or history operation may outlive the text it was created for.
    @discardableResult
    private func replaceSuffix(_ old: String, with new: String, recording: Bool = true) -> Bool {
        guard let context = editContext,
              old.isEmpty || textDocumentProxy.documentContextBeforeInput?.hasSuffix(old) == true else {
            resetEditingState()
            return false
        }
        if context != historyContext { historyTracker.reset() }
        clearPendingEdits()
        for _ in old { textDocumentProxy.deleteBackward() }
        if !new.isEmpty { textDocumentProxy.insertText(new) }
        guard let updated = editContext, updated.document == context.document else {
            resetEditingState()
            return true
        }
        if recording { historyTracker.recordReplacement(of: old, with: new) }
        historyContext = updated
        return true
    }

    private func replayHistory(undo: Bool) {
        defer {
            refreshSuggestions()
            refreshTopBar()
        }
        guard let historyContext, historyContext == editContext else {
            resetEditingState()
            return
        }
        guard let edit = historyTracker.popEdit(undo: undo) else { return }
        replaceSuffix(edit.remove, with: edit.insert, recording: false)
        updateAutoCapitalization()
    }

    /// Trims a trailing space automatically inserted by a prediction tap or swipe word
    /// when the user immediately types `,`, `.`, `!`, or `?` (matching native iOS QuickType).
    private func insertPunctuation(_ mark: String) {
        if let autoCtx = autoSpaceContext, autoCtx == editContext,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           let prev = before.dropLast().last, !prev.isWhitespace {
            autoSpaceContext = nil
            replaceSuffix(" ", with: mark)
            updateAutoCapitalization()
            return
        }
        autoSpaceContext = nil
        insertKeyText(mark)
    }

    private func handleSpaceTap() {
        let now = Date()
        validateHistory()
        if settings.doubleSpacePeriod, historyContext != nil,
           now.timeIntervalSince(lastSpaceTapTime) < 0.32,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           let ending = before.dropLast().last, !ending.isWhitespace, !".,!?;:…".contains(ending) {
            replaceSuffix(" ", with: ". ")
            updateAutoCapitalization()
            return
        }

        if applyPendingAutocorrect(trailing: " ") {
            lastSpaceTapTime = now
            updateAutoCapitalization()
            return
        }

        insertText(" ")
        lastSpaceTapTime = now
        updateAutoCapitalization()
    }

    private func performBackspace() {
        validateHistory()
        if let auto = lastAutocorrect, historyContext != nil, historyTracker.canUndo,
           textDocumentProxy.documentContextBeforeInput?.hasSuffix(auto.corrected + auto.trailing) == true {
            AutocorrectEngine.shared.rememberWord(auto.original)
            replayHistory(undo: true)
            return
        }
        clearPendingEdits()
        lastLocalMutationTime = CACurrentMediaTime()
        let last = textDocumentProxy.documentContextBeforeInput?.last
        let context = editContext
        textDocumentProxy.deleteBackward()
        if let last, let context, let updated = editContext,
           updated.document == context.document, updated != context {
            historyTracker.recordDelete(String(last))
            historyContext = updated
        } else {
            resetEditingState()
        }
        updateAutoCapitalization()
        refreshSuggestions()
        refreshTopBar()
    }

    private func startBackspaceRepeat(for id: ObjectIdentifier) {
        stopBackspaceRepeat()
        backspaceOwner = id
        let document = safeDocumentID(of: textDocumentProxy)
        backspaceTask = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                // Allow a generous drag-left window to enter two-way scrub before repeat starts.
                try? await Task.sleep(for: .milliseconds(ticks == 0 ? 440 : 80))
                guard !Task.isCancelled, let self, self.backspaceOwner == id,
                      let live = self.activeSessions[id], live.mode == .backspaceRepeat,
                      self.safeDocumentID(of: self.textDocumentProxy) == document else { return }
                ticks += 1
                live.backspaceRepeatFired = true
                self.performBackspace()
                if ticks > 16 { self.performBackspace() }
            }
        }
    }

    private func stopBackspaceRepeat() {
        backspaceTask?.cancel()
        backspaceTask = nil
        backspaceOwner = nil
    }

    // MARK: - Two-Way Backspace Delete Scrubber (inspired by @peterdev934)
    private func startBackspaceScrub(for session: TouchSession, currentPoint: CGPoint) -> Bool {
        // With a selection, the first delete removes it and the rest would eat unselected text.
        guard textDocumentProxy.selectedText?.isEmpty != false else { return false }
        validateHistory()
        let snap = readEditSnapshot(updateShadow: false)
        let docID = safeDocumentID(of: textDocumentProxy)
        let before = (snap.before?.isEmpty == false)
            ? (snap.before ?? "")
            : ((docID != nil && shadowDocumentID == docID) ? shadowBefore : "")
        guard !before.isEmpty else { return false }

        let stops = BackspaceScrubBarView.buildStops(for: before)
        guard stops.count > 1 else { return false }

        stopBackspaceRepeat()
        hideCallout()
        guard let scrubRow = session.initialKey.superview else { return false }
        session.mode = .backspaceScrub
        session.initialKey.setPressed(false)
        backspaceScrubState = BackspaceScrubState(
            documentID: docID,
            beforeText: before,
            stops: stops,
            row: scrubRow
        )

        backspaceScrubBar.frame = scrubRow.frame
        backspaceScrubBar.applyTheme(isDark: isDarkTheme)
        backspaceScrubBar.isHidden = false
        backspaceScrubBar.layoutIfNeeded()
        keysSurface.bringSubviewToFront(backspaceScrubBar)
        if settings.enableHaptics {
            impactGenerator.impactOccurred(intensity: 0.45)
        }

        deletePreviewView.backgroundColor = isDarkTheme
            ? UIColor(white: 0.14, alpha: 0.94)
            : UIColor.white.withAlphaComponent(0.95)
        deletePreviewView.layer.borderColor = isDarkTheme
            ? UIColor.white.withAlphaComponent(0.22).cgColor
            : UIColor.black.withAlphaComponent(0.10).cgColor
        deletePreviewView.isHidden = false
        sheetContainer.bringSubviewToFront(deletePreviewView)

        UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            scrubRow.alpha = 0
            self.backspaceScrubBar.alpha = 1
            self.deletePreviewView.alpha = 1
            self.topBarContainer.alpha = 0
        }

        updateBackspaceScrub(for: session, currentPoint: currentPoint)
        return true
    }

    private func updateBackspaceScrub(for session: TouchSession, currentPoint: CGPoint) {
        guard var state = backspaceScrubState else { return }
        let dx = currentPoint.x - session.startPoint.x
        let scrubTravel = max(120, keysSurface.bounds.width * 0.72)
        let rawProgress = max(0, min(1, (-dx - 10) / scrubTravel))
        let maxIndex = max(0, state.stops.count - 1)
        let newIndex = max(0, min(maxIndex, Int(round(rawProgress * CGFloat(maxIndex)))))

        if newIndex != state.selectedStopIndex {
            state.selectedStopIndex = newIndex
            backspaceScrubState = state
            if settings.enableHaptics {
                impactGenerator.impactOccurred(intensity: 0.36)
            }
        }

        let deleteCount = state.selectedDeleteCount
        backspaceScrubBar.update(progress: rawProgress, stopCount: maxIndex, hasDeletion: deleteCount > 0)
        renderDeletePreview(beforeText: state.beforeText, deleteCount: deleteCount)
    }

    private func renderDeletePreview(beforeText: String, deleteCount: Int) {
        let dark = isDarkTheme
        let keepColor = dark ? UIColor.white.withAlphaComponent(0.86) : UIColor.black.withAlphaComponent(0.82)
        let strikeTextColor = dark ? UIColor.white.withAlphaComponent(0.45) : UIColor.black.withAlphaComponent(0.38)
        let hintColor = dark ? UIColor.white.withAlphaComponent(0.55) : UIColor.black.withAlphaComponent(0.50)

        guard deleteCount > 0 else {
            deletePreviewLabel.attributedText = NSAttributedString(
                string: "Release to keep",
                attributes: [.foregroundColor: hintColor, .font: UIFont.systemFont(ofSize: 13.5, weight: .medium)]
            )
            return
        }

        let chars = Array(beforeText)
        let safeDelete = min(deleteCount, chars.count)
        let splitIdx = chars.count - safeDelete
        let maxPreviewChars = 34
        let contextStart = max(0, splitIdx - max(6, maxPreviewChars - safeDelete))
        let prefixTruncated = contextStart > 0
        let keptSlice = (prefixTruncated ? "…" : "") + String(chars[contextStart..<splitIdx])
        let deletedSlice = String(chars[splitIdx...])

        let attr = NSMutableAttributedString(
            string: keptSlice,
            attributes: [.foregroundColor: keepColor, .font: UIFont.systemFont(ofSize: 14.5, weight: .regular)]
        )
        attr.append(NSAttributedString(
            string: deletedSlice,
            attributes: [
                .foregroundColor: strikeTextColor,
                .font: UIFont.systemFont(ofSize: 14.5, weight: .medium),
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: UIColor.systemRed
            ]
        ))
        deletePreviewLabel.attributedText = attr
    }

    private func finishBackspaceScrub(commit: Bool) {
        let state = backspaceScrubState
        backspaceScrubState = nil

        UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            state?.row.alpha = 1
            self.backspaceScrubBar.alpha = 0
            self.deletePreviewView.alpha = 0
            self.topBarContainer.alpha = 1
        } completion: { _ in
            guard self.backspaceScrubState == nil else { return }
            self.backspaceScrubBar.isHidden = true
            self.deletePreviewView.isHidden = true
        }

        guard commit, let state, state.selectedDeleteCount > 0,
              safeDocumentID(of: textDocumentProxy) == state.documentID else { return }

        let chars = Array(state.beforeText)
        let count = min(state.selectedDeleteCount, chars.count)
        guard count > 0 else { return }
        let deletedText = String(chars[(chars.count - count)...])
        // The caret or text may have moved since the preview was drawn. Hosts that never report
        // context are allowed through on the local shadow the preview came from.
        let live = textDocumentProxy.documentContextBeforeInput ?? ""
        guard live.isEmpty ? shadowBefore.hasSuffix(deletedText) : live.hasSuffix(deletedText) else { return }

        lastLocalMutationTime = CACurrentMediaTime()
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
        if shadowDocumentID == state.documentID && shadowBefore.hasSuffix(deletedText) {
            shadowBefore.removeLast(deletedText.count)
        }
        if let updated = editContext, updated.document == state.documentID {
            historyTracker.recordDelete(deletedText)
            historyContext = updated
        } else {
            resetEditingState()
        }
        pendingAutocorrect = nil
        lastAutocorrect = nil
        updateAutoCapitalization()
        refreshSuggestions()
        refreshTopBar()
    }

    private func scheduleDeferredRefresh() {
        guard !pendingRefreshScheduled else { return }
        pendingRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingRefreshScheduled = false
            self.cachedHasSelection = (self.textDocumentProxy.selectedText?.isEmpty == false)
            // When the top bar is hidden, skip suggestion UI work entirely so Spotlight/Messages stay silky fast.
            guard self.shouldShowTopBar else {
                if !self.isShiftManual && self.currentPage == .letters && self.shiftState != .capsLocked {
                    self.updateAutoCapitalization(usingBefore: self.shadowBefore)
                }
                return
            }
            self.refreshSuggestions()
            self.refreshTopBar()
        }
    }

    private func updateAutoCapitalization(usingBefore suppliedBefore: String? = nil) {
        guard currentPage == .letters, shiftState != .capsLocked, !isShiftManual else { return }
        refreshFieldTraitsIfNeeded()
        let type = cachedAutocapType
        let before = suppliedBefore ?? textDocumentProxy.documentContextBeforeInput ?? ""
        let capitalize: Bool
        switch type {
        case .none: capitalize = false
        case .allCharacters: capitalize = true
        case .words: capitalize = before.last?.isWhitespace != false
        default:
            capitalize = before.trimmingCharacters(in: .whitespaces).isEmpty ||
                before.hasSuffix("\n") || before.hasSuffix(". ") || before.hasSuffix("! ") || before.hasSuffix("? ")
        }
        setShiftStateInPlace(settings.autoCapitalize && capitalize ? .shifted : .lowercase)
    }

    private func refreshSuggestions() {
        pendingAutocorrect = nil
        let snap = readEditSnapshot(updateShadow: false)
        let docID = snap.context?.document ?? safeDocumentID(of: textDocumentProxy)
        if let docID {
            refreshFieldTraitsIfNeeded(docID: docID)
            if shadowDocumentID != docID || snap.before?.isEmpty == false || !textDocumentProxy.hasText {
                syncShadowBefore(snap.before, document: docID)
            }
        }
        if !isShiftManual && currentPage == .letters && shiftState != .capsLocked {
            updateAutoCapitalization(usingBefore: snap.before ?? "")
        }
        let context = snap.context
        if let swipedWord, let context, context == suggestionContext,
           snap.before?.hasSuffix(swipedWord) == true {
            return
        }
        swipedWord = nil
        suggestionContext = context
        let count = useFullPadLayout ? 5 : 3
        // Inside a word there is nothing safe to offer: a tap would replace only its first half.
        let insideWord = snap.after?.first?.isLetter == true && snap.before?.last?.isLetter == true
        var suggestions = insideWord
            ? Array(repeating: "", count: count)
            : suggestionEngine.suggestions(for: snap.before, maxCount: count)

        let autoIntensity = settings.effectiveAutocorrectIntensity
        let effectiveBefore = (snap.before?.isEmpty == false) ? snap.before : (shadowDocumentID == docID ? shadowBefore : snap.before)
        if autoIntensity != .off,
           typedWordDocument == docID,
           isAutocorrectAllowedForField(),
           snap.after?.first?.isLetter != true,
           let effectiveBefore, let currentWord = AutocorrectEngine.candidate(in: effectiveBefore) {
            if let fix = autocorrection(for: currentWord, in: effectiveBefore, intensity: autoIntensity) {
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

    /// One-time migration on free Personal Team builds so older saved configs that predate
    /// `.settings` expose the gear icon once, while still allowing users to unpin it later
    /// (long-pressing the top bar always reopens Quick Settings).
    private func ensureSettingsActionAccessible(_ target: inout KeyboardSettings) {
        guard !SharedStore.shared.isUsingAppGroup else { return }
        // Without an App Group the keyboard has no appearance control, so a stored `.dark` is only the old default.
        target.appearance = .system
        let migrationKey = "nativekey.migrated.settingsPin.v1"
        guard !SharedStore.shared.userDefaults.bool(forKey: migrationKey) else { return }
        SharedStore.shared.userDefaults.set(true, forKey: migrationKey)
        if target.leftPinnedActions.prefix(2).contains(.settings) ||
            target.rightPinnedActions.prefix(2).contains(.settings) {
            return
        }
        target.leftPinnedActions.removeAll { $0 == .settings }
        target.rightPinnedActions.removeAll { $0 == .settings }
        if target.rightPinnedActions.count < 2 {
            target.rightPinnedActions.append(.settings)
        } else {
            target.rightPinnedActions.insert(.settings, at: 1)
        }
        SharedStore.shared.saveSettings(target)
    }

    @objc private func handleTopBarLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        if settings.enableHaptics {
            impactGenerator.impactOccurred(intensity: 0.50)
        }
        toggleDrawer(.settings)
    }

    private func refreshTopBar() {
        topBarView.update(
            mode: settings.topBarMode,
            showingPredictions: showingPredictions,
            leftActions: settings.leftPinnedActions,
            rightActions: settings.rightPinnedActions,
            suggestions: currentSuggestions,
            highlightedSuggestionIndex: pendingAutocorrect != nil ? 1 : nil,
            maxSuggestions: useFullPadLayout ? 5 : 3,
            showFloatToggle: isRegularPad,
            isFloating: isFloatingPadMode,
            bubbleActions: settings.bubbleTopBarActions,
            showSettingsInPredictions: drawerMode == .settings,
            isDark: isDarkTheme,
            clipboardCount: clipboardStore.items.count,
            canUndo: historyTracker.canUndo,
            canRedo: historyTracker.canRedo,
            isClipboardActive: drawerMode == .clipboard,
            isEmojiActive: drawerMode == .emoji,
            isSettingsActive: drawerMode == .settings
        )
    }

    // MARK: - Key Preview Callout (ALL keys!) & Long-Press Alternatives
    private func showCallout(for keyView: KeyboardGlassKeyView, showFlickHint: String?) {
        guard settings.enableKeyPopups else { return }
        calloutKey = keyView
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
        keyCalloutView.layer.shadowPath = UIBezierPath(roundedRect: keyCalloutView.bounds, cornerRadius: cornerR).cgPath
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
        calloutKey = nil
        keyCalloutView.isHidden = true
    }

    private func scheduleModeSwitchSettingsPress(for session: TouchSession) {
        cancelLongPress()
        let id = session.id
        longPressOwner = id
        longPressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.longPressOwner == id,
                  let live = self.activeSessions[id], !live.committed,
                  live.mode == .pending else { return }
            live.mode = .longPressPopup
            self.hideCallout()
            live.initialKey.setPressed(false)
            if self.settings.enableHaptics {
                self.impactGenerator.impactOccurred(intensity: 0.50)
            }
            self.toggleDrawer(.settings)
        }
    }

    private func scheduleLongPress(for session: TouchSession) {
        cancelLongPress()
        guard !session.currentKey.spec.alternatives.isEmpty else { return }
        let id = session.id
        longPressOwner = id
        longPressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self, self.longPressOwner == id,
                  let live = self.activeSessions[id], !live.committed,
                  live.mode == .pending else { return }
            live.mode = .longPressPopup
            self.presentAlternatives(for: live.currentKey)
        }
    }

    private func cancelLongPress() {
        longPressTask?.cancel()
        longPressTask = nil
        longPressOwner = nil
    }

    private func presentAlternatives(for keyView: KeyboardGlassKeyView) {
        dismissAlternatives()
        hideCallout()

        let alts = keyView.spec.alternatives
        let itemWidth: CGFloat = alts.contains(where: { $0.count > 2 }) ? 52 : 36
        let stripWidth = min(CGFloat(alts.count) * itemWidth + 12, view.bounds.width - 12)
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
            button.layer.cornerRadius = 8
            button.addAction(UIAction { [weak self] _ in self?.insertAlternate(alt) }, for: .touchUpInside)
            stack.addArrangedSubview(button)
            alternateButtons.append(button)
        }

        popup.addSubview(stack)
        view.addSubview(popup)
        alternatePopupView = popup
    }

    private func insertAlternate(_ text: String) {
        dismissAlternatives()
        insertKeyText(text)
        if shiftState == .shifted { setShiftStateInPlace(.lowercase) }
        refreshSuggestions()
        refreshTopBar()
    }

    /// Slide-to-select, as on the system keyboard: the nearest option above the finger lights up.
    private func highlightAlternate(at point: CGPoint) {
        guard let popup = alternatePopupView, !alternateButtons.isEmpty else { return }
        let fraction = (point.x - popup.frame.minX) / max(1, popup.frame.width)
        let index = max(0, min(alternateButtons.count - 1, Int(fraction * CGFloat(alternateButtons.count))))
        let next = point.y < popup.frame.maxY + 70 ? index : nil
        guard next != highlightedAlternate else { return }
        highlightedAlternate = next
        for (i, button) in alternateButtons.enumerated() {
            button.backgroundColor = i == next ? UIColor.systemBlue.withAlphaComponent(0.55) : .clear
        }
    }

    private func dismissAlternatives() {
        alternateButtons.removeAll()
        highlightedAlternate = nil
        alternatePopupView?.removeFromSuperview()
        alternatePopupView = nil
    }

    // MARK: - iPad Floating Gestures
    @objc private func handlePinchFloating(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed,
              isFloatingPadMode ? gesture.scale > 1.25 : gesture.scale < 0.75 else { return }
        gesture.state = .cancelled
        cancelActiveTouches()
        // The second finger committed the key under the first one.
        if Date().timeIntervalSince(lastRollover) < 1 { performBackspace() }
        toggleFloating()
    }

    private func toggleFloating() {
        settings.iPadFloatingMode.toggle()
        SharedStore.shared.saveSettings(settings)
        applySheetGeometry()
        applyTheme()
        rebuildKeys()
        refreshSuggestions()
        refreshTopBar()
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
        cancelActiveTouches()
        drawerMode = (drawerMode == mode) ? .none : mode
        clipboardStatusMessage = nil
        keysSurface.isHidden = (drawerMode != .none)
        clipboardDrawer.isHidden = (drawerMode != .clipboard)
        emojiDrawer.isHidden = (drawerMode != .emoji)
        settingsDrawer.isHidden = (drawerMode != .settings)
        applyHeightConstraint()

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
        } else if drawerMode == .settings {
            settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        }
        refreshTopBar()
    }

    private func copyLocally(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true]
        )
        let saved = clipboardStore.add(text, sourceNote: "Copied")
        clipboardStatusMessage = saved ? "Copied to clipboard history." : "Copied. Clip may be too large or history is full."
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
            let saved = clipboardStore.add(text, sourceNote: "Clipboard")
            clipboardStatusMessage = silent ? nil : (saved
                ? "Saved current clipboard locally."
                : "Clip may be too large, or unpin a clip first.")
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
        defer {
            refreshSuggestions()
            refreshTopBar()
        }
        if textDocumentProxy.selectedText?.isEmpty == false {
            insertText(suggestion + " ")
            updateAutoCapitalization()
            return
        }
        guard let suggestionContext, suggestionContext == editContext,
              currentSuggestions.contains(suggestion) else {
            resetEditingState()
            return
        }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let old = swipedWord ?? SuggestionEngine.extractCurrentWord(from: before)
        if let pending = pendingAutocorrect, old == pending.original,
           suggestion == "“\(pending.original)”" {
            AutocorrectEngine.shared.rememberWord(old)
            insertText(" ")
            autoSpaceContext = editContext
        } else {
            let space = old.isEmpty && needsSpaceBeforeWord(in: before) ? " " : ""
            replaceSuffix(old, with: space + suggestion + " ")
            autoSpaceContext = editContext
        }
        updateAutoCapitalization()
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
            replayHistory(undo: true)
        case .redo:
            replayHistory(undo: false)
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
                copyLocally(selected)
            } else if let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty {
                let word = SuggestionEngine.extractCurrentWord(from: before)
                if !word.isEmpty {
                    copyLocally(word)
                }
            }
        case .selectAll:
            if let before = textDocumentProxy.documentContextBeforeInput {
                moveCursor(by: -before.count)
            }
        case .cursorLeft:
            moveCursor(by: -1)
        case .cursorRight:
            moveCursor(by: 1)
        case .emoji:
            toggleDrawer(.emoji)
        case .predictions:
            showingPredictions.toggle()
            refreshTopBar()
        case .settings:
            toggleDrawer(.settings)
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
        let updated = clipboardStore.togglePin(item)
        let status = updated ? nil : "Pin limit reached. Unpin a clip first."
        clipboardDrawer.update(items: clipboardStore.items, isDark: isDarkTheme, hasFullAccess: hasFullAccess, statusMessage: status)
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
        refreshSuggestions()
        refreshTopBar()
    }

    func emojiDrawerDidTapBackspace() {
        performBackspace()
    }

    func emojiDrawerDidClose() {
        toggleDrawer(.emoji)
    }

    // MARK: - SettingsDrawerDelegate
    func settingsDrawerDidChangeAutocorrectIntensity(_ intensity: AutocorrectIntensity) {
        settings.autocorrectIntensity = intensity
        settings.enableAutocorrect = (intensity != .off)
        SharedStore.shared.saveSettings(settings)
        refreshSuggestions()
        refreshTopBar()
    }

    func settingsDrawerDidChangeTopBarMode(_ mode: TopBarDisplayMode) {
        settings.topBarMode = mode
        showingPredictions = false
        SharedStore.shared.saveSettings(settings)
        refreshTopBar()
    }

    func settingsDrawerDidSetShortcutPlacement(_ action: TopBarAction, placement: ShortcutPlacement) {
        settings.leftPinnedActions.removeAll { $0 == action }
        settings.rightPinnedActions.removeAll { $0 == action }
        switch placement {
        case .off:
            break
        case .left:
            settings.leftPinnedActions.append(action)
        case .right:
            settings.rightPinnedActions.append(action)
        }
        SharedStore.shared.saveSettings(settings)
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        refreshTopBar()
    }

    func settingsDrawerDidToggleAutoCapitalize(_ enabled: Bool) {
        settings.autoCapitalize = enabled
        SharedStore.shared.saveSettings(settings)
        updateAutoCapitalization()
    }

    func settingsDrawerDidToggleDoubleSpacePeriod(_ enabled: Bool) {
        settings.doubleSpacePeriod = enabled
        SharedStore.shared.saveSettings(settings)
    }

    func settingsDrawerDidToggleKeyPopups(_ enabled: Bool) {
        settings.enableKeyPopups = enabled
        SharedStore.shared.saveSettings(settings)
    }

    func settingsDrawerDidToggleHaptics(_ enabled: Bool) {
        settings.enableHaptics = enabled
        SharedStore.shared.saveSettings(settings)
    }

    func settingsDrawerDidToggleCommaAndPeriod(_ enabled: Bool) {
        settings.showCommaAndPeriod = enabled
        SharedStore.shared.saveSettings(settings)
        rebuildKeys()
    }

    func settingsDrawerDidToggleKeyFlicks(_ enabled: Bool) {
        settings.enableKeyFlicks = enabled
        SharedStore.shared.saveSettings(settings)
        refreshKeyColorsAndLabels()
    }

    func settingsDrawerDidToggleSymbolFlickHints(_ enabled: Bool) {
        settings.showSymbolFlickHints = enabled
        SharedStore.shared.saveSettings(settings)
        refreshKeyColorsAndLabels()
    }

    func settingsDrawerDidToggleShowTopBar(_ enabled: Bool) {
        settings.showTopBar = enabled
        SharedStore.shared.saveSettings(settings)
        applyHeightConstraint()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        refreshTopBar()
    }

    func settingsDrawerDidToggleBubbleTopBar(_ enabled: Bool) {
        settings.bubbleTopBarActions = enabled
        SharedStore.shared.saveSettings(settings)
        refreshTopBar()
    }

    func settingsDrawerDidClose() {
        toggleDrawer(.settings)
    }
}
