import UIKit

enum ShortcutPlacement: Int {
    case off = 0
    case left = 1
    case right = 2
}

@MainActor
protocol SettingsDrawerDelegate: AnyObject {
    func settingsDrawerDidChangeAutocorrectIntensity(_ intensity: AutocorrectIntensity)
    func settingsDrawerDidChangeTopBarMode(_ mode: TopBarDisplayMode)
    func settingsDrawerDidSetShortcutPlacement(_ action: TopBarAction, placement: ShortcutPlacement)
    func settingsDrawerDidToggleAutoCapitalize(_ enabled: Bool)
    func settingsDrawerDidToggleDoubleSpacePeriod(_ enabled: Bool)
    func settingsDrawerDidToggleKeyPopups(_ enabled: Bool)
    func settingsDrawerDidToggleHaptics(_ enabled: Bool)
    func settingsDrawerDidChangeHapticIntensity(_ intensity: Double, persist: Bool)
    func settingsDrawerDidToggleCommaAndPeriod(_ enabled: Bool)
    func settingsDrawerDidToggleNumberRow(_ enabled: Bool)
    func settingsDrawerDidChangeNumberRowHeightScale(_ scale: Double, persist: Bool)
    func settingsDrawerDidChangeKeyboardHeightScale(_ scale: Double, persist: Bool)
    func settingsDrawerDidToggleKeyFlicks(_ enabled: Bool)
    func settingsDrawerDidToggleSymbolFlickHints(_ enabled: Bool)
    func settingsDrawerDidToggleShowTopBar(_ enabled: Bool)
    func settingsDrawerDidToggleBubbleTopBar(_ enabled: Bool)
    func settingsDrawerDidSetSpaceSideKey(_ action: SpaceSideKeyAction, placement: ShortcutPlacement)
    func settingsDrawerDidClose()
}

/// Scroll view subclass that gives immediate touches to sliders and never cancels an active
/// slider drag (Keyboard Height, Number Row Height, Haptic Intensity) into vertical scrolling.
private final class DrawerControlScrollView: UIScrollView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        delaysContentTouches = false
        canCancelContentTouches = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UISlider || view is UISwitch || view is UISegmentedControl {
            return false
        }
        return super.touchesShouldCancel(in: view)
    }
}

/// Clean grouped-inset Liquid Glass quick settings drawer embedded inside the keyboard extension.
/// Built on shared `DrawerChrome` tokens so alignment, margins, borders, and icon weights match
/// `ClipboardDrawerView` and `EmojiDrawerView` pixel-for-pixel.
final class SettingsDrawerView: UIView {
    weak var delegate: SettingsDrawerDelegate?

    private let headerLabel = UILabel()
    private let titleGlass = DrawerGlassCapsule()
    private let tabsGlass = DrawerGlassCapsule()
    private let closeGlass = DrawerGlassCapsule()
    private let sectionTabs = UISegmentedControl(items: ["Typing", "Top Bar"])
    private let scrollContainer = DrawerScrollEdgeContainer(
        topClearHeight: DrawerMetrics.topInset + DrawerMetrics.headerHeight - 2,
        topFadeHeight: 12,
        bottomFadeHeight: 16
    )
    private lazy var closeButton = DrawerIconButton(
        systemImage: "xmark",
        accessibilityLabel: "Close Quick Settings",
        pointSize: 11,
        weight: .bold
    ) { [weak self] in
        self?.delegate?.settingsDrawerDidClose()
    }

    // Typing tab
    private let typingScrollView = DrawerControlScrollView()
    private let typingStack = UIStackView()
    private let autocorrectHeader = DrawerSectionHeader(title: "Autocorrect")
    private let autocorrectCard = DrawerGroupedCard()
    private let intensityControl = UISegmentedControl(items: AutocorrectIntensity.allCases.map(\.title))
    private let behaviorHeader = DrawerSectionHeader(title: "Typing & Feel")
    private let behaviorCard = DrawerGroupedCard()
    private let autoCapSwitch = UISwitch()
    private let doubleSpaceSwitch = UISwitch()
    private let keyPopupSwitch = UISwitch()
    private let hapticsSwitch = UISwitch()
    private let hapticIntensitySlider = UISlider()
    private let hapticIntensityValueLabel = UILabel()
    private var hapticIntensityRow: UIView?
    private let keyFlicksSwitch = UISwitch()
    private let symbolHintsSwitch = UISwitch()
    private let numberRowSwitch = UISwitch()
    private let numberRowHeightSlider = UISlider()
    private let numberRowHeightValueLabel = UILabel()
    private var numberRowHeightRow: UIView?
    private let keyboardHeightSlider = UISlider()
    private let keyboardHeightValueLabel = UILabel()
    private let commaPeriodSwitch = UISwitch()

