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
/// - Crisp key preview callout for character keys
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
        case modeMenu
        case backspaceRepeat
        case backspaceScrub
    }

    private enum ModeMenuItem: Equatable {
        case settings
        case oneHanded(OneHandedMode)
    }

    private struct BackspaceScrubState {
        let documentID: UUID?
        let beforeText: String
        let stops: [Int]
        let row: UIView
        var selectedStopIndex: Int = 0
        var didSelect = false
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
        var pointTimes: [Double]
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
            self.pointTimes = [self.startTime * 1000.0]
            self.lastScrubX = point.x
        }
    }

    // MARK: - State
    private var settings: KeyboardSettings = SharedStore.shared.loadSettings()
    private lazy var clipboardStore = ClipboardStore() // Decodes the whole history, so only when it is needed.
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
    /// The host's visible text around the caret, kept in memory only.
    private struct EditContext: Equatable {
        let document: UUID
        let before: String
        let after: Int?

        /// Hosts report different amounts of text before the caret, and the fast path keeps 80 characters,
        /// so compare the part both sides have.
        static func == (a: Self, b: Self) -> Bool {
            a.document == b.document && a.after == b.after && a.before.isEmpty == b.before.isEmpty &&
                (a.before.hasSuffix(b.before) || b.before.hasSuffix(a.before))
        }
    }

    private var historyContext: EditContext?
    private var suggestionContext: EditContext?
    private var autoSpaceContext: EditContext?
    private var swipedWord: String?
    /// The word at the caret was typed from its first letter, so letters after the caret are another word.
    private var typedFromWordStart = false
    /// A digit or symbol was typed since its page opened, so Space returns to letters.
    private var typedOnPage = false
    private var activeSessions: [ObjectIdentifier: TouchSession] = [:]
    // Cached per-field traits & spell-check results eliminate synchronous XPC/UITextChecker stalls per keystroke.
    private static let documentIdentifierSelector = NSSelectorFromString("documentIdentifier")
    private var cachedTraitsDocID: UUID?
    private var cachedHasSelection: Bool = false
    private var cachedAutocorrectAllowed: Bool = true
    private var cachedIsSensitiveField: Bool = false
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
    private let oneHandedExpandButton = UIButton(type: .system)
    // Drawers are most of the keyboard's views and memory, so each is built on demand and dropped on memory warnings.
    private var clipboardDrawerStorage: ClipboardDrawerView?
    private var emojiDrawerStorage: EmojiDrawerView?
    private var settingsDrawerStorage: SettingsDrawerView?
    private var clipboardDrawer: ClipboardDrawerView {
        if let existing = clipboardDrawerStorage { return existing }
        let drawer = install(ClipboardDrawerView()) { $0.delegate = self }
        clipboardDrawerStorage = drawer
        return drawer
    }
    private var emojiDrawer: EmojiDrawerView {
        if let existing = emojiDrawerStorage { return existing }
        let drawer = install(EmojiDrawerView()) { $0.delegate = self }
        emojiDrawerStorage = drawer
        return drawer
    }
    private var settingsDrawer: SettingsDrawerView {
        if let existing = settingsDrawerStorage { return existing }
        let drawer = install(SettingsDrawerView()) { $0.delegate = self }
        settingsDrawerStorage = drawer
        return drawer
    }
    private var openDrawer: UIView?
    private var pasteboardWarmupWorkItem: DispatchWorkItem?
    private let backspaceScrubBar = BackspaceScrubBarView()
    private let deletePreviewView = UIView()
    private let deletePreviewLabel = UILabel()
    private var backspaceScrubState: BackspaceScrubState?
    private let swipeTrailLayer = CAShapeLayer()

    private var heightConstraint: NSLayoutConstraint?
    private var topBarHeightConstraint: NSLayoutConstraint?
    private var topBarTopConstraint: NSLayoutConstraint?
    private var keysBottomConstraint: NSLayoutConstraint?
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
    private var shadowAfter: Int?
    private var keyCentersByChar: [Character: CGPoint] = [:]
    private var keyFramesByChar: [Character: CGRect] = [:]
    private var currentWordTaps: [ContextAutocorrectEngine.TouchTap] = []
    private var averageLetterKeyWidth: CGFloat = 34
    private var rowContainers: [UIView] = []
    private var builtRows: [[KeySpec]] = []
    private var builtFullPadLayout = false
    private var laidOutSize: CGSize = .zero
    private var heightWidth: CGFloat = 0
    private let spellChecker = UITextChecker()
    private var lastRollover: (session: TouchSession?, deleted: String?) = (nil, nil)

    // Key preview callout (character keys) & long-press alternates
    private let keyCalloutView = UIView()
    private let keyCalloutLabel = UILabel()
    private let keyCalloutSubLabel = UILabel()
    private var cachedCalloutSize: CGSize = .zero
    private var cachedCalloutHasHint: Bool = false
    private var cachedCalloutCompactFont: Bool? = nil
    private let calloutFontRegular = UIFont.systemFont(ofSize: 32, weight: .regular)
    private let calloutFontCompact = UIFont.systemFont(ofSize: 28, weight: .regular)
    private var alternatePopupView: UIView?
    private var alternateLabels: [UILabel] = []
    private var highlightedAlternate: Int?
    private var modeMenuView: UIView?
    private var modeMenuTargets: [(item: ModeMenuItem, view: UIView)] = []
    private var highlightedModeMenuItem: ModeMenuItem?
    private weak var calloutKey: KeyboardGlassKeyView?
    private var shownReturnLabel: String?
    private var longPressTask: Task<Void, Never>?
    private var longPressOwner: ObjectIdentifier?
    private var backspaceTask: Task<Void, Never>?
    private var backspaceOwner: ObjectIdentifier?

    private func triggerHaptic(scale: CGFloat = 1.0) {
        guard settings.enableHaptics else { return }
        let level = min(1.0, max(0.15, settings.hapticIntensity))
        let intensity = min(1.0, max(0.12, CGFloat(level) * scale))
        let generator: UIImpactFeedbackGenerator
        if level < 0.40 {
            generator = softImpactGenerator
        } else if level > 0.72 {
            generator = mediumImpactGenerator
        } else {
            generator = impactGenerator
        }
        generator.impactOccurred(intensity: intensity)
    }

    private func settingsDrawerHaptic() {
        triggerHaptic(scale: 1.0)
    }

    private var lastHapticSliderStep: Int = -1
    private var settingsDirty: Bool = false

    private func flushPendingSettingsIfNeeded() {
        guard settingsDirty else { return }
        settingsDirty = false
        SharedStore.shared.saveSettings(settings)
    }

    private let softImpactGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .clear
        inputView?.backgroundColor = .clear
        inputView?.allowsSelfSizing = true

        setupSheet()
        setupTopBar()
        setupKeysSurface()
        setupCallout()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: KeyboardViewController, _) in
            controller.applyTheme()
            controller.refreshKeyColorsAndLabels()
            controller.refreshTopBar()
        }
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (controller: KeyboardViewController, _) in
            controller.applyHeightConstraint()
        }

        // Load dictionaries and the neural swipe model off the main thread in staggered `.utility`
        // passes so launch rendering never competes for CPU or hits a Jetsam spike inside Messages/X.
        suggestionEngine.usesDictionary = false
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.dictionaryDidLoad(AutocorrectEngine.shared)
            _ = BigramLanguageModel.shared
            try? await Task.sleep(for: .milliseconds(500))
            _ = NeuralSwipeEngine.shared
        }

        ensureSettingsActionAccessible(&settings)
        applyHeightConstraint()
        applyTheme()
        rebuildKeys() // Guarantee the very first rendered frame is never a blank glass slab.
    }

    private func dictionaryDidLoad(_ engine: AutocorrectEngine) {
        autocorrectEngine = engine
        suggestionEngine.usesDictionary = true
        scheduleDeferredRefresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        flushPendingSettingsIfNeeded()
        var newSettings = SharedStore.shared.loadSettings()
        ensureSettingsActionAccessible(&newSettings)
        // Start on the keys, not on a drawer or page left over from the previous field.
        if drawerMode != .none { toggleDrawer(drawerMode) }
        let startPage: KeyboardPage = textDocumentProxy.keyboardType == .numbersAndPunctuation ? .numbers : .letters
        let needsRebuild = keyViews.isEmpty || currentPage != startPage ||
            newSettings.showCommaAndPeriod != settings.showCommaAndPeriod ||
            newSettings.showNumberRow != settings.showNumberRow ||
            newSettings.showTopBar != settings.showTopBar ||
            newSettings.leftSpaceSideKey != settings.leftSpaceSideKey ||
            newSettings.rightSpaceSideKey != settings.rightSpaceSideKey ||
            newSettings.customSpaceButton != settings.customSpaceButton ||
            newSettings.iPadFloatingMode != settings.iPadFloatingMode
        if newSettings.oneHandedMode != settings.oneHandedMode ||
            newSettings.keyboardHeightScale != settings.keyboardHeightScale ||
            newSettings.numberRowHeightScale != settings.numberRowHeightScale {
            laidOutSize = .zero
        }
        settings = newSettings
        currentPage = startPage
        showingPredictions = false
        invalidateFieldTraitsCache()
        refreshFieldTraitsIfNeeded()
        inputModeButton.isHidden = !needsInputModeSwitchKey
        clipboardStatusMessage = nil
        if settings.enableHaptics {
            let level = settings.hapticIntensity
            if level < 0.40 {
                softImpactGenerator.prepare()
            } else if level > 0.72 {
                mediumImpactGenerator.prepare()
            } else {
                impactGenerator.prepare()
            }
        }
        applyHeightConstraint()
        applyTheme()
        keysSurface.isHidden = (drawerMode != .none)
        keysSurface.alpha = 1
        topBarContainer.alpha = 1
        if needsRebuild {
            rebuildKeys()
        } else {
            refreshKeyColorsAndLabels()
        }
        updateAutoCapitalization()
        refreshSuggestions()
        refreshTopBar()

        // Defer pasteboard XPC off `viewWillAppear` so slow `pasteboardd` responses inside Messages
        // or third-party hosts can never stall or watchdog-kill keyboard presentation.
        pasteboardWarmupWorkItem?.cancel()
        if settings.autoCaptureClipboard && hasFullAccess {
            let item = DispatchWorkItem { [weak self] in
                guard let self,
                      self.view.window != nil,
                      self.settings.autoCaptureClipboard,
                      self.hasFullAccess else { return }
                self.refreshFieldTraitsIfNeeded()
                guard !self.cachedIsSensitiveField else { return }
                let key = "nativekey.lastCapturedChangeCount", count = UIPasteboard.general.changeCount
                if SharedStore.shared.userDefaults.integer(forKey: key) != count {
                    SharedStore.shared.userDefaults.set(count, forKey: key)
                    self.captureCurrentPasteboard(silent: true)
                }
            }
            pasteboardWarmupWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Self-healing guard against blank/disappeared keyboards after host transitions or reloads.
        if drawerMode == .none {
            keysSurface.isHidden = false
            keysSurface.alpha = 1
            topBarContainer.alpha = 1
        }
        if keyViews.isEmpty {
            applyHeightConstraint()
            applyTheme()
            rebuildKeys()
        } else if keysSurface.bounds.width > 10 && keysSurface.bounds.height > 10 &&
                    keysSurface.bounds.size != laidOutSize {
            layoutKeyFrames()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        flushPendingSettingsIfNeeded()
        pasteboardWarmupWorkItem?.cancel()
        pasteboardWarmupWorkItem = nil
        dismissModeMenu()
        dismissAlternatives()
        hideCallout()
        swipeTrailLayer.removeAnimation(forKey: "fadeTrail")
        swipeTrailLayer.path = nil
        swipeTrailLayer.opacity = 0
        resetEditingState()
        autocorrectEngine?.clearSessionIgnores()
        cancelActiveTouches()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        spellCheckCache.removeAll(keepingCapacity: false)
        autocorrectEngine?.clearSessionIgnores()
        // Release closed drawers (UITableView / Emoji UICollectionView / CoreText caches) to stay
        // comfortably below iOS keyboard extension Jetsam limits in heavy hosts like Messages.
        if drawerMode != .clipboard, let drawer = clipboardDrawerStorage {
            drawer.removeFromSuperview()
            clipboardDrawerStorage = nil
        }
        if drawerMode != .emoji, let drawer = emojiDrawerStorage {
            drawer.removeFromSuperview()
            emojiDrawerStorage = nil
        }
        if drawerMode != .settings, let drawer = settingsDrawerStorage {
            drawer.removeFromSuperview()
            settingsDrawerStorage = nil
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if isRegularPad, view.bounds.width != heightWidth { applyHeightConstraint() } // iPad rotation changes no trait.
        if inputModeButton.isHidden == needsInputModeSwitchKey {
            inputModeButton.isHidden = !needsInputModeSwitchKey
            if !settings.showTopBar { applyHeightConstraint() }
        }
        if keyViews.isEmpty {
            rebuildKeys()
        } else if keysSurface.bounds.width > 10 && keysSurface.bounds.height > 10 &&
                    keysSurface.bounds.size != laidOutSize {
            layoutKeyFrames()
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
           isOwnEditRecent {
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
            self.finishHeldCharacters()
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

        oneHandedExpandButton.isHidden = true
        oneHandedExpandButton.accessibilityLabel = "Expand Keyboard"
        oneHandedExpandButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.settings.oneHandedMode = .center
            SharedStore.shared.saveSettings(self.settings)
            self.laidOutSize = .zero
            self.layoutKeyFrames()
            self.keysSurface.setNeedsLayout()
        }, for: .touchUpInside)
        sheetContainer.addSubview(oneHandedExpandButton)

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

        let keysBottom = keysSurface.bottomAnchor.constraint(equalTo: sheetContainer.bottomAnchor, constant: -2)
        keysBottomConstraint = keysBottom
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
            keysBottom
        ])
    }

    private func install<Drawer: UIView>(_ drawer: Drawer, setDelegate: (Drawer) -> Void) -> Drawer {
        setDelegate(drawer)
        drawer.translatesAutoresizingMaskIntoConstraints = false
        drawer.isHidden = true
        sheetContainer.insertSubview(drawer, belowSubview: floatingDragHandle)
        NSLayoutConstraint.activate([
            drawer.topAnchor.constraint(equalTo: topBarContainer.bottomAnchor),
            drawer.leadingAnchor.constraint(equalTo: topBarContainer.leadingAnchor),
            drawer.trailingAnchor.constraint(equalTo: topBarContainer.trailingAnchor),
            drawer.bottomAnchor.constraint(equalTo: keysSurface.bottomAnchor)
        ])
        return drawer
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

        keyCalloutLabel.font = .systemFont(ofSize: 32, weight: .regular)
        keyCalloutLabel.textAlignment = .center
        keyCalloutView.addSubview(keyCalloutLabel)

        keyCalloutSubLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        keyCalloutSubLabel.textAlignment = .center
        keyCalloutView.addSubview(keyCalloutSubLabel)

        view.addSubview(keyCalloutView)
    }

    // MARK: - Sizing & Theme
    private var isRegularPad: Bool { traitCollection.userInterfaceIdiom == .pad }
    private var isFloatingPadMode: Bool { isRegularPad && settings.iPadFloatingMode }
    /// iOS's own small floating window is too narrow for the full layout.
    private var useFullPadLayout: Bool { isRegularPad && !settings.iPadFloatingMode && !(1..<400 ~= view.bounds.width) }

    private var isDarkTheme: Bool {
        switch settings.appearance {
        case .dark: return true
        case .light: return false
        case .system:
            // iOS sets this trait for fields that ask for a dark keyboard too. `keyboardAppearance` goes stale
            // after Home and reopen, which drew white keys on a light keyboard.
            return traitCollection.userInterfaceStyle == .dark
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
            keysBottomConstraint?.constant = -15 // The handle must not cover the bottom of Space.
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
            floatingDragHandle.isHidden = true
            keysBottomConstraint?.constant = -2
        }
        sheetContainer.bringSubviewToFront(floatingDragHandle)
    }

    private var shouldShowTopBar: Bool {
        // Hide suggestions & tab bar completely while Settings is open so it uses the full sheet height.
        if drawerMode == .settings { return !inputModeButton.isHidden }
        // Respect Show Top Bar even inside Clipboard/Emoji drawers; keep the bar only if iOS needs its globe key.
        return settings.showTopBar || !inputModeButton.isHidden
    }

    private func applyHeightConstraint(forceHostResize: Bool = false) {
        heightWidth = view.bounds.width
        let barVisible = shouldShowTopBar
        // Third-party apps like X and Instagram wrap our view in a rounded glass capsule with zero
        // extra top inset. Reserve breathing room when the top bar is hidden so keys & drawer headers
        // clear the curved top corners cleanly in every host app.
        let noBarTopPad: CGFloat = !barVisible
            ? (traitCollection.verticalSizeClass == .compact ? 8 : 14)
            : 0
        topBarContainer.isHidden = !barVisible
        // Switched off (or inside Settings) but needed for its globe: show only that.
        topBarView.alpha = (drawerMode == .settings || !settings.showTopBar) ? 0 : 1
        topBarHeightConstraint?.constant = barVisible ? 40 : 0
        topBarTopConstraint?.constant = barVisible ? 4 : noBarTopPad

        // A landscape iPhone is short, so use the system keyboard's compact height there.
        // Wide iPads get taller keys, as on the system keyboard. Floating adds room for its handle.
        let baseKeysHeight: CGFloat = isFloatingPadMode ? 227 : useFullPadLayout ? (view.bounds.width > 1000 ? 340 : 260) : (traitCollection.verticalSizeClass == .compact ? 166 : 214)
        let scaledKeysHeight = round(baseKeysHeight * CGFloat(settings.keyboardHeightScale))
        let baseExtraNum: CGFloat = traitCollection.verticalSizeClass == .compact ? 40 : (useFullPadLayout ? 56 : 55)
        // Keep the same total height across `.letters`, `.numbers`, `.symbols`, and drawers so
        // switching pages never jumps or stretches keys vertically.
        let extraNumberRow: CGFloat = settings.showNumberRow ? round(baseExtraNum * CGFloat(settings.numberRowHeightScale) * CGFloat(settings.keyboardHeightScale)) : 0
        let wantsBarSpace = settings.showTopBar || barVisible
        let targetHeight: CGFloat = scaledKeysHeight + extraNumberRow + (wantsBarSpace ? 40 : noBarTopPad)
        if let existing = heightConstraint {
            existing.constant = targetHeight
        } else {
            let constraint = view.heightAnchor.constraint(equalToConstant: targetHeight)
            constraint.priority = .init(999)
            constraint.isActive = true
            heightConstraint = constraint
        }
        if view.bounds.width > 0 {
            preferredContentSize = CGSize(width: view.bounds.width, height: targetHeight)
        }
        if forceHostResize {
            view.setNeedsUpdateConstraints()
            view.setNeedsLayout()
            inputView?.invalidateIntrinsicContentSize()
            inputView?.setNeedsLayout()
            view.superview?.setNeedsLayout()
            view.layoutIfNeeded()
        }
        applySheetGeometry()
    }

    private var activeOneHandedMode: OneHandedMode {
        (!isRegularPad && traitCollection.verticalSizeClass != .compact) ? settings.oneHandedMode : .center
    }

    private func applyTheme() {
        let dark = isDarkTheme
        view.overrideUserInterfaceStyle = dark ? .dark : .light
        floatingDragPill.backgroundColor = UIColor.label.withAlphaComponent(0.32)
        inputModeButton.tintColor = dark ? .white : .black
        oneHandedExpandButton.tintColor = dark
            ? UIColor.white.withAlphaComponent(0.46)
            : UIColor.black.withAlphaComponent(0.34)
        if isFloatingPadMode {
            sheetContainer.backgroundColor = dark
                ? UIColor(red: 0.08, green: 0.09, blue: 0.08, alpha: 0.62)
                : UIColor(white: 0.84, alpha: 0.80)
            sheetRimLayer.strokeColor = dark
                ? UIColor.white.withAlphaComponent(0.18).cgColor
                : UIColor.white.withAlphaComponent(0.75).cgColor
            if #available(iOS 26.0, *), let glassView = sheetGlassView {
                let effect = UIGlassEffect(style: .regular)
                effect.tintColor = dark ? UIColor(white: 0.08, alpha: 0.42) : UIColor(white: 0.74, alpha: 0.80) // Dark enough to see white keys on.
                glassView.effect = effect
            }
        } else {
            // The system backdrop follows the host. A forced theme needs its own, or key text is unreadable.
            let matchesBackdrop = settings.appearance == .system || dark == (traitCollection.userInterfaceStyle == .dark)
            // iOS drops touches where a keyboard draws nothing, so a fully clear sheet loses every tap between keys.
            sheetContainer.backgroundColor = matchesBackdrop ? UIColor(white: dark ? 0 : 1, alpha: 0.02) : UIColor(white: dark ? 0.12 : 0.84, alpha: 0.96)
            sheetRimLayer.strokeColor = UIColor.clear.cgColor
        }

        keyCalloutView.backgroundColor = dark
            ? UIColor(white: 0.24, alpha: 0.96)
            : UIColor(white: 0.99, alpha: 0.98)
        keyCalloutView.layer.borderColor = dark
            ? UIColor.white.withAlphaComponent(0.18).cgColor
            : UIColor.black.withAlphaComponent(0.10).cgColor
        keyCalloutLabel.textColor = dark ? .white : .label
        keyCalloutSubLabel.textColor = dark ? UIColor.white.withAlphaComponent(0.58) : .secondaryLabel
        swipeTrailLayer.strokeColor = dark
            ? UIColor.white.withAlphaComponent(0.65).cgColor
            : UIColor.systemBlue.withAlphaComponent(0.65).cgColor

        backspaceScrubBar.applyTheme(isDark: dark)
        deletePreviewView.backgroundColor = dark
            ? UIColor(white: 0.14, alpha: 0.94)
            : UIColor.white.withAlphaComponent(0.95)
        deletePreviewView.layer.borderColor = dark
            ? UIColor.white.withAlphaComponent(0.22).cgColor
            : UIColor.black.withAlphaComponent(0.10).cgColor
        if drawerMode == .clipboard, let drawer = clipboardDrawerStorage {
            drawer.update(
                items: clipboardStore.items,
                isDark: dark,
                hasFullAccess: hasFullAccess,
                statusMessage: clipboardStatusMessage
            )
        } else if drawerMode == .settings, let drawer = settingsDrawerStorage {
            drawer.update(settings: settings, isDark: dark)
        } else if drawerMode == .emoji, let drawer = emojiDrawerStorage {
            drawer.applyTheme(isDark: dark)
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
                showNumberRow: settings.showNumberRow,
                returnLabel: ret.label,
                returnSystemImage: ret.image
            )
        }
        return KeyboardLayoutData.rows(
            for: currentPage,
            shiftState: shiftState,
            showCommaAndPeriod: settings.showCommaAndPeriod,
            showNumberRow: settings.showNumberRow,
            leftSpaceAction: settings.showTopBar ? .comma : settings.leftSpaceSideKey,
            rightSpaceAction: settings.showTopBar ? .period : settings.rightSpaceSideKey,
            customSpaceButton: settings.customSpaceButton,
            returnLabel: ret.label,
            returnSystemImage: ret.image
        )
    }

    private func visibleFlickLabel(for spec: KeySpec) -> String? {
        guard settings.enableKeyFlicks, let flick = spec.flickLabel else { return nil }
        let isDigitFlick = flick.count == 1 && (flick.first?.isNumber == true)
        // With a dedicated top number row, omit redundant 1–0 micro-labels on Q–P.
        if settings.showNumberRow && isDigitFlick {
            return nil
        }
        if !settings.showSymbolFlickHints && !isDigitFlick {
            return nil
        }
        return flick
    }

    /// Drops every in-flight touch and undoes its temporary visuals. Anything that discards sessions
    /// must come through here, or a delete slide leaves the top bar and Row 3 invisible.
    private func cancelActiveTouches() {
        lastRollover = (nil, nil)
        cancelLongPress()
        stopBackspaceRepeat()
        hideCallout()
        dismissAlternatives()
        dismissModeMenu()
        if backspaceScrubState != nil { finishBackspaceScrub(commit: false, animated: false) }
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
        shownReturnAccent = nil
        let dark = isDarkTheme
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
                    isDark: dark,
                    isActiveModifier: isActiveShift,
                    isAccentOverride: spec.kind == .returnKey ? (returnKeyConfig().label != "Return") : nil
                )
                rowView.addSubview(keyView)
                keyViews.append(keyView)
            }
        }

        updateReturnKeyAppearance()
        layoutKeyFrames()
    }

    private func refreshKeyColorsAndLabels() {
        let dark = isDarkTheme
        for keyView in keyViews {
            keyView.apply(
                label: keyView.spec.label,
                flickLabel: visibleFlickLabel(for: keyView.spec),
                systemImage: keyView.spec.systemImage,
                isDark: dark,
                isActiveModifier: keyView.spec.kind == .shift && shiftState != .lowercase,
                isAccentOverride: keyView.spec.kind == .returnKey ? (returnKeyConfig().label != "Return") : nil
            )
            // Shift changes its icon in place, so its spec still holds the icon it was built with.
            if keyView.spec.kind == .shift {
                keyView.updateForShiftState(shiftState, isDark: dark)
            }
        }
        shownReturnLabel = nil
        shownReturnAccent = nil
        updateReturnKeyAppearance()
    }

    /// Instant zero-allocation Shift / Auto-Cap update — never drops mid-typing taps!
    private func setShiftStateInPlace(_ newState: ShiftState) {
        guard shiftState != newState else { return }
        shiftState = newState
        guard currentPage == .letters else { return }
        let dark = isDarkTheme
        for keyView in keyViews {
            keyView.updateForShiftState(shiftState, isDark: dark)
        }
    }

    private var shownReturnAccent: Bool?

    private func updateReturnKeyAppearance() {
        let ret = returnKeyConfig()
        let proxy = textDocumentProxy
        let disabledByHost: Bool
        if proxy.enablesReturnKeyAutomatically == true && !cachedHasSelection {
            // Only query documentContext* over XPC when the host actually dims Return on empty text.
            disabledByHost = (proxy.documentContextBeforeInput?.isEmpty != false) &&
                (proxy.documentContextAfterInput?.isEmpty != false)
        } else {
            disabledByHost = false
        }
        let shouldAccent = (ret.label != "Return") && !disabledByHost
        guard ret.label != shownReturnLabel || shouldAccent != shownReturnAccent,
              let returnKey = keyViews.first(where: { $0.spec.kind == .returnKey }) else { return }
        shownReturnLabel = ret.label
        shownReturnAccent = shouldAccent
        returnKey.accessibilityLabel = ret.label
        returnKey.accessibilityTraits = disabledByHost ? [.keyboardKey, .notEnabled] : .keyboardKey
        returnKey.apply(
            label: ret.image == nil ? ret.label : "",
            systemImage: ret.image,
            isDark: isDarkTheme,
            isActiveModifier: false,
            isAccentOverride: shouldAccent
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
            scheduleDeferredRefresh()
            return
        }
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        dismissAlternatives()

        let sidePadding: CGFloat = useFullPadLayout ? 8.0 : 6.0
        let horizontalGap: CGFloat = useFullPadLayout ? 7.5 : 5.5
        let verticalGap: CGFloat = bounds.height < 180
            ? min(7.0, bounds.height * 0.045)
            : (useFullPadLayout ? 8.5 : (rowCount >= 5 ? 8.5 : 9.5))
        let safeLeft = sheetContainer.safeAreaInsets.left
        let safeRight = sheetContainer.safeAreaInsets.right
        let oneHanded = activeOneHandedMode
        let gutterWidth: CGFloat = (oneHanded == .center) ? 0 : min(96, max(64, round(bounds.width * 0.21)))
        let activeLeft = safeLeft + (oneHanded == .right ? gutterWidth : 0)
        let activeRight = safeRight + (oneHanded == .left ? gutterWidth : 0)
        let activeWidth = bounds.width - activeLeft - activeRight
        let usableWidth = activeWidth - sidePadding * 2
        let hasNumRow = (settings.showNumberRow && rowCount >= 5)
        let numScale = CGFloat(settings.numberRowHeightScale)
        let kbScale = CGFloat(settings.keyboardHeightScale)
        let maxRowHeight: CGFloat = (useFullPadLayout ? 74.0 : 46.0) * kbScale
        let availHeight = bounds.height - verticalGap * CGFloat(rowCount - 1) - 4
        let effectiveRows: CGFloat = hasNumRow ? (CGFloat(rowCount - 1) + numScale) : CGFloat(rowCount)
        let letterRowHeight = max(8.0, min(maxRowHeight, floor(availHeight / max(1.0, effectiveRows))))
        let numRowHeight = hasNumRow ? max(20.0, round(letterRowHeight * numScale)) : letterRowHeight

        if oneHanded == .center || drawerMode != .none {
            oneHandedExpandButton.isHidden = true
        } else {
            let symbolName = (oneHanded == .right) ? "chevron.compact.left" : "chevron.compact.right"
            let cfg = UIImage.SymbolConfiguration(pointSize: 38, weight: .regular)
            oneHandedExpandButton.setImage(UIImage(systemName: symbolName, withConfiguration: cfg), for: .normal)
            let gutterX: CGFloat = (oneHanded == .right) ? safeLeft : (bounds.width - safeRight - gutterWidth)
            oneHandedExpandButton.frame = CGRect(
                x: gutterX,
                y: keysSurface.frame.minY,
                width: gutterWidth,
                height: keysSurface.bounds.height
            )
            oneHandedExpandButton.tintColor = isDarkTheme
                ? UIColor.white.withAlphaComponent(0.46)
                : UIColor.black.withAlphaComponent(0.34)
            oneHandedExpandButton.isHidden = false
            sheetContainer.bringSubviewToFront(oneHandedExpandButton)
        }

        keyCentersByChar.removeAll(keepingCapacity: true)
        keyFramesByChar.removeAll(keepingCapacity: true)
        cachedKeyRects.removeAll(keepingCapacity: true)
        cachedKeyRects.reserveCapacity(keyViews.count)
        cachedKeyCenters.removeAll(keepingCapacity: true)
        cachedKeyCenters.reserveCapacity(keyViews.count)
        cachedKeyLetterIndices.removeAll(keepingCapacity: true)
        cachedKeyLetterIndices.reserveCapacity(keyViews.count)

        var letterWidthSum: CGFloat = 0
        var letterCount: CGFloat = 0
        var rowYPositions: [(minY: CGFloat, maxY: CGFloat, keys: [KeyboardGlassKeyView])] = []
        rowYPositions.reserveCapacity(rowCount)

        var runningY: CGFloat = 2
        for (rowIdx, rowView) in rowContainers.enumerated() {
            let rowHeight = (hasNumRow && rowIdx == 0) ? numRowHeight : letterRowHeight
            let rowMinY = runningY
            rowView.frame = CGRect(x: 0, y: rowMinY, width: bounds.width, height: rowHeight)
            runningY += rowHeight + verticalGap
            if backspaceScrubState?.row === rowView { backspaceScrubBar.frame = rowView.frame }

            let specs = builtRows[rowIdx]
            let rowKeys = rowView.subviews.compactMap { $0 as? KeyboardGlassKeyView }

            let homeRowIdx = (currentPage == .letters && settings.showNumberRow) ? 2 : 1
            let rowLeadingInset: CGFloat
            let rowTrailingInset: CGFloat
            if useFullPadLayout {
                rowLeadingInset = (currentPage == .letters && rowIdx == homeRowIdx) ? sidePadding + 28 : sidePadding
                rowTrailingInset = sidePadding
            } else if currentPage == .letters && rowIdx == homeRowIdx {
                let inset = sidePadding + (usableWidth / 10.0) * 0.48
                rowLeadingInset = inset
                rowTrailingInset = inset
            } else {
                rowLeadingInset = sidePadding
                rowTrailingInset = sidePadding
            }

            let rowAvailableWidth = activeWidth - rowLeadingInset - rowTrailingInset
            let totalWeight = specs.reduce(0.0) { $0 + $1.widthWeight }
            let isMatchedBottomRow = !useFullPadLayout && currentPage != .letters && rowIdx == rowCount - 1 && specs.count == 3 && abs(totalWeight - 9.65) < 0.01
            let referenceGapCount = isMatchedBottomRow ? 4 : max(0, specs.count - 1)
            let totalGaps = horizontalGap * CGFloat(referenceGapCount)
            let unitWidth = (rowAvailableWidth - totalGaps) / CGFloat(totalWeight)
            let extraSpaceWidth = isMatchedBottomRow ? horizontalGap * 2 : 0

            var x = activeLeft + rowLeadingInset
            for (idx, keyView) in rowKeys.enumerated() {
                let isSpace = isMatchedBottomRow && specs[idx].kind == .space
                let width = unitWidth * CGFloat(specs[idx].widthWeight) + (isSpace ? extraSpaceWidth : 0)
                keyView.frame = CGRect(x: x, y: 0, width: width, height: rowHeight)

                if case .character(let ch) = keyView.spec.kind, ch.count == 1, let c = ch.lowercased().first {
                    let frameInSurface = CGRect(x: x, y: rowMinY, width: width, height: rowHeight)
                    keyCentersByChar[c] = CGPoint(x: frameInSurface.midX, y: frameInSurface.midY)
                    keyFramesByChar[c] = frameInSurface
                    letterWidthSum += width
                    letterCount += 1
                }
                x += width + horizontalGap
            }
            rowYPositions.append((minY: rowMinY, maxY: rowMinY + rowHeight, keys: rowKeys))
        }

        if letterCount > 0 {
            averageLetterKeyWidth = letterWidthSum / letterCount
        }

        // Build GAPLESS ergonomic hit rects + cached centers & letter indices covering 100% of keysSurface:
        // - Horizontal gaps are split 50/50 between neighbors; edge keys extend flush to 0 / bounds.width
        // - Vertical gaps are split 50/50 between rows; top row extends to 0, bottom row extends to bounds.height
        let rowCountLocal = rowYPositions.count
        let outerMinX = activeLeft
        let outerMaxX = activeLeft + activeWidth
        for rowIdx in 0..<rowCountLocal {
            let entry = rowYPositions[rowIdx]
            let rowKeys = entry.keys
            guard !rowKeys.isEmpty else { continue }

            let hitMinY: CGFloat = (rowIdx == 0) ? 0 : (rowYPositions[rowIdx - 1].maxY + entry.minY) * 0.5
            let hitMaxY: CGFloat = (rowIdx == rowCountLocal - 1) ? bounds.height : (entry.maxY + rowYPositions[rowIdx + 1].minY) * 0.5

            for (idx, keyView) in rowKeys.enumerated() {
                let frame = keyView.frame
                let hitMinX: CGFloat = (idx == 0) ? outerMinX : (rowKeys[idx - 1].frame.maxX + frame.minX) * 0.5
                let hitMaxX: CGFloat = (idx == rowKeys.count - 1) ? outerMaxX : (frame.maxX + rowKeys[idx + 1].frame.minX) * 0.5
                cachedKeyRects.append(CGRect(
                    x: hitMinX,
                    y: hitMinY,
                    width: max(1, hitMaxX - hitMinX),
                    height: max(1, hitMaxY - hitMinY)
                ))
                cachedKeyCenters.append(CGPoint(
                    x: frame.midX,
                    y: entry.minY + frame.midY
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
        shadowDocumentID = nil // The caret may have moved, so the local copy of the text is stale.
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
            cachedIsSensitiveField = (proxy.isSecureTextEntry == true)
            allowed = false
        } else if let contentType = proxy.textContentType ?? nil, Self.sensitiveContentTypes.contains(contentType) {
            cachedIsSensitiveField = true
            allowed = false
        } else {
            cachedIsSensitiveField = false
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

    private static let sensitiveContentTypes: Set<UITextContentType> = [
        .password, .newPassword, .oneTimeCode,
        .creditCardNumber, .creditCardExpiration, .creditCardSecurityCode,
        .creditCardName, .creditCardGivenName, .creditCardFamilyName,
        .username, .emailAddress, .URL, .telephoneNumber
    ]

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
        // A second finger must not type while the delete slider covers the keys, unless it was only a slipped tap.
        if backspaceScrubState != nil,
           !activeSessions.values.contains(where: { !$0.committed && $0.mode == .backspaceScrub && isSlippedTap($0, at: $0.lastPoint) }) { return }

        // Zero-allocation fast path when a single touch arrives (99% of keystrokes).
        let orderedTouches: [UITouch]?
        let touchCount = touches.count
        if touchCount == 1 {
            orderedTouches = nil
        } else {
            orderedTouches = touches.sorted(by: { $0.timestamp < $1.timestamp })
        }

        for idx in 0..<touchCount {
            guard let touch = orderedTouches?[idx] ?? touches.first else { continue }
            // Two-thumb rollover: whatever the earlier fingers mean is typed BEFORE the new key,
            // so fast overlapping taps, flicks, swipes and deletes never reorder.
            let pendingCount = activeSessions.count
            if pendingCount == 1, let existing = activeSessions.values.first {
                commitRollover(existing, incomingTouch: touch)
            } else if pendingCount > 1 {
                for existing in activeSessions.values.sorted(by: { $0.startTime < $1.startTime }) {
                    commitRollover(existing, incomingTouch: touch)
                }
            }

            let point = touch.location(in: keysSurface)
            guard let key = nearestKey(to: point, adaptive: currentPage == .letters) else { continue }

            // Only Backspace checks that focus did not move while it was held.
            let session = TouchSession(id: ObjectIdentifier(touch), key: key, point: point,
                                       document: key.spec.kind == .backspace ? safeDocumentID(of: textDocumentProxy) : nil)
            activeSessions[session.id] = session
            key.setPressed(true)

            triggerHaptic(scale: 1.0)

            switch key.spec.kind {
            case .backspace:
                session.mode = .backspaceRepeat
                session.backspaceRepeatFired = false
                startBackspaceRepeat(for: session.id)

            case .character, .comma, .period:
                // Never flash a floating letter preview bubble on flick-enabled keys (e.g. 't' when flicking '5').
                if visibleFlickLabel(for: key.spec) == nil {
                    showCallout(for: key, showFlickHint: nil)
                }
                scheduleLongPress(for: session)

            case .space:
                // Holding Space moves the caret and never types, as on the system keyboard.
                afterHold(session, milliseconds: 450) { [weak self] live in
                    live.mode = .cursorScrub
                    live.lastScrubX = live.lastPoint.x
                    self?.holdHaptic()
                }

            case .modeSwitch:
                // Hold 123 / ABC (300 ms) for the iOS 27 slide-to-select menu: Settings + Left / Full / Right.
                afterHold(session, milliseconds: 300) { [weak self] live in
                    guard let self else { return }
                    live.mode = .modeMenu
                    live.initialKey.setPressed(false)
                    self.holdHaptic()
                    self.presentModeMenu(for: live.initialKey)
                }

            case .shift, .returnKey, .dismiss, .shortcut, .customButton:
                // Native iOS 27 shows press-down scale only on modifier/action keys.
                break
            }
        }
    }

    private func commitRollover(_ existing: TouchSession, incomingTouch: UITouch) {
        if case .shortcut = existing.initialKey.spec.kind { return }
        if case .customButton = existing.initialKey.spec.kind { return }
        guard !existing.committed && existing.mode != .cursorScrub && existing.mode != .modeMenu && existing.initialKey.spec.kind != .dismiss else { return }
        // A pinch takes this one back.
        switch existing.initialKey.spec.kind {
        case .character, .comma, .period, .space:
            lastRollover = (existing.mode == .pending ? existing : nil, nil)
        case .backspace where isRegularPad && !existing.backspaceRepeatFired:
            lastRollover = (existing, textDocumentProxy.documentContextBeforeInput?.last.map(String.init))
        default:
            lastRollover = (nil, nil)
        }
        if existing.initialKey.spec.kind == .shift, shiftState == .shifted,
           case .character? = nearestKey(to: incomingTouch.location(in: keysSurface))?.spec.kind {
            // Shift + letter at an automatic capital keeps Shift on instead of toggling it off.
            existing.committed = true
            isShiftManual = true
        } else {
            finish(existing, at: existing.lastPoint)
        }
        // Keep suggestion work off the touch-down path.
        scheduleDeferredRefresh()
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
            // A quick sloppy tap is still a space: it takes a hold or a clear drag to move the caret.
            if session.initialKey.spec.kind == .space,
               session.mode == .cursorScrub || abs(dx) > 28 || (abs(dx) > 12 && CACurrentMediaTime() - session.startTime > 0.25) {
                if session.mode != .cursorScrub {
                    session.mode = .cursorScrub
                    session.lastScrubX += dx > 0 ? 12 : -12
                }
                let step: CGFloat = 10.5
                let delta = point.x - session.lastScrubX
                if abs(delta) >= step {
                    let offset = Int(delta / step)
                    moveCursor(by: offset)
                    session.lastScrubX += CGFloat(offset) * step
                    triggerHaptic(scale: 0.60)
                }
                continue
            }

            // Two-way non-destructive Backspace Delete Scrubber (inspired by @peterdev934).
            if session.initialKey.spec.kind == .backspace {
                if session.mode == .backspaceScrub {
                    updateBackspaceScrub(for: session, currentPoint: point)
                    continue
                }
                // Once it repeats, a thumb creeping left must not stop it.
                if session.mode == .backspaceRepeat && !session.backspaceRepeatFired && dx < -10 {
                    if startBackspaceScrub(for: session, currentPoint: point) {
                        continue
                    }
                }
            }

            if session.mode == .modeMenu {
                highlightModeMenu(at: touch.location(in: view))
                continue
            }

            if session.mode == .longPressPopup, totalDist > 10 || highlightedAlternate != nil {
                highlightAlternate(at: touch.location(in: view))
            }

            // Skip movement logic while repeating backspace or picking long-press popup.
            if session.mode == .backspaceRepeat || session.mode == .longPressPopup {
                continue
            }

            // Record coalesced 240 Hz ProMotion samples only while swipe is still eligible (never once flick is invoked).
            if session.mode != .flick, !session.flickTriggered,
               currentPage == .letters, case .character(let initCh) = session.initialKey.spec.kind, initCh.first?.isLetter == true {
                let samples = event?.coalescedTouches(for: touch) ?? [touch]
                for sample in samples {
                    let sPt = sample.location(in: keysSurface)
                    let sTime = sample.timestamp * 1000.0
                    if let lastSaved = session.points.last {
                        let sdx = sPt.x - lastSaved.x
                        let sdy = sPt.y - lastSaved.y
                        if sdx * sdx + sdy * sdy >= 2.25, session.points.count < 2048 {
                            session.points.append(sPt)
                            session.pointTimes.append(sTime)
                        }
                    } else {
                        session.points.append(sPt)
                        session.pointTimes.append(sTime)
                    }
                }
            }

            if session.mode == .swipe {
                renderSwipeTrail(points: session.points)
                continue
            }

            // Mutually exclusive flick vs. swipe state machine:
            // - Once a down-flick is invoked, swipe typing is COMPLETELY disabled for that touch.
            // - Once swipe typing starts, key flicks are completely disabled for that touch.
            let rowHeight = max(36.0, session.initialKey.bounds.height)
            let swipeStartThreshold = max(34.0, averageLetterKeyWidth * 0.98)
            let flickMaxLateral = max(13.0, averageLetterKeyWidth * 0.36)
            let flickMaxDrop = rowHeight * 0.92
            let hoveredKey = nearestKey(to: point)
            let crossedOtherKey = (hoveredKey != nil && hoveredKey !== session.initialKey)

            if session.mode == .flick {
                if dy <= 15 {
                    // Sliding back up cancels the flick cleanly back to pending (releases as the letter).
                    session.mode = .pending
                    session.flickTriggered = false
                    session.initialKey.setFlickProgress(0)
                } else {
                    let progress = max(0, min(1, (dy - 10) / 18.0))
                    session.initialKey.setFlickProgress(progress)
                    if dy > 22 && !session.flickTriggered {
                        session.flickTriggered = true
                        triggerHaptic(scale: 1.20)
                    }
                }
                continue
            }

            if session.mode == .pending, !session.flickTriggered,
               currentPage == .letters, case .character(let initCh) = session.initialKey.spec.kind, initCh.first?.isLetter == true {
                let elapsed = CACurrentMediaTime() - session.startTime
                // Fast thumb tap-lifts (< 130 ms, < 1.55× key width) stay taps instead of hijacking into `.swipe`.
                let fastTapGlide = elapsed < 0.13 && totalDist < max(56.0, averageLetterKeyWidth * 1.55)
                let shouldStartSwipe = !fastTapGlide &&
                    ((totalDist > swipeStartThreshold && crossedOtherKey) || (!settings.enableKeyFlicks && totalDist > 30 && crossedOtherKey))

                if shouldStartSwipe {
                    session.mode = .swipe
                    session.flickTriggered = false
                    session.initialKey.resetFlick(committed: false)
                    if longPressOwner == id { cancelLongPress() }
                    hideCallout()
                    session.currentKey.setPressed(false)
                    if session.points.count < 2 {
                        session.points = [session.startPoint, point]
                        session.pointTimes = [session.startTime * 1000.0, CACurrentMediaTime() * 1000.0]
                    }
                    renderSwipeTrail(points: session.points)
                    continue
                }
            }

            // Strict vertical down-flick locks out swipe typing for the rest of this touch.
            if settings.enableKeyFlicks && session.mode == .pending {
                if visibleFlickLabel(for: session.initialKey.spec) != nil,
                   dy > 14 && dy <= flickMaxDrop && abs(dx) < flickMaxLateral && dy > abs(dx) * 2.4 {
                    session.mode = .flick
                    if longPressOwner == id { cancelLongPress() }
                    hideCallout()
                    let progress = max(0, min(1, (dy - 10) / 18.0))
                    session.initialKey.setFlickProgress(progress)
                    if dy > 22 && !session.flickTriggered {
                        session.flickTriggered = true
                        triggerHaptic(scale: 1.20)
                    }
                    continue
                }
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
                        if visibleFlickLabel(for: hovered.spec) == nil {
                            showCallout(for: hovered, showFlickHint: nil)
                        } else {
                            hideCallout()
                        }
                        scheduleLongPress(for: session)
                    }
                default:
                    break
                }
            }
        }
    }

    private func surfaceTouchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let touchCount = touches.count
        let orderedTouches = touchCount == 1 ? nil : touches.sorted(by: { $0.timestamp < $1.timestamp })
        for idx in 0..<touchCount {
            guard let touch = orderedTouches?[idx] ?? touches.first else { continue }
            guard let session = activeSessions.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            if !session.committed {
                finish(session, at: touch.location(in: keysSurface))
                scheduleDeferredRefresh()
            } else if session.initialKey.spec.kind == .shift {
                session.initialKey.setPressed(false)
                // Shift was held for the letters typed meanwhile. A letter still down keeps its capital.
                if shiftState == .shifted, !activeSessions.values.contains(where: { !$0.committed }) {
                    isShiftManual = false
                    setShiftStateInPlace(.lowercase)
                    updateAutoCapitalization()
                }
            }
        }
        if activeSessions.isEmpty {
            stopBackspaceRepeat()
            hideCallout()
        }
    }

    /// Types the keys still held before something replaces the keys under them.
    private func finishHeldCharacters() {
        for session in activeSessions.values.sorted(by: { $0.startTime < $1.startTime })
        where !session.committed && (session.mode == .pending || session.mode == .flick) {
            switch session.initialKey.spec.kind {
            case .character, .comma, .period, .space: finish(session, at: session.lastPoint)
            default: break
            }
        }
    }

    /// A quick tap on Delete that slid a little to the left is still a tap.
    private func isSlippedTap(_ session: TouchSession, at point: CGPoint) -> Bool {
        backspaceScrubState?.didSelect == false && session.startPoint.x - point.x < 24 &&
            CACurrentMediaTime() - session.startTime < 0.25
    }

    /// Types what a touch means. Both lifting it and another finger landing end here, exactly once.
    private func finish(_ session: TouchSession, at point: CGPoint) {
        session.committed = true
        if longPressOwner == session.id { cancelLongPress() }
        if backspaceOwner == session.id { stopBackspaceRepeat() }
        // Lifting one thumb must not hide the preview of the key under the other.
        if calloutKey === session.currentKey { hideCallout() }
        session.currentKey.setPressed(false)
        session.initialKey.setPressed(false)
        session.initialKey.resetFlick(committed: session.mode == .flick && session.flickTriggered)

        switch session.mode {
        case .backspaceRepeat:
            // Focus may have moved to another field while the key was held.
            // Compare directly so nil == nil still deletes inside Spotlight/transient fields.
            if !session.backspaceRepeatFired, safeDocumentID(of: textDocumentProxy) == session.document {
                performBackspace()
            }

        case .backspaceScrub:
            updateBackspaceScrub(for: session, currentPoint: point)
            let slipped = isSlippedTap(session, at: point)
            finishBackspaceScrub(commit: true)
            if slipped { performBackspace() }

        case .cursorScrub:
            break

        case .modeMenu:
            let selected = highlightedModeMenuItem
            dismissModeMenu()
            if let selected {
                switch selected {
                case .settings:
                    toggleDrawer(.settings)
                case .oneHanded(let mode):
                    settings.oneHandedMode = mode
                    SharedStore.shared.saveSettings(settings)
                    laidOutSize = .zero
                    layoutKeyFrames()
                    keysSurface.setNeedsLayout()
                }
            }

        case .longPressPopup:
            guard alternatePopupView != nil else { break } // Defensive guard.
            if let index = highlightedAlternate, alternateLabels.indices.contains(index),
               let text = alternateLabels[index].text {
                insertAlternate(text)
            } else {
                dismissAlternatives()
                commitTap(for: session)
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

        case .swipe:
            let endTimeMs = CACurrentMediaTime() * 1000.0
            session.points.append(point)
            session.pointTimes.append(endTimeMs)
            fadeOutSwipeTrail()
            let sdx = point.x - session.startPoint.x
            let sdy = point.y - session.startPoint.y
            let minSpan = max(42.0, averageLetterKeyWidth * 1.15)
            var isLongEnough = (sdx * sdx + sdy * sdy) >= (minSpan * minSpan)
            if !isLongEnough {
                let minArc = max(48.0, averageLetterKeyWidth * 1.35)
                var arcLen: CGFloat = 0
                let pts = session.points
                for i in 1..<pts.count {
                    arcLen += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
                    if arcLen >= minArc {
                        isLongEnough = true
                        break
                    }
                }
            }
            // Never drop or mis-decode an accidental short glide during rapid tap typing.
            if !(isLongEnough && finishSwipeGesture(points: session.points, pointTimes: session.pointTimes)) {
                commitTap(for: session)
            }

        case .pending:
            // Neighbouring keys are closer than the swipe threshold, so these two words are decided here.
            if currentPage == .letters, CACurrentMediaTime() - session.startTime >= 0.13,
               hypot(point.x - session.startPoint.x, point.y - session.startPoint.y) >= averageLetterKeyWidth * 0.9,
               case .character(let a) = session.initialKey.spec.kind, case .character(let b) = session.currentKey.spec.kind,
               ["we", "as"].contains((a + b).lowercased()),
               finishSwipeGesture(points: session.points + [point], pointTimes: session.pointTimes + [CACurrentMediaTime() * 1000.0]) { break }
            commitTap(for: session)
        }
    }

    private func surfaceTouchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        hideCallout()
        if swipeTrailLayer.opacity > 0 { fadeOutSwipeTrail() }
        var didMutate = false
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if longPressOwner == id { cancelLongPress() }
            if backspaceOwner == id { stopBackspaceRepeat() }
            if let session = activeSessions.removeValue(forKey: id) {
                // A committed session no longer owns the slider or popup; a newer finger may.
                if !session.committed && session.mode == .backspaceScrub { finishBackspaceScrub(commit: false) }
                if !session.committed && session.mode == .longPressPopup { dismissAlternatives() }
                if !session.committed && session.mode == .modeMenu { dismissModeMenu() }
                // Host/system edge gestures (e.g. Spotlight, home bar) occasionally cancel genuine
                // taps on the top/bottom rows — commit short pending taps instead of dropping them!
                let travel = hypot(session.lastPoint.x - session.startPoint.x, session.lastPoint.y - session.startPoint.y)
                if !session.committed && session.mode == .pending && travel < 28 &&
                    CACurrentMediaTime() - session.startTime < 0.25 {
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

    private var isShiftHeld: Bool {
        activeSessions.values.contains { $0.initialKey.spec.kind == .shift }
    }

    private func commitTap(for session: TouchSession) {
        let key = session.currentKey
        if key.spec.kind != .shift {
            if case .character(let text) = key.spec.kind { separateFromSwipedWord(text) }
            swipedWord = nil
        }
        // Only two Shift taps in a row mean Caps Lock, not Shift, letter, Shift.
        if key.spec.kind != .shift { lastShiftTapTime = .distantPast }
        switch key.spec.kind {
        case .character(let text):
            typedOnPage = currentPage != .letters
            let before = shadowDocumentID == nil ? textDocumentProxy.documentContextBeforeInput ?? "" : shadowBefore
            let startsWord = before.last?.isLetter != true
            if startsWord {
                currentWordTaps.removeAll(keepingCapacity: true)
            }
            if text.count == 1, let ch = text.lowercased().first, ch.isLetter, currentWordTaps.count < 48 {
                currentWordTaps.append(.init(char: ch, point: session.startPoint))
            } else {
                currentWordTaps.removeAll(keepingCapacity: true)
            }
            insertKeyText(text)
            if startsWord { typedFromWordStart = true }
            typedWordDocument = cachedTraitsDocID ?? safeDocumentID(of: textDocumentProxy)
            if shiftState == .shifted && !isShiftHeld {
                setShiftStateInPlace(.lowercase)
            }

        case .comma:
            currentWordTaps.removeAll(keepingCapacity: true)
            insertPunctuation(",")

        case .period:
            currentWordTaps.removeAll(keepingCapacity: true)
            insertPunctuation(".")

        case .space:
            handleSpaceTap()
            currentWordTaps.removeAll(keepingCapacity: true)
            if typedOnPage, textDocumentProxy.keyboardType != .numbersAndPunctuation { showPage(.letters) }

        case .returnKey:
            currentWordTaps.removeAll(keepingCapacity: true)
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

        case .shortcut(let action):
            topBarDidTapAction(action)

        case .customButton:
            handleCustomSpaceButtonTap()

        case .modeSwitch(let target, _):
            showPage(target)
        }
    }

    /// A letter tapped right after a swiped word starts a new word.
    private func separateFromSwipedWord(_ text: String) {
        if let word = swipedWord, text.first?.isLetter == true,
           textDocumentProxy.documentContextBeforeInput?.hasSuffix(word) == true {
            insertText(" ")
        }
    }

    private func showPage(_ page: KeyboardPage) {
        typedOnPage = false
        currentPage = page
        rebuildKeys()
        updateAutoCapitalization()
        if UIAccessibility.isVoiceOverRunning {
            let announcement: String
            switch page {
            case .letters: announcement = "Letters"
            case .numbers: announcement = "Numbers"
            case .symbols: announcement = "Symbols"
            }
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
    }

    /// Inserts one key's text. Punctuation from any page, flick or popup ends the word and corrects it.
    private func insertKeyText(_ text: String) {
        // `insertPunctuation` clears the context before it comes back here.
        if autoSpaceContext != nil, ".,?!".contains(text) { return insertPunctuation(text) }
        if text == "\n" {
            // Chat and search fields send on exactly "\n", so it must not arrive glued to a correction.
            _ = applyPendingAutocorrect(trailing: "")
        } else if ".,?!;:)…".contains(text), applyPendingAutocorrect(trailing: text) {
            return
        }
        insertText(text)
    }

    /// The correction for `word`, which ends `before`, or nil when it should stay as typed.
    private func autocorrection(for word: String, in before: String, intensity: AutocorrectIntensity) -> String? {
        // Ending a word may wait for the dictionary. Refreshing the bar checks first and never does.
        let engine = autocorrectEngine ?? .shared
        autocorrectEngine = engine
        let prefix = before.dropLast(word.count).trimmingCharacters(in: .whitespaces)
        let prevWord: String? = {
            guard let last = prefix.last, last.isLetter || last == "'" || last == "’" else { return nil }
            var start = prefix.endIndex
            while start > prefix.startIndex {
                let p = prefix.index(before: start)
                let ch = prefix[p]
                guard ch.isLetter || ch == "'" || ch == "’" else { break }
                start = p
            }
            return String(prefix[start...])
        }()
        // Check validity cache FIRST so valid English words skip expensive UITextChecker.guesses().
        let isValid: Bool = {
            if word.first?.isUppercase == true, let last = prefix.last, !".!?\n".contains(last) { return true }
            if word.count <= 1 { return true }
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
        }()
        let guesses: [String] = {
            // Never let fuzzy UITextChecker guesses rewrite 1–2 letter words (e.g. "is" -> "are").
            guard !isValid, word.count >= 3 else { return [] }
            let range = NSRange(location: 0, length: word.utf16.count)
            return self.spellChecker.guesses(forWordRange: range, in: word, language: "en_US") ?? []
        }()

        return ContextAutocorrectEngine.shared.correction(
            for: word,
            previousWord: prevWord,
            intensity: intensity,
            touches: currentWordTaps,
            keyCenters: keyCentersByChar,
            keyWidth: averageLetterKeyWidth,
            systemGuesses: guesses,
            isSystemValid: isValid
        )
    }

    /// Replaces the currently typed word with its autocorrection and appends `trailing`.
    /// Works reliably even when a host app (e.g. Spotlight, Messages) lags a frame flushing
    /// `documentContextBeforeInput`, and records the replacement so Backspace reverts in one tap!
    private func applyPendingAutocorrect(trailing: String) -> Bool {
        let autoIntensity = settings.effectiveAutocorrectIntensity
        guard autoIntensity != .off,
              isAutocorrectAllowedForField(),
              typedFromWordStart || textDocumentProxy.documentContextAfterInput?.first?.isLetter != true else {
            return false
        }
        let docID = safeDocumentID(of: textDocumentProxy)
        // Right after a key the host may still show the text without it, and correcting that would eat a letter.
        let hasShadow = docID != nil && shadowDocumentID == docID
        let hostBefore = hasShadow && isOwnEditRecent ? nil : textDocumentProxy.documentContextBeforeInput
        let before = (hostBefore?.isEmpty == false) ? (hostBefore ?? "") : (hasShadow ? shadowBefore : "")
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
        let points = Array(points.suffix(48)) // A bounded tail keeps long swipes as cheap to draw as short ones.
        guard points.count >= 2 else { return }
        let path = UIBezierPath()
        path.move(to: points[0])
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            path.addQuadCurve(to: mid, controlPoint: points[i - 1])
        }
        if let lastPt = points.last {
            path.addLine(to: lastPt)
        }
        swipeTrailLayer.removeAnimation(forKey: "fadeTrail")
        swipeTrailLayer.path = path.cgPath
        swipeTrailLayer.opacity = 1.0
    }

    private func fadeOutSwipeTrail() {
        if UIAccessibility.isReduceMotionEnabled {
            swipeTrailLayer.removeAnimation(forKey: "fadeTrail")
            swipeTrailLayer.opacity = 0
            swipeTrailLayer.path = nil
            return
        }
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
        fade.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        swipeTrailLayer.add(fade, forKey: "fadeTrail")
        swipeTrailLayer.opacity = 0
        CATransaction.commit()
    }

    @discardableResult
    private func finishSwipeGesture(points: [CGPoint], pointTimes: [Double] = []) -> Bool {
        let maxCount = useFullPadLayout ? 5 : 3
        let docID = safeDocumentID(of: textDocumentProxy)
        let hostBefore = textDocumentProxy.documentContextBeforeInput
        let before = (hostBefore?.isEmpty == false) ? (hostBefore ?? "") : (docID != nil && shadowDocumentID == docID ? shadowBefore : "")
        let prevWord: String? = {
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            guard let last = trimmed.last, last.isLetter || last == "'" || last == "’" else { return nil }
            var start = trimmed.endIndex
            while start > trimmed.startIndex {
                let p = trimmed.index(before: start)
                let ch = trimmed[p]
                guard ch.isLetter || ch == "'" || ch == "’" else { break }
                start = p
            }
            return String(trimmed[start...])
        }()

        // Primary decoder: MIT-licensed `youcoded/swipe-typing` neural Conv1D+BiGRU+Pointer model
        // (trained on ~415k real FUTO human swipes) with 150k bigram context reranking.
        var decoded: [String] = []
        if NeuralSwipeEngine.shared.isReady, pointTimes.count == points.count, keyFramesByChar.count >= 26 {
            var samples: [NeuralSwipeEngine.TouchSample] = []
            samples.reserveCapacity(points.count)
            for i in 0..<points.count {
                samples.append(.init(point: points[i], timeMs: pointTimes[i]))
            }
            decoded = NeuralSwipeEngine.shared.decode(
                samples: samples,
                keyFrames: keyFramesByChar,
                previousWord: prevWord,
                maxResults: maxCount
            )
        }
        // Fallback: geometric SHARK2 + DTW decoder if neural model is unavailable.
        if decoded.isEmpty {
            decoded = SwipeTypingEngine.shared.decode(
                path: points,
                keyCenters: keyCentersByChar,
                keyWidth: averageLetterKeyWidth,
                maxResults: maxCount
            )
        }
        guard !decoded.isEmpty else { return false }
        currentWordTaps.removeAll(keepingCapacity: true)

        // Insert leading space automatically when continuing after a word, correcting that word first.
        let wantsSpace = needsSpaceBeforeWord(in: before)
        // Capitalise as if that space were already there, or a sentence swiped after "." starts small.
        if wantsSpace { updateAutoCapitalization(usingBefore: before + " ") }
        let candidates = decoded.map { word -> String in
            if shiftState == .capsLocked { return word.uppercased() }
            if shiftState == .shifted { return word.prefix(1).uppercased() + word.dropFirst() }
            return word
        }
        let word = candidates[0]
        let needsSpace = wantsSpace && !applyPendingAutocorrect(trailing: " ")
        insertText((needsSpace ? " " : "") + word)
        swipedWord = word
        suggestionContext = historyContext
        currentSuggestions = candidates

        if shiftState == .shifted && !isShiftHeld {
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
        cachedHasSelection = proxy.selectedText?.isEmpty == false
        guard !cachedHasSelection else { return (nil, nil, nil) }
        let after = proxy.documentContextAfterInput
        // Hosts report nil, not "", when the caret is at the very start.
        let before = proxy.documentContextBeforeInput ?? (after?.isEmpty == false ? "" : nil)
        guard before != nil || !proxy.hasText else { return (nil, nil, nil) }
        shadowAfter = after?.hashValue
        guard let docID = safeDocumentID(of: proxy) else {
            return (nil, before, after)
        }
        if updateShadow {
            syncShadowBefore(before, document: docID)
        }
        let ctx = EditContext(document: docID, before: String((before ?? "").suffix(80)), after: shadowAfter)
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
        typedFromWordStart = false
        currentWordTaps.removeAll(keepingCapacity: true)
        clearPendingEdits()
    }

    private var isOwnEditRecent: Bool { CACurrentMediaTime() - lastLocalMutationTime < 0.25 }

    private func validateHistory() {
        if let historyContext, historyContext != editContext {
            resetEditingState()
        }
    }

    private func moveCursor(by offset: Int) {
        resetEditingState()
        shadowBefore = ""
        shadowDocumentID = nil
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        scheduleDeferredRefresh()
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
            historyTracker.recordInsert(text)
            expect(shadowBefore + text, in: docID)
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
            if cachedHasSelection {
                shadowDocumentID = nil // Read the host again once the selection is gone.
            } else if let docID = safeDocumentID(of: textDocumentProxy) {
                // A host that reports no text still needs the next swiped word to know this one.
                syncShadowBefore((shadowDocumentID == docID ? shadowBefore : "") + text, document: docID)
            }
            resetEditingState()
            return
        }
        let expected = (pre.before ?? "") + text
        // Only an edit longer than a letter, or Return, is worth reading back: a chat app may clear itself
        // and a field may refuse a paste, and then there is nothing to undo.
        if text.count > 1 || text == "\n" {
            let post = readEditSnapshot(updateShadow: false)
            guard post.before == pre.before || post.before?.hasSuffix(String(text.suffix(80))) == true else {
                syncShadowBefore(post.before, document: original.document)
                return resetEditingState()
            }
        }
        historyTracker.recordInsert(text)
        expect(expected, in: original.document)
    }

    /// Takes the result of our own edit as read. Hosts lag, and the next refresh corrects the copy anyway.
    private func expect(_ before: String, in document: UUID) {
        syncShadowBefore(before, document: document)
        historyContext = EditContext(document: document, before: shadowBefore, after: shadowAfter)
    }

    // A suggestion or history operation may outlive the text it was created for.
    @discardableResult
    private func replaceSuffix(_ old: String, with new: String, recording: Bool = true) -> Bool {
        let pre = readEditSnapshot(updateShadow: false)
        guard let context = pre.context, old.isEmpty || pre.before?.hasSuffix(old) == true else {
            resetEditingState()
            return false
        }
        if context != historyContext { historyTracker.reset() }
        clearPendingEdits()
        lastLocalMutationTime = CACurrentMediaTime()
        for _ in old { textDocumentProxy.deleteBackward() }
        if !new.isEmpty { textDocumentProxy.insertText(new) }
        if recording { historyTracker.recordReplacement(of: old, with: new) }
        expect(String((pre.before ?? "").dropLast(old.count)) + new, in: context.document)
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
            if replaceSuffix(" ", with: mark) {
                updateAutoCapitalization()
                return
            }
        }
        autoSpaceContext = nil
        insertKeyText(mark)
    }

    private func handleSpaceTap() {
        let now = Date()
        if !isOwnEditRecent { validateHistory() }
        if settings.doubleSpacePeriod, historyContext != nil,
           now.timeIntervalSince(lastSpaceTapTime) < 0.6,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           let ending = before.dropLast().last, !ending.isWhitespace, !".,!?;:…".contains(ending),
           replaceSuffix(" ", with: ". ") {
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
        if !currentWordTaps.isEmpty { currentWordTaps.removeLast() }
        let pre = readEditSnapshot(updateShadow: false)
        if let auto = lastAutocorrect,
           let docID = historyContext?.document ?? shadowDocumentID,
           !cachedHasSelection,
           safeDocumentID(of: textDocumentProxy) == docID {
            let removeText = auto.corrected + auto.trailing
            let hostMatches = (pre.before?.hasSuffix(removeText) == true)
            let shadowMatches = (isOwnEditRecent && shadowDocumentID == docID && shadowBefore.hasSuffix(removeText))
            if hostMatches || shadowMatches {
                // One Backspace reverts autocorrect even when the host app hasn't flushed
                // `documentContextBeforeInput` yet, and ignores the word for this session.
                let baseBefore = hostMatches ? (pre.before ?? shadowBefore) : shadowBefore
                if auto.original.count > 1 { AutocorrectEngine.shared.ignoreForSession(auto.original) }
                if historyTracker.canUndo { _ = historyTracker.popEdit(undo: true) }
                clearPendingEdits()
                lastLocalMutationTime = CACurrentMediaTime()
                for _ in removeText { textDocumentProxy.deleteBackward() }
                if !auto.original.isEmpty { textDocumentProxy.insertText(auto.original) }
                expect(String(baseBefore.dropLast(removeText.count)) + auto.original, in: docID)
                scheduleDeferredRefresh()
                return
            }
        }
        // Native iOS behavior: one Backspace immediately after a swiped word deletes the whole word.
        if let swiped = swipedWord, !swiped.isEmpty, !cachedHasSelection {
            let hostMatches = (pre.before?.hasSuffix(swiped) == true)
            let shadowMatches = (isOwnEditRecent && shadowBefore.hasSuffix(swiped))
            if hostMatches || shadowMatches {
                let docID = pre.context?.document ?? shadowDocumentID
                let baseBefore = hostMatches ? (pre.before ?? shadowBefore) : shadowBefore
                swipedWord = nil
                clearPendingEdits()
                lastLocalMutationTime = CACurrentMediaTime()
                for _ in swiped { textDocumentProxy.deleteBackward() }
                if let docID {
                    historyTracker.recordDelete(swiped)
                    expect(String(baseBefore.dropLast(swiped.count)), in: docID)
                }
                scheduleDeferredRefresh()
                return
            }
        }
        if let docID = pre.context?.document {
            syncShadowBefore(pre.before, document: docID)
        }
        if let historyContext, historyContext != pre.context { resetEditingState() }
        clearPendingEdits()
        lastLocalMutationTime = CACurrentMediaTime()
        textDocumentProxy.deleteBackward()
        if let context = pre.context, let before = pre.before, let last = before.last {
            historyTracker.recordDelete(String(last))
            expect(String(before.dropLast()), in: context.document)
        } else {
            resetEditingState()
        }
        scheduleDeferredRefresh()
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
        guard docID == session.document else { return false } // Focus moved while the key was held.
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
        triggerHaptic(scale: 0.85)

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
            state.didSelect = true
            backspaceScrubState = state
            triggerHaptic(scale: 0.72)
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

    private func finishBackspaceScrub(commit: Bool, animated: Bool = true) {
        let state = backspaceScrubState
        backspaceScrubState = nil

        if animated {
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
        } else {
            state?.row.alpha = 1
            backspaceScrubBar.alpha = 0
            deletePreviewView.alpha = 0
            topBarContainer.alpha = 1
            backspaceScrubBar.isHidden = true
            deletePreviewView.isHidden = true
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
        if let document = state.documentID {
            historyTracker.recordDelete(deletedText)
            expect(String(state.beforeText.dropLast(deletedText.count)), in: document)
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
            // When the top bar is hidden, skip suggestion UI work entirely so Spotlight/Messages stay silky fast.
            guard self.shouldShowTopBar else {
                self.cachedHasSelection = (self.textDocumentProxy.selectedText?.isEmpty == false)
                let before = self.textDocumentProxy.documentContextBeforeInput
                if !self.cachedHasSelection, let docID = self.cachedTraitsDocID, before != nil || !self.textDocumentProxy.hasText {
                    self.syncShadowBefore(before, document: docID)
                }
                self.updateAutoCapitalization(usingBefore: before)
                return
            }
            self.refreshSuggestions()
            self.refreshTopBar()
        }
    }

    private func updateAutoCapitalization(usingBefore suppliedBefore: String? = nil) {
        guard currentPage == .letters, shiftState != .capsLocked, !isShiftManual, !isShiftHeld else { return }
        refreshFieldTraitsIfNeeded()
        let type = cachedAutocapType
        let before = suppliedBefore ?? textDocumentProxy.documentContextBeforeInput ?? ""
        let capitalize: Bool
        switch type {
        case .none: capitalize = false
        case .allCharacters: capitalize = true
        case .words: capitalize = before.last?.isWhitespace != false
        default:
            capitalize = SuggestionEngine.startsSentence(after: before)
        }
        setShiftStateInPlace(settings.autoCapitalize && capitalize ? .shifted : .lowercase)
    }

    private func refreshSuggestions() {
        pendingAutocorrect = nil
        let snap = readEditSnapshot(updateShadow: false)
        let docID = snap.context?.document ?? safeDocumentID(of: textDocumentProxy)
        if let docID {
            refreshFieldTraitsIfNeeded(docID: docID)
            if shadowDocumentID != docID || snap.before != nil || !textDocumentProxy.hasText {
                syncShadowBefore(snap.before, document: docID)
            }
        }
        if !isShiftManual && currentPage == .letters && shiftState != .capsLocked {
            updateAutoCapitalization(usingBefore: snap.before)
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
        let insideWord = !typedFromWordStart && snap.after?.first?.isLetter == true && snap.before?.last?.isLetter == true
        // Nor are sentence starters a replacement for selected text, or words part of a web address.
        let isAddressField = cachedTraitsDocID != nil && !cachedAutocorrectAllowed
        var suggestions = insideWord || cachedHasSelection || isAddressField
            ? Array(repeating: "", count: count)
            : suggestionEngine.suggestions(for: snap.before, maxCount: count)

        let autoIntensity = settings.effectiveAutocorrectIntensity
        let effectiveBefore = (snap.before?.isEmpty == false) ? snap.before : (shadowDocumentID == docID ? shadowBefore : snap.before)
        if autoIntensity != .off, autocorrectEngine != nil,
           typedWordDocument == docID,
           isAutocorrectAllowedForField(),
           !insideWord, !cachedHasSelection,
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

    /// One-time cleanup: Settings opens via long-press on the top bar or 123, so keep the top bar
    /// free of a redundant gear icon on existing saves as well as new installs.
    private func ensureSettingsActionAccessible(_ target: inout KeyboardSettings) {
        guard !SharedStore.shared.isUsingAppGroup else { return }
        // Without an App Group the keyboard has no appearance control, so a stored `.dark` is only the old default.
        target.appearance = .system
        let cleanupKey = "nativekey.migrated.removeSettingsPin.v1"
        guard !SharedStore.shared.userDefaults.bool(forKey: cleanupKey) else { return }
        SharedStore.shared.userDefaults.set(true, forKey: cleanupKey)
        let hadSettings = target.leftPinnedActions.contains(.settings) || target.rightPinnedActions.contains(.settings)
        if hadSettings {
            target.leftPinnedActions.removeAll { $0 == .settings }
            target.rightPinnedActions.removeAll { $0 == .settings }
            SharedStore.shared.saveSettings(target)
        }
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
            showSettingsInPredictions: false,
            isDark: isDarkTheme,
            canUndo: historyTracker.canUndo,
            canRedo: historyTracker.canRedo,
            isClipboardActive: drawerMode == .clipboard,
            isEmojiActive: drawerMode == .emoji,
            isSettingsActive: drawerMode == .settings
        )
    }

    // MARK: - Key Preview Callout & Long-Press Alternatives
    private func showCallout(for keyView: KeyboardGlassKeyView, showFlickHint: String?) {
        guard settings.enableKeyPopups else { return }
        calloutKey = keyView
        let text: String
        switch keyView.spec.kind {
        case .character(let ch): text = ch
        case .comma: text = ","
        case .period: text = "."
        default: return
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

        let size = CGSize(width: calloutWidth, height: calloutHeight)
        let showHint = (showFlickHint != nil && calloutHeight >= 46)
        let useCompactFont = calloutHeight < 50

        keyCalloutView.frame = CGRect(x: clampedX, y: clampedY, width: calloutWidth, height: calloutHeight)

        // Reuse cached shadowPath, cornerRadius, subview frames & UIFont across same-size taps.
        if size != cachedCalloutSize {
            cachedCalloutSize = size
            let cornerR: CGFloat = min(16, calloutHeight * 0.28)
            keyCalloutView.layer.cornerRadius = cornerR
            keyCalloutView.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: cornerR).cgPath
            cachedCalloutHasHint = !showHint // force label frame update below
        }
        if showHint != cachedCalloutHasHint {
            cachedCalloutHasHint = showHint
            if showHint {
                keyCalloutLabel.frame = CGRect(x: 0, y: 2, width: calloutWidth, height: calloutHeight - 15)
                keyCalloutSubLabel.frame = CGRect(x: 0, y: calloutHeight - 16, width: calloutWidth, height: 13)
                keyCalloutSubLabel.isHidden = false
            } else {
                keyCalloutLabel.frame = CGRect(origin: .zero, size: size)
                keyCalloutSubLabel.isHidden = true
            }
        }
        if useCompactFont != cachedCalloutCompactFont {
            cachedCalloutCompactFont = useCompactFont
            keyCalloutLabel.font = useCompactFont ? calloutFontCompact : calloutFontRegular
        }
        if showHint, let hint = showFlickHint {
            keyCalloutSubLabel.text = "↓ \(hint)"
        }
        keyCalloutLabel.text = text
        if keyCalloutView.isHidden { keyCalloutView.isHidden = false }
    }

    private func hideCallout() {
        calloutKey = nil
        keyCalloutView.isHidden = true
    }

    /// Runs `action` if the finger is still resting on its key after `milliseconds`.
    private func afterHold(_ session: TouchSession, milliseconds: Int, perform action: @escaping (TouchSession) -> Void) {
        cancelLongPress()
        let id = session.id
        longPressOwner = id
        longPressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled, let self, self.longPressOwner == id,
                  let live = self.activeSessions[id], !live.committed,
                  live.mode == .pending else { return }
            action(live)
        }
    }

    private func scheduleLongPress(for session: TouchSession) {
        cancelLongPress()
        guard !session.currentKey.spec.alternatives.isEmpty else { return }
        afterHold(session, milliseconds: 420) { [weak self] live in
            live.mode = .longPressPopup
            self?.presentAlternatives(for: live.currentKey)
        }
    }

    private func holdHaptic() {
        if settings.enableHaptics { triggerHaptic(scale: 1.0) }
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
            let label = UILabel()
            label.text = alt
            label.textAlignment = .center
            label.font = .systemFont(ofSize: alt.count > 2 ? 13 : 19, weight: .medium)
            label.textColor = isDarkTheme ? .white : .label
            label.layer.cornerRadius = 8
            label.clipsToBounds = true
            stack.addArrangedSubview(label)
            alternateLabels.append(label)
        }

        popup.addSubview(stack)
        view.addSubview(popup)
        alternatePopupView = popup
    }

    private func insertAlternate(_ text: String) {
        dismissAlternatives()
        separateFromSwipedWord(text)
        insertKeyText(text)
        typedOnPage = currentPage != .letters
        if shiftState == .shifted && !isShiftHeld { setShiftStateInPlace(.lowercase) }
        refreshSuggestions()
        refreshTopBar()
    }

    /// Slide-to-select, as on the system keyboard: the nearest option above the finger lights up.
    private func highlightAlternate(at point: CGPoint) {
        guard let popup = alternatePopupView, !alternateLabels.isEmpty else { return }
        let fraction = (point.x - popup.frame.minX) / max(1, popup.frame.width)
        let index = max(0, min(alternateLabels.count - 1, Int(fraction * CGFloat(alternateLabels.count))))
        let next = point.y < popup.frame.maxY + 70 ? index : nil
        guard next != highlightedAlternate else { return }
        highlightedAlternate = next
        for (i, label) in alternateLabels.enumerated() {
            label.backgroundColor = i == next ? UIColor.systemBlue.withAlphaComponent(0.55) : .clear
        }
    }

    private func dismissAlternatives() {
        alternateLabels.removeAll()
        highlightedAlternate = nil
        alternatePopupView?.removeFromSuperview()
        alternatePopupView = nil
    }

    // MARK: - iOS 27 Hold-123 Quick Menu (Settings + One-Handed Switcher)
    private func presentModeMenu(for keyView: KeyboardGlassKeyView) {
        dismissModeMenu()
        dismissAlternatives()
        hideCallout()

        let showOneHanded = (!isRegularPad && traitCollection.verticalSizeClass != .compact)
        let menuWidth: CGFloat = showOneHanded ? 220 : 190
        let menuHeight: CGFloat = showOneHanded ? 104 : 56
        let cornerRadius: CGFloat = 26
        let keyRect = keyView.convert(keyView.bounds, to: view)
        let x = max(6, min(view.bounds.width - menuWidth - 6, keyRect.minX))
        let y = max(4, keyRect.minY - menuHeight - 8)

        // Outer shadow host (unclipped) + inner Liquid Glass surface (clipped continuous capsule).
        let card = UIView(frame: CGRect(x: x, y: y, width: menuWidth, height: menuHeight))
        card.backgroundColor = .clear
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = isDarkTheme ? 0.44 : 0.20
        card.layer.shadowOffset = CGSize(width: 0, height: 10)
        card.layer.shadowRadius = 22
        card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: cornerRadius).cgPath

        let effect: UIVisualEffect
        if #available(iOS 26.0, *), settings.useNativeGlassEffect, !UIAccessibility.isReduceTransparencyEnabled {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = false
            glass.tintColor = isDarkTheme
                ? UIColor(white: 0.14, alpha: 0.32)
                : UIColor(white: 0.96, alpha: 0.38)
            effect = glass
        } else {
            effect = UIBlurEffect(style: isDarkTheme ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        }
        let glassView = UIVisualEffectView(effect: effect)
        glassView.frame = card.bounds
        glassView.layer.cornerRadius = cornerRadius
        glassView.layer.cornerCurve = .continuous
        glassView.clipsToBounds = true
        glassView.layer.borderWidth = 0.5
        glassView.layer.borderColor = isDarkTheme
            ? UIColor.white.withAlphaComponent(0.24).cgColor
            : UIColor.white.withAlphaComponent(0.75).cgColor
        card.addSubview(glassView)
        let host = glassView.contentView

        // Row 1: Settings…
        let settingsRow = UIView(frame: CGRect(x: 8, y: 10, width: menuWidth - 16, height: 36))
        settingsRow.layer.cornerRadius = 18
        settingsRow.layer.cornerCurve = .continuous
        let settingsLabel = UILabel(frame: settingsRow.bounds.insetBy(dx: 14, dy: 0))
        settingsLabel.text = "Keyboard Settings…"
        settingsLabel.font = .systemFont(ofSize: 16, weight: .regular)
        settingsLabel.textColor = isDarkTheme ? .white : .label
        settingsRow.addSubview(settingsLabel)
        host.addSubview(settingsRow)
        modeMenuTargets.append((item: .settings, view: settingsRow))

        // Row 2: One-Handed Left / Full / Right icon strip (matches native iOS 27).
        if showOneHanded {
            let modes = OneHandedMode.allCases
            let rowY: CGFloat = 54
            let rowW = menuWidth - 16
            let itemW = floor(rowW / CGFloat(modes.count))
            let iconConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
            for (idx, mode) in modes.enumerated() {
                let pill = UIView(frame: CGRect(x: 8 + CGFloat(idx) * itemW, y: rowY, width: itemW, height: 40))
                pill.layer.cornerRadius = 20
                pill.layer.cornerCurve = .continuous
                let icon = UIImageView(frame: pill.bounds)
                icon.contentMode = .center
                icon.image = UIImage(systemName: mode.systemImage, withConfiguration: iconConfig)
                icon.tintColor = isDarkTheme ? .white : .label
                pill.addSubview(icon)
                host.addSubview(pill)
                modeMenuTargets.append((item: .oneHanded(mode), view: pill))
            }
        }

        view.addSubview(card)
        modeMenuView = card
        // Start with the currently active one-handed icon softly highlighted.
        highlightedModeMenuItem = nil
        updateModeMenuHighlight()
    }

    private func highlightModeMenu(at point: CGPoint) {
        guard let card = modeMenuView else { return }
        let local = card.convert(point, from: view)
        var next: ModeMenuItem? = nil
        if local.x >= -14 && local.x <= card.bounds.width + 14 &&
            local.y >= -14 && local.y <= card.bounds.height + 14 {
            for target in modeMenuTargets {
                if target.view.frame.insetBy(dx: -4, dy: -4).contains(local) {
                    next = target.item
                    break
                }
            }
        }
        guard next != highlightedModeMenuItem else { return }
        highlightedModeMenuItem = next
        if next != nil {
            triggerHaptic(scale: 0.56)
        }
        updateModeMenuHighlight()
    }

    private func updateModeMenuHighlight() {
        let activeFill = isDarkTheme
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor.black.withAlphaComponent(0.08)
        let hoverFill = isDarkTheme
            ? UIColor.white.withAlphaComponent(0.24)
            : UIColor.black.withAlphaComponent(0.14)
        for target in modeMenuTargets {
            if highlightedModeMenuItem == target.item {
                target.view.backgroundColor = hoverFill
            } else if case .oneHanded(let mode) = target.item, mode == settings.oneHandedMode {
                target.view.backgroundColor = activeFill
            } else {
                target.view.backgroundColor = .clear
            }
        }
    }

    private func dismissModeMenu() {
        modeMenuTargets.removeAll()
        highlightedModeMenuItem = nil
        modeMenuView?.removeFromSuperview()
        modeMenuView = nil
    }

    // MARK: - iPad Floating Gestures
    @objc private func handlePinchFloating(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed,
              isFloatingPadMode ? gesture.scale > 1.25 : gesture.scale < 0.75 else { return }
        gesture.state = .cancelled
        // The second finger committed the key under the first one, if that finger is still down.
        let (session, deleted) = lastRollover
        let rolledOver = session.map { activeSessions[$0.id] === $0 } == true
        cancelActiveTouches()
        if rolledOver {
            if let deleted { insertText(deleted) } else { performBackspace() }
        }
        toggleFloating()
    }

    private func toggleFloating() {
        settings.iPadFloatingMode.toggle()
        SharedStore.shared.saveSettings(settings)
        applyHeightConstraint()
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
        finishHeldCharacters()
        cancelActiveTouches()
        drawerMode = (drawerMode == mode) ? .none : mode
        clipboardStatusMessage = nil
        keysSurface.isHidden = (drawerMode != .none)
        if drawerMode != .none {
            oneHandedExpandButton.isHidden = true
        } else {
            flushPendingSettingsIfNeeded()
            laidOutSize = .zero
            keysSurface.setNeedsLayout()
        }
        openDrawer?.isHidden = true
        switch drawerMode {
        case .none: openDrawer = nil
        case .clipboard: openDrawer = clipboardDrawer
        case .emoji: openDrawer = emojiDrawer
        case .settings: openDrawer = settingsDrawer
        }
        openDrawer?.isHidden = false
        applyHeightConstraint(forceHostResize: true)
        if drawerMode == .none {
            layoutKeyFrames()
        }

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
        refreshFieldTraitsIfNeeded()
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true]
        )
        // Never persist copied text from sensitive fields (password/OTP/card) into history.
        guard !cachedIsSensitiveField else {
            clipboardStatusMessage = "Copied (not saved from sensitive field)."
            return
        }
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

        // Never silently capture pasteboard content while focused in a password/OTP/credit-card field.
        if silent {
            refreshFieldTraitsIfNeeded()
            guard !cachedIsSensitiveField else { return }
        }

        guard UIPasteboard.general.hasStrings else {
            if !silent {
                clipboardStatusMessage = "Clipboard is empty or contains non-text content."
                if drawerMode == .clipboard {
                    clipboardDrawer.update(
                        items: clipboardStore.items,
                        isDark: isDarkTheme,
                        hasFullAccess: hasFullAccess,
                        statusMessage: clipboardStatusMessage
                    )
                }
            }
            return
        }

        if let text = UIPasteboard.general.string,
           text.utf8.count <= 64 * 1024,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let saved = clipboardStore.add(text, sourceNote: silent ? "ClipboardAuto" : "Clipboard")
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
            if isAutocorrectAllowedForField() {
                AutocorrectEngine.shared.rememberWord(old)
            }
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
        triggerHaptic(scale: 0.85)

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
            guard UIPasteboard.general.hasStrings,
                  let rawText = UIPasteboard.general.string, !rawText.isEmpty,
                  rawText.utf8.count <= 64 * 1024 else { return }
            let sanitized = rawText.contains("\0") ? rawText.replacingOccurrences(of: "\0", with: "") : rawText
            guard !sanitized.isEmpty else { return }
            insertText(sanitized)
            refreshSuggestions()
            refreshTopBar()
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
        let mode = settings.topBarMode, isFloatingPad = isFloatingPadMode
        // The bar shows only so many, so a new pin replaces the oldest visible one.
        func pin(_ list: inout [TopBarAction], other: Int) {
            let visible = mode == .hybrid ? (isFloatingPad ? 1 : 2) : max(1, (isFloatingPad ? 5 : 7) - other)
            if list.count >= visible { list.removeFirst() }
            list.insert(action, at: min(visible - 1, list.count))
        }
        switch placement {
        case .off: break
        case .left: pin(&settings.leftPinnedActions, other: settings.rightPinnedActions.count)
        case .right: pin(&settings.rightPinnedActions, other: settings.leftPinnedActions.count)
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
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        if enabled { triggerHaptic(scale: 1.0) }
    }

    func settingsDrawerDidChangeHapticIntensity(_ intensity: Double, persist: Bool) {
        let clamped = min(max(intensity, 0.15), 1.0)
        settings.hapticIntensity = clamped
        settingsDirty = true
        if persist {
            flushPendingSettingsIfNeeded()
            settingsDrawerHaptic()
        } else {
            let step = Int(round(clamped * 20))
            if step != lastHapticSliderStep {
                lastHapticSliderStep = step
                settingsDrawerHaptic()
            }
        }
    }

    func settingsDrawerDidToggleCommaAndPeriod(_ enabled: Bool) {
        settings.showCommaAndPeriod = enabled
        SharedStore.shared.saveSettings(settings)
        rebuildKeys()
    }

    func settingsDrawerDidToggleNumberRow(_ enabled: Bool) {
        settings.showNumberRow = enabled
        SharedStore.shared.saveSettings(settings)
        applyHeightConstraint()
        rebuildKeys()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
    }

    func settingsDrawerDidChangeNumberRowHeightScale(_ scale: Double, persist: Bool) {
        let clamped = min(max(scale, 0.62), 1.0)
        settings.numberRowHeightScale = clamped
        settingsDirty = true
        if persist { flushPendingSettingsIfNeeded() }
        applyHeightConstraint(forceHostResize: true)
        laidOutSize = .zero
        keysSurface.setNeedsLayout()
        if drawerMode == .none {
            layoutKeyFrames()
        }
    }

    func settingsDrawerDidChangeKeyboardHeightScale(_ scale: Double, persist: Bool) {
        let clamped = min(max(scale, 0.80), 1.25)
        settings.keyboardHeightScale = clamped
        settingsDirty = true
        if persist { flushPendingSettingsIfNeeded() }
        applyHeightConstraint(forceHostResize: true)
        laidOutSize = .zero
        keysSurface.setNeedsLayout()
        if drawerMode == .none {
            layoutKeyFrames()
        }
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
        rebuildKeys()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        refreshTopBar()
    }

    func settingsDrawerDidToggleBubbleTopBar(_ enabled: Bool) {
        settings.bubbleTopBarActions = enabled
        SharedStore.shared.saveSettings(settings)
        refreshTopBar()
    }

    func settingsDrawerDidSetSpaceSideKey(_ action: SpaceSideKeyAction, placement: ShortcutPlacement) {
        switch placement {
        case .off:
            if settings.leftSpaceSideKey == action { settings.leftSpaceSideKey = .comma }
            if settings.rightSpaceSideKey == action { settings.rightSpaceSideKey = .period }
        case .left:
            if settings.rightSpaceSideKey == action { settings.rightSpaceSideKey = .period }
            settings.leftSpaceSideKey = action
        case .right:
            if settings.leftSpaceSideKey == action { settings.leftSpaceSideKey = .comma }
            settings.rightSpaceSideKey = action
        }
        SharedStore.shared.saveSettings(settings)
        rebuildKeys()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
    }

    func settingsDrawerDidUpdateCustomSpaceButton(_ config: CustomSpaceButtonConfig) {
        settings.customSpaceButton = config.sanitized()
        SharedStore.shared.saveSettings(settings)
        rebuildKeys()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
    }

    func settingsDrawerDidRequestPasteCustomURL() {
        guard hasFullAccess, UIPasteboard.general.hasStrings,
              let raw = UIPasteboard.general.string,
              let valid = CustomSpaceButtonConfig.validatedLaunchURL(from: raw) else {
            triggerHaptic(scale: 0.45)
            return
        }
        var cfg = settings.customSpaceButton
        cfg.mode = .url
        cfg.urlString = valid.absoluteString
        settings.customSpaceButton = cfg.sanitized()
        SharedStore.shared.saveSettings(settings)
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        triggerHaptic(scale: 0.9)
    }

    func settingsDrawerDidRequestPasteCustomSymbol() {
        guard hasFullAccess, UIPasteboard.general.hasStrings,
              let raw = UIPasteboard.general.string else {
            triggerHaptic(scale: 0.45)
            return
        }
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, candidate.count <= 64,
              UIImage(systemName: candidate) != nil else {
            triggerHaptic(scale: 0.45)
            return
        }
        var cfg = settings.customSpaceButton
        cfg.sfSymbol = candidate
        settings.customSpaceButton = cfg.sanitized()
        SharedStore.shared.saveSettings(settings)
        rebuildKeys()
        settingsDrawer.update(settings: settings, isDark: isDarkTheme)
        triggerHaptic(scale: 0.9)
    }

    private func handleCustomSpaceButtonTap() {
        let cfg = settings.customSpaceButton
        switch cfg.mode {
        case .action:
            topBarDidTapAction(cfg.action)
        case .url:
            guard hasFullAccess,
                  let url = CustomSpaceButtonConfig.validatedLaunchURL(from: cfg.urlString) else {
                triggerHaptic(scale: 0.45)
                return
            }
            openExternalURL(url)
        }
    }

    /// Walks the UIResponder chain to open a strictly validated app/Shortcuts URL from the keyboard extension.
    private func openExternalURL(_ url: URL) {
        let selector = NSSelectorFromString("openURL:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                return
            }
            responder = current.next
        }
    }

    func settingsDrawerDidClose() {
        toggleDrawer(.settings)
    }
}