    // Top Bar tab
    private let topBarScrollView = DrawerControlScrollView()
    private let topBarStack = UIStackView()
    private let styleCard = DrawerGroupedCard()
    private let showTopBarSwitch = UISwitch()
    private let topBarModeControl = UISegmentedControl(items: ["Predictions", "Shortcuts", "Hybrid"])
    private let bubbleBarSwitch = UISwitch()
    private let shortcutsHeader = DrawerSectionHeader(title: "Shortcuts")
    private let shortcutsCard = DrawerGroupedCard()
    private let spaceSideHeader = DrawerSectionHeader(title: "Spacebar Keys")
    private let spaceSideCard = DrawerGroupedCard()
    private var topBarModeRowContainer: UIView?
    private var bubbleBarRowView: UIView?
    private var shortcutControls: [(action: TopBarAction, icon: UIImageView, control: UISegmentedControl)] = []
    private var spaceSideControls: [(action: SpaceSideKeyAction, icon: UIImageView, label: UILabel, control: UISegmentedControl)] = []

    private var primaryLabels: [UILabel] = []
    private var appliedThemeDark: Bool?
    private var appliedReduceTransparency: Bool?
    private var appliedPalette: DrawerPalette?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear

        let headerBar = UIView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollContainer)

        setupTypingTab()
        setupTopBarTab()

        addSubview(headerBar)

        headerLabel.text = "Settings"
        headerLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        titleGlass.contentView.addSubview(headerLabel)
        headerBar.addSubview(titleGlass)

        sectionTabs.selectedSegmentIndex = 0
        sectionTabs.backgroundColor = .clear
        sectionTabs.setBackgroundImage(UIImage(), for: .normal, barMetrics: .default)
        sectionTabs.setDividerImage(UIImage(), forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
        sectionTabs.translatesAutoresizingMaskIntoConstraints = false
        sectionTabs.addAction(UIAction { [weak self] _ in
            self?.applySelectedTab()
        }, for: .valueChanged)
        tabsGlass.contentView.addSubview(sectionTabs)
        headerBar.addSubview(tabsGlass)

        closeGlass.contentView.addSubview(closeButton)
        headerBar.addSubview(closeGlass)

        let topContentInset = DrawerMetrics.topInset + DrawerMetrics.headerHeight + DrawerMetrics.headerBottomSpacing
        DrawerScrollEdgeContainer.configureSoftEdges(on: typingScrollView, topInset: topContentInset, bottomInset: 14)
        DrawerScrollEdgeContainer.configureSoftEdges(on: topBarScrollView, topInset: topContentInset, bottomInset: 14)
        typingScrollView.contentOffset = CGPoint(x: 0, y: -topContentInset)
        topBarScrollView.contentOffset = CGPoint(x: 0, y: -topContentInset)

        NSLayoutConstraint.activate([
            scrollContainer.topAnchor.constraint(equalTo: topAnchor),
            scrollContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerBar.topAnchor.constraint(equalTo: topAnchor, constant: DrawerMetrics.topInset),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DrawerMetrics.horizontalInset),
            headerBar.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            titleGlass.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            titleGlass.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleGlass.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            headerLabel.leadingAnchor.constraint(equalTo: titleGlass.contentView.leadingAnchor, constant: 12),
            headerLabel.trailingAnchor.constraint(equalTo: titleGlass.contentView.trailingAnchor, constant: -12),
            headerLabel.centerYAnchor.constraint(equalTo: titleGlass.contentView.centerYAnchor),

            tabsGlass.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor),
            tabsGlass.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            tabsGlass.widthAnchor.constraint(equalToConstant: 156),
            tabsGlass.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            sectionTabs.leadingAnchor.constraint(equalTo: tabsGlass.contentView.leadingAnchor, constant: 2),
            sectionTabs.trailingAnchor.constraint(equalTo: tabsGlass.contentView.trailingAnchor, constant: -2),
            sectionTabs.centerYAnchor.constraint(equalTo: tabsGlass.contentView.centerYAnchor),
            sectionTabs.heightAnchor.constraint(equalToConstant: DrawerMetrics.controlHeight),

            closeGlass.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            closeGlass.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeGlass.widthAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),
            closeGlass.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            closeButton.centerXAnchor.constraint(equalTo: closeGlass.contentView.centerXAnchor),
            closeButton.centerYAnchor.constraint(equalTo: closeGlass.contentView.centerYAnchor),

            typingStack.topAnchor.constraint(equalTo: typingScrollView.contentLayoutGuide.topAnchor),
            typingStack.leadingAnchor.constraint(equalTo: typingScrollView.contentLayoutGuide.leadingAnchor, constant: DrawerMetrics.horizontalInset),
            typingStack.trailingAnchor.constraint(equalTo: typingScrollView.contentLayoutGuide.trailingAnchor, constant: -DrawerMetrics.horizontalInset),
            typingStack.bottomAnchor.constraint(equalTo: typingScrollView.contentLayoutGuide.bottomAnchor, constant: -6),
            typingStack.widthAnchor.constraint(equalTo: typingScrollView.frameLayoutGuide.widthAnchor, constant: -(DrawerMetrics.horizontalInset * 2)),

            topBarStack.topAnchor.constraint(equalTo: topBarScrollView.contentLayoutGuide.topAnchor),
            topBarStack.leadingAnchor.constraint(equalTo: topBarScrollView.contentLayoutGuide.leadingAnchor, constant: DrawerMetrics.horizontalInset),
            topBarStack.trailingAnchor.constraint(equalTo: topBarScrollView.contentLayoutGuide.trailingAnchor, constant: -DrawerMetrics.horizontalInset),
            topBarStack.bottomAnchor.constraint(equalTo: topBarScrollView.contentLayoutGuide.bottomAnchor, constant: -6),
            topBarStack.widthAnchor.constraint(equalTo: topBarScrollView.frameLayoutGuide.widthAnchor, constant: -(DrawerMetrics.horizontalInset * 2))
        ])
    }

    private func setupTypingTab() {
        typingScrollView.showsVerticalScrollIndicator = false
        scrollContainer.installScrollView(typingScrollView)

        typingStack.axis = .vertical
        typingStack.spacing = 6
        typingStack.translatesAutoresizingMaskIntoConstraints = false
        typingScrollView.addSubview(typingStack)

        // Autocorrect grouped card
        let intensityContainer = UIView()
        intensityContainer.translatesAutoresizingMaskIntoConstraints = false

        intensityControl.translatesAutoresizingMaskIntoConstraints = false
        intensityControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let all = AutocorrectIntensity.allCases
            let idx = max(0, min(all.count - 1, self.intensityControl.selectedSegmentIndex))
            self.delegate?.settingsDrawerDidChangeAutocorrectIntensity(all[idx])
        }, for: .valueChanged)
        intensityContainer.addSubview(intensityControl)

        NSLayoutConstraint.activate([
            intensityControl.topAnchor.constraint(equalTo: intensityContainer.topAnchor, constant: 8),
            intensityControl.leadingAnchor.constraint(equalTo: intensityContainer.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            intensityControl.trailingAnchor.constraint(equalTo: intensityContainer.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding),
            intensityControl.heightAnchor.constraint(equalToConstant: DrawerMetrics.controlHeight),
            intensityControl.bottomAnchor.constraint(equalTo: intensityContainer.bottomAnchor, constant: -8)
        ])
        autocorrectCard.addRow(intensityContainer)

        // Typing & Feel grouped card (single inset group with crisp hairlines)
        let kbHeightBuilt = makeSliderRow(
            title: "Keyboard Height",
            slider: keyboardHeightSlider,
            valueLabel: keyboardHeightValueLabel,
            min: 0.80,
            max: 1.25,
            snapToOne: true
        ) { [weak self] value, persist in
            self?.delegate?.settingsDrawerDidChangeKeyboardHeightScale(Double(value), persist: persist)
        }
        primaryLabels.append(kbHeightBuilt.label)
        behaviorCard.addRow(kbHeightBuilt.row)

        let hapticIntensityBuilt = makeSliderRow(
            title: "Haptic Intensity",
            slider: hapticIntensitySlider,
            valueLabel: hapticIntensityValueLabel,
            min: 0.15,
            max: 1.00,
            snapToOne: false
        ) { [weak self] value, persist in
            self?.delegate?.settingsDrawerDidChangeHapticIntensity(Double(value), persist: persist)
        }
        primaryLabels.append(hapticIntensityBuilt.label)
        hapticIntensityRow = hapticIntensityBuilt.row

        let numHeightBuilt = makeSliderRow(
            title: "Number Row Height",
            slider: numberRowHeightSlider,
            valueLabel: numberRowHeightValueLabel,
            min: 0.62,
            max: 1.00,
            snapToOne: false
        ) { [weak self] value, persist in
            self?.delegate?.settingsDrawerDidChangeNumberRowHeightScale(Double(value), persist: persist)
        }
        primaryLabels.append(numHeightBuilt.label)
        numberRowHeightRow = numHeightBuilt.row

        let toggleItems: [(String, UISwitch, () -> Void)] = [
            ("Auto-Capitalize", autoCapSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleAutoCapitalize(self.autoCapSwitch.isOn)
            }),
            ("Double-Space Period", doubleSpaceSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleDoubleSpacePeriod(self.doubleSpaceSwitch.isOn)
            }),
            ("Key Preview Popups", keyPopupSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleKeyPopups(self.keyPopupSwitch.isOn)
            }),
            ("Haptic Feedback", hapticsSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleHaptics(self.hapticsSwitch.isOn)
            }),
            ("Pull-Down Key Flicks", keyFlicksSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleKeyFlicks(self.keyFlicksSwitch.isOn)
            }),
            ("Symbol Flick Hints", symbolHintsSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleSymbolFlickHints(self.symbolHintsSwitch.isOn)
            }),
            ("Dedicated , and . Keys", commaPeriodSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleCommaAndPeriod(self.commaPeriodSwitch.isOn)
            }),
            ("Number Row", numberRowSwitch, { [weak self] in
                guard let self else { return }
                self.delegate?.settingsDrawerDidToggleNumberRow(self.numberRowSwitch.isOn)
            })
        ]
        for (title, toggle, handler) in toggleItems {
            let built = DrawerStyle.makeToggleRow(title: title, toggle: toggle, onChange: handler)
            primaryLabels.append(built.label)
            behaviorCard.addRow(built.row)
            if title == "Haptic Feedback", let hapticRow = hapticIntensityRow {
                behaviorCard.addRow(hapticRow)
            }
            if title == "Number Row", let numHeightRow = numberRowHeightRow {
                behaviorCard.addRow(numHeightRow)
            }
        }

        typingStack.addArrangedSubview(autocorrectHeader)
        typingStack.addArrangedSubview(autocorrectCard)
        typingStack.setCustomSpacing(DrawerMetrics.sectionSpacing, after: autocorrectCard)
        typingStack.addArrangedSubview(behaviorHeader)
        typingStack.addArrangedSubview(behaviorCard)
    }

    private func setupTopBarTab() {
        topBarScrollView.showsVerticalScrollIndicator = false
        topBarScrollView.isHidden = true
        scrollContainer.installScrollView(topBarScrollView)

        topBarStack.axis = .vertical
        topBarStack.spacing = 6
        topBarStack.translatesAutoresizingMaskIntoConstraints = false
        topBarScrollView.addSubview(topBarStack)

        // Single grouped card for Show Top Bar + Style + Bubbled Side Buttons
        let showBarBuilt = DrawerStyle.makeToggleRow(title: "Show Top Bar", toggle: showTopBarSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleShowTopBar(self.showTopBarSwitch.isOn)
        }
        primaryLabels.append(showBarBuilt.label)
        styleCard.addRow(showBarBuilt.row)

        let modeContainer = UIView()
        modeContainer.translatesAutoresizingMaskIntoConstraints = false

        topBarModeControl.translatesAutoresizingMaskIntoConstraints = false
        topBarModeControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let modes = TopBarDisplayMode.allCases
            let idx = max(0, min(modes.count - 1, self.topBarModeControl.selectedSegmentIndex))
            self.delegate?.settingsDrawerDidChangeTopBarMode(modes[idx])
        }, for: .valueChanged)
        modeContainer.addSubview(topBarModeControl)

        NSLayoutConstraint.activate([
            topBarModeControl.topAnchor.constraint(equalTo: modeContainer.topAnchor, constant: 8),
            topBarModeControl.leadingAnchor.constraint(equalTo: modeContainer.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            topBarModeControl.trailingAnchor.constraint(equalTo: modeContainer.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding),
            topBarModeControl.heightAnchor.constraint(equalToConstant: DrawerMetrics.controlHeight),
            topBarModeControl.bottomAnchor.constraint(equalTo: modeContainer.bottomAnchor, constant: -8)
        ])
        topBarModeRowContainer = modeContainer
        styleCard.addRow(modeContainer)

        let bubbleBuilt = DrawerStyle.makeToggleRow(title: "Bubbled Side Buttons", toggle: bubbleBarSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleBubbleTopBar(self.bubbleBarSwitch.isOn)
        }
        primaryLabels.append(bubbleBuilt.label)
        bubbleBarRowView = bubbleBuilt.row
        styleCard.addRow(bubbleBuilt.row)

        // Single grouped card for all Top Bar Shortcuts
        for action in TopBarAction.allCases {
            let built = makeShortcutRow(for: action)
            shortcutsCard.addRow(built.row, leadingSeparatorInset: 38)
        }

        // Single grouped card for Spacebar-side shortcuts (shown when Top Bar is disabled)
        for action in SpaceSideKeyAction.allCases {
            let built = makeSpaceSideRow(for: action)
            spaceSideCard.addRow(built.row, leadingSeparatorInset: 38)
        }

        topBarStack.addArrangedSubview(styleCard)
        topBarStack.setCustomSpacing(DrawerMetrics.sectionSpacing, after: styleCard)
        topBarStack.addArrangedSubview(shortcutsHeader)
        topBarStack.addArrangedSubview(shortcutsCard)
        topBarStack.addArrangedSubview(spaceSideHeader)
        topBarStack.addArrangedSubview(spaceSideCard)
    }

    private func makeShortcutRow(for action: TopBarAction) -> (row: UIView, icon: UIImageView, label: UILabel, control: UISegmentedControl) {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(
            image: UIImage(
                systemName: action.filledSystemImage,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            )
        )
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(icon)

        let label = UILabel()
        label.text = action.title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        let seg = UISegmentedControl(items: ["Off", "L", "R"])
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.addAction(UIAction { [weak self, weak seg] _ in
            guard let self, let seg,
                  let placement = ShortcutPlacement(rawValue: seg.selectedSegmentIndex) else { return }
            self.delegate?.settingsDrawerDidSetShortcutPlacement(action, placement: placement)
        }, for: .valueChanged)
        row.addSubview(seg)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: DrawerMetrics.rowHeight),
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: seg.leadingAnchor, constant: -8),
            seg.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding),
            seg.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            seg.widthAnchor.constraint(equalToConstant: 102),
            seg.heightAnchor.constraint(equalToConstant: 24)
        ])

        primaryLabels.append(label)
        shortcutControls.append((action: action, icon: icon, control: seg))
        return (row, icon, label, seg)
    }

    private func makeSpaceSideRow(for action: SpaceSideKeyAction) -> (row: UIView, icon: UIImageView, label: UILabel, control: UISegmentedControl) {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let glyphName = action.topBarAction?.filledSystemImage
        let icon = UIImageView(
            image: glyphName.flatMap {
                UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
            }
        )
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(icon)

        let label = UILabel()
        label.text = action.title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        let seg = UISegmentedControl(items: ["Off", "L", "R"])
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.addAction(UIAction { [weak self, weak seg] _ in
            guard let self, let seg,
                  let placement = ShortcutPlacement(rawValue: seg.selectedSegmentIndex) else { return }
            self.delegate?.settingsDrawerDidSetSpaceSideKey(action, placement: placement)
        }, for: .valueChanged)
        row.addSubview(seg)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: DrawerMetrics.rowHeight),
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: seg.leadingAnchor, constant: -8),
            seg.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding),
            seg.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            seg.widthAnchor.constraint(equalToConstant: 102),
            seg.heightAnchor.constraint(equalToConstant: 24)
        ])

        primaryLabels.append(label)
        spaceSideControls.append((action: action, icon: icon, label: label, control: seg))
        return (row, icon, label, seg)
    }

    private func makeSliderRow(
        title: String,
        slider: UISlider,
        valueLabel: UILabel,
        min: Float,
        max: Float,
        snapToOne: Bool,
        onChange: @escaping (Float, Bool) -> Void
    ) -> (row: UIView, label: UILabel) {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textAlignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(valueLabel)

        slider.minimumValue = min
        slider.maximumValue = max
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.addAction(UIAction { [weak slider, weak valueLabel] _ in
            guard let slider else { return }
            var val = slider.value
            if snapToOne && abs(val - 1.0) < 0.025 {
                val = 1.0
                slider.value = 1.0
            }
            valueLabel?.text = "\(Int(round(val * 100)))%"
            onChange(val, false)
        }, for: .valueChanged)
        let persistAction = UIAction { [weak slider, weak valueLabel] _ in
            guard let slider else { return }
            var val = slider.value
            if snapToOne && abs(val - 1.0) < 0.025 {
                val = 1.0
                slider.value = 1.0
            }
            valueLabel?.text = "\(Int(round(val * 100)))%"
            onChange(val, true)
        }
        slider.addAction(persistAction, for: .touchUpInside)
        slider.addAction(persistAction, for: .touchUpOutside)
        slider.addAction(persistAction, for: .touchCancel)
        row.addSubview(slider)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 44),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 128),
            valueLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding),
            valueLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 38),
            slider.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            slider.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -8),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return (row, label)
    }

    private func applySelectedTab() {
        let showTopBar = (sectionTabs.selectedSegmentIndex == 1)
        typingScrollView.isHidden = showTopBar
        topBarScrollView.isHidden = !showTopBar
    }

    func update(settings: KeyboardSettings, isDark: Bool) {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let themeChanged = (appliedThemeDark != isDark || appliedReduceTransparency != reduceTransparency)
        let palette: DrawerPalette
        if themeChanged || appliedPalette == nil {
            appliedThemeDark = isDark
            appliedReduceTransparency = reduceTransparency
            palette = DrawerPalette.resolve(isDark: isDark)
            appliedPalette = palette

            scrollContainer.applyTheme(isDark: isDark)
            titleGlass.applyTheme(isDark: isDark)
            tabsGlass.applyTheme(isDark: isDark)
            closeGlass.applyTheme(isDark: isDark)
            headerLabel.textColor = palette.primaryText
            closeButton.apply(palette: palette)
            closeButton.configuration?.background.backgroundColor = .clear
            autocorrectHeader.apply(palette: palette)
            autocorrectCard.apply(palette: palette)
            behaviorHeader.apply(palette: palette)
            behaviorCard.apply(palette: palette)
            styleCard.apply(palette: palette)
            shortcutsHeader.apply(palette: palette)
            shortcutsCard.apply(palette: palette)
            spaceSideHeader.apply(palette: palette)
            spaceSideCard.apply(palette: palette)

            for label in primaryLabels {
                label.textColor = palette.primaryText
            }
            keyboardHeightValueLabel.textColor = palette.secondaryText
            numberRowHeightValueLabel.textColor = palette.secondaryText
            hapticIntensityValueLabel.textColor = palette.secondaryText
            let sliderTint = palette.isDark ? UIColor.white.withAlphaComponent(0.75) : .systemBlue
            keyboardHeightSlider.minimumTrackTintColor = sliderTint
            numberRowHeightSlider.minimumTrackTintColor = sliderTint
            hapticIntensitySlider.minimumTrackTintColor = sliderTint

            for seg in [sectionTabs, intensityControl, topBarModeControl] {
                DrawerStyle.apply(to: seg, palette: palette, fontSize: 11.5)
            }
            for entry in spaceSideControls {
                DrawerStyle.apply(to: entry.control, palette: palette, fontSize: 11)
            }
            for entry in shortcutControls {
                DrawerStyle.apply(to: entry.control, palette: palette, fontSize: 11)
            }
        } else {
            palette = appliedPalette ?? DrawerPalette.resolve(isDark: isDark)
        }

        keyboardHeightSlider.value = Float(settings.keyboardHeightScale)
        keyboardHeightValueLabel.text = "\(Int(round(settings.keyboardHeightScale * 100)))%"
        numberRowHeightSlider.value = Float(settings.numberRowHeightScale)
        numberRowHeightValueLabel.text = "\(Int(round(settings.numberRowHeightScale * 100)))%"
        numberRowHeightRow?.alpha = settings.showNumberRow ? 1.0 : 0.42
        numberRowHeightRow?.isUserInteractionEnabled = settings.showNumberRow
        hapticIntensitySlider.value = Float(settings.hapticIntensity)
        hapticIntensityValueLabel.text = "\(Int(round(settings.hapticIntensity * 100)))%"
        hapticIntensityRow?.alpha = settings.enableHaptics ? 1.0 : 0.42
        hapticIntensityRow?.isUserInteractionEnabled = settings.enableHaptics

        let intensity = settings.effectiveAutocorrectIntensity
        if let idx = AutocorrectIntensity.allCases.firstIndex(of: intensity) {
            intensityControl.selectedSegmentIndex = idx
        }

        if let modeIdx = TopBarDisplayMode.allCases.firstIndex(of: settings.topBarMode) {
            topBarModeControl.selectedSegmentIndex = modeIdx
        }

        showTopBarSwitch.isOn = settings.showTopBar
        let barEnabled = settings.showTopBar
        topBarModeRowContainer?.alpha = barEnabled ? 1.0 : 0.42
        topBarModeRowContainer?.isUserInteractionEnabled = barEnabled
        bubbleBarRowView?.alpha = barEnabled ? 1.0 : 0.42
        bubbleBarRowView?.isUserInteractionEnabled = barEnabled
        shortcutsHeader.isHidden = !barEnabled
        shortcutsCard.isHidden = !barEnabled
        spaceSideHeader.isHidden = barEnabled
        spaceSideCard.isHidden = barEnabled
        shortcutsCard.alpha = barEnabled ? 1.0 : 0.42
        shortcutsCard.isUserInteractionEnabled = barEnabled

        for entry in spaceSideControls {
            if settings.leftSpaceSideKey == entry.action {
                entry.control.selectedSegmentIndex = ShortcutPlacement.left.rawValue
            } else if settings.rightSpaceSideKey == entry.action {
                entry.control.selectedSegmentIndex = ShortcutPlacement.right.rawValue
            } else {
                entry.control.selectedSegmentIndex = ShortcutPlacement.off.rawValue
            }
            entry.icon.tintColor = entry.control.selectedSegmentIndex == 0 ? palette.tertiaryText : palette.primaryText
        }

        autoCapSwitch.isOn = settings.autoCapitalize
        doubleSpaceSwitch.isOn = settings.doubleSpacePeriod
        keyPopupSwitch.isOn = settings.enableKeyPopups
        hapticsSwitch.isOn = settings.enableHaptics
        keyFlicksSwitch.isOn = settings.enableKeyFlicks
        symbolHintsSwitch.isOn = settings.showSymbolFlickHints
        bubbleBarSwitch.isOn = settings.bubbleTopBarActions
        numberRowSwitch.isOn = settings.showNumberRow
        commaPeriodSwitch.isOn = settings.showCommaAndPeriod

        for entry in shortcutControls {
            if settings.leftPinnedActions.contains(entry.action) {
                entry.control.selectedSegmentIndex = ShortcutPlacement.left.rawValue
            } else if settings.rightPinnedActions.contains(entry.action) {
                entry.control.selectedSegmentIndex = ShortcutPlacement.right.rawValue
            } else {
                entry.control.selectedSegmentIndex = ShortcutPlacement.off.rawValue
            }
            entry.icon.tintColor = entry.control.selectedSegmentIndex == 0 ? palette.tertiaryText : palette.primaryText
        }
    }
}
