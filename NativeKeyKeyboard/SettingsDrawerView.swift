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
    func settingsDrawerDidToggleCommaAndPeriod(_ enabled: Bool)
    func settingsDrawerDidToggleKeyFlicks(_ enabled: Bool)
    func settingsDrawerDidToggleBubbleTopBar(_ enabled: Bool)
    func settingsDrawerDidClose()
}

/// Compact Liquid Glass quick-settings drawer embedded inside the keyboard extension.
/// Splits **Typing** and **Top Bar** into clean tabs so Autocorrect, Top Bar Style,
/// Bubbled Side Buttons, and Left/Right Shortcuts are all immediately accessible
/// inside any app (even on a free Personal Team without App Group sharing).
final class SettingsDrawerView: UIView {
    weak var delegate: SettingsDrawerDelegate?

    private let headerLabel = UILabel()
    private let sectionTabs = UISegmentedControl(items: ["Typing", "Top Bar"])
    private let closeButton = UIButton(type: .system)

    // Typing tab
    private let typingScrollView = UIScrollView()
    private let typingStack = UIStackView()
    private let intensityLabel = UILabel()
    private let intensityControl = UISegmentedControl(items: AutocorrectIntensity.allCases.map(\.title))
    private let intensityDescription = UILabel()
    private let autoCapSwitch = UISwitch()
    private let doubleSpaceSwitch = UISwitch()
    private let keyPopupSwitch = UISwitch()
    private let hapticsSwitch = UISwitch()
    private let keyFlicksSwitch = UISwitch()
    private let commaPeriodSwitch = UISwitch()

    // Top Bar tab
    private let topBarScrollView = UIScrollView()
    private let topBarStack = UIStackView()
    private let topBarModeLabel = UILabel()
    private let topBarModeControl = UISegmentedControl(items: ["Predictions", "Shortcuts", "Hybrid"])
    private let bubbleBarSwitch = UISwitch()
    private let shortcutsHintLabel = UILabel()
    private var shortcutControls: [(action: TopBarAction, control: UISegmentedControl)] = []

    private var rowTitleLabels: [UILabel] = []
    private var rowCards: [UIView] = []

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
        addSubview(headerBar)

        headerLabel.text = "Settings"
        headerLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerLabel)

        sectionTabs.selectedSegmentIndex = 0
        sectionTabs.translatesAutoresizingMaskIntoConstraints = false
        sectionTabs.addAction(UIAction { [weak self] _ in
            self?.applySelectedTab()
        }, for: .valueChanged)
        headerBar.addSubview(sectionTabs)

        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.accessibilityLabel = "Close Quick Settings"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.settingsDrawerDidClose()
        }, for: .touchUpInside)
        headerBar.addSubview(closeButton)

        // MARK: Typing tab
        typingScrollView.showsVerticalScrollIndicator = true
        typingScrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(typingScrollView)

        typingStack.axis = .vertical
        typingStack.spacing = 5
        typingStack.translatesAutoresizingMaskIntoConstraints = false
        typingScrollView.addSubview(typingStack)

        typingStack.addArrangedSubview(makeIntensityCard())
        typingStack.addArrangedSubview(makeToggleRow(title: "Auto-Capitalize", toggle: autoCapSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleAutoCapitalize(self.autoCapSwitch.isOn)
        })
        typingStack.addArrangedSubview(makeToggleRow(title: "Double-Space Period", toggle: doubleSpaceSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleDoubleSpacePeriod(self.doubleSpaceSwitch.isOn)
        })
        typingStack.addArrangedSubview(makeToggleRow(title: "Key Preview Popups", toggle: keyPopupSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleKeyPopups(self.keyPopupSwitch.isOn)
        })
        typingStack.addArrangedSubview(makeToggleRow(title: "Haptics", toggle: hapticsSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleHaptics(self.hapticsSwitch.isOn)
        })
        typingStack.addArrangedSubview(makeToggleRow(title: "Pull-Down Key Flicks", toggle: keyFlicksSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleKeyFlicks(self.keyFlicksSwitch.isOn)
        })
        typingStack.addArrangedSubview(makeToggleRow(title: "Dedicated , and . Keys", toggle: commaPeriodSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleCommaAndPeriod(self.commaPeriodSwitch.isOn)
        })

        // MARK: Top Bar tab
        topBarScrollView.showsVerticalScrollIndicator = true
        topBarScrollView.isHidden = true
        topBarScrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBarScrollView)

        topBarStack.axis = .vertical
        topBarStack.spacing = 5
        topBarStack.translatesAutoresizingMaskIntoConstraints = false
        topBarScrollView.addSubview(topBarStack)

        topBarStack.addArrangedSubview(makeTopBarModeCard())
        topBarStack.addArrangedSubview(makeToggleRow(title: "Bubbled Side Buttons", toggle: bubbleBarSwitch) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDrawerDidToggleBubbleTopBar(self.bubbleBarSwitch.isOn)
        })
        topBarStack.addArrangedSubview(makeShortcutsSectionHeader())
        for action in TopBarAction.allCases {
            topBarStack.addArrangedSubview(makeShortcutRow(for: action))
        }

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            headerBar.heightAnchor.constraint(equalToConstant: 30),

            headerLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            headerLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            sectionTabs.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor),
            sectionTabs.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            sectionTabs.widthAnchor.constraint(equalToConstant: 158),
            sectionTabs.heightAnchor.constraint(equalToConstant: 26),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),

            typingScrollView.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 6),
            typingScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            typingScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            typingScrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            typingStack.topAnchor.constraint(equalTo: typingScrollView.topAnchor),
            typingStack.leadingAnchor.constraint(equalTo: typingScrollView.leadingAnchor),
            typingStack.trailingAnchor.constraint(equalTo: typingScrollView.trailingAnchor),
            typingStack.bottomAnchor.constraint(equalTo: typingScrollView.bottomAnchor, constant: -6),
            typingStack.widthAnchor.constraint(equalTo: typingScrollView.widthAnchor),

            topBarScrollView.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 6),
            topBarScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            topBarScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            topBarScrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            topBarStack.topAnchor.constraint(equalTo: topBarScrollView.topAnchor),
            topBarStack.leadingAnchor.constraint(equalTo: topBarScrollView.leadingAnchor),
            topBarStack.trailingAnchor.constraint(equalTo: topBarScrollView.trailingAnchor),
            topBarStack.bottomAnchor.constraint(equalTo: topBarScrollView.bottomAnchor, constant: -6),
            topBarStack.widthAnchor.constraint(equalTo: topBarScrollView.widthAnchor)
        ])
    }

    private func applySelectedTab() {
        let showTopBar = (sectionTabs.selectedSegmentIndex == 1)
        typingScrollView.isHidden = showTopBar
        topBarScrollView.isHidden = !showTopBar
    }

    private func makeIntensityCard() -> UIView {
        let card = UIView()
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        intensityLabel.text = "Autocorrect Intensity"
        intensityLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        intensityLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(intensityLabel)

        intensityControl.translatesAutoresizingMaskIntoConstraints = false
        intensityControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let all = AutocorrectIntensity.allCases
            let idx = max(0, min(all.count - 1, self.intensityControl.selectedSegmentIndex))
            let selected = all[idx]
            self.intensityDescription.text = selected.description
            self.delegate?.settingsDrawerDidChangeAutocorrectIntensity(selected)
        }, for: .valueChanged)
        card.addSubview(intensityControl)

        intensityDescription.font = .systemFont(ofSize: 10.5, weight: .regular)
        intensityDescription.numberOfLines = 0
        intensityDescription.lineBreakMode = .byWordWrapping
        intensityDescription.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(intensityDescription)

        NSLayoutConstraint.activate([
            intensityLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            intensityLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            intensityLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            intensityControl.topAnchor.constraint(equalTo: intensityLabel.bottomAnchor, constant: 4),
            intensityControl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            intensityControl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            intensityControl.heightAnchor.constraint(equalToConstant: 26),

            intensityDescription.topAnchor.constraint(equalTo: intensityControl.bottomAnchor, constant: 3),
            intensityDescription.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            intensityDescription.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            intensityDescription.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6)
        ])

        rowCards.append(card)
        return card
    }

    private func makeTopBarModeCard() -> UIView {
        let card = UIView()
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        topBarModeLabel.text = "Top Bar Style"
        topBarModeLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        topBarModeLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(topBarModeLabel)

        topBarModeControl.translatesAutoresizingMaskIntoConstraints = false
        topBarModeControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let modes = TopBarDisplayMode.allCases
            let idx = max(0, min(modes.count - 1, self.topBarModeControl.selectedSegmentIndex))
            self.delegate?.settingsDrawerDidChangeTopBarMode(modes[idx])
        }, for: .valueChanged)
        card.addSubview(topBarModeControl)

        NSLayoutConstraint.activate([
            topBarModeLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            topBarModeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            topBarModeLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            topBarModeControl.topAnchor.constraint(equalTo: topBarModeLabel.bottomAnchor, constant: 4),
            topBarModeControl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            topBarModeControl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            topBarModeControl.heightAnchor.constraint(equalToConstant: 26),
            topBarModeControl.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6)
        ])

        rowCards.append(card)
        return card
    }

    private func makeShortcutsSectionHeader() -> UIView {
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        shortcutsHintLabel.text = "Shortcuts (Off / Left / Right) · Hold top bar anytime for Settings"
        shortcutsHintLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        shortcutsHintLabel.numberOfLines = 0
        shortcutsHintLabel.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(shortcutsHintLabel)
        NSLayoutConstraint.activate([
            shortcutsHintLabel.topAnchor.constraint(equalTo: holder.topAnchor, constant: 4),
            shortcutsHintLabel.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 4),
            shortcutsHintLabel.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -4),
            shortcutsHintLabel.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -1)
        ])
        return holder
    }

    private func makeShortcutRow(for action: TopBarAction) -> UIView {
        let card = UIView()
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(systemName: action.systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)))
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(icon)

        let label = UILabel()
        label.text = action.title
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)

        let seg = UISegmentedControl(items: ["Off", "L", "R"])
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.addAction(UIAction { [weak self, weak seg] _ in
            guard let self, let seg,
                  let placement = ShortcutPlacement(rawValue: seg.selectedSegmentIndex) else { return }
            self.delegate?.settingsDrawerDidSetShortcutPlacement(action, placement: placement)
        }, for: .valueChanged)
        card.addSubview(seg)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 36),
            icon.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: seg.leadingAnchor, constant: -8),
            seg.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            seg.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            seg.widthAnchor.constraint(equalToConstant: 108),
            seg.heightAnchor.constraint(equalToConstant: 24)
        ])

        rowTitleLabels.append(label)
        rowCards.append(card)
        shortcutControls.append((action: action, control: seg))
        return card
    }

    private func makeToggleRow(title: String, toggle: UISwitch, onChange: @escaping () -> Void) -> UIView {
        let card = UIView()
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)

        toggle.transform = CGAffineTransform(scaleX: 0.80, y: 0.80)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.addAction(UIAction { _ in onChange() }, for: .valueChanged)
        card.addSubview(toggle)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 36),
            label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            toggle.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            toggle.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])

        rowTitleLabels.append(label)
        rowCards.append(card)
        return card
    }

    func update(settings: KeyboardSettings, isDark: Bool) {
        let primary = isDark ? UIColor.white.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.88)
        let secondary = isDark ? UIColor.white.withAlphaComponent(0.62) : UIColor.black.withAlphaComponent(0.56)

        headerLabel.textColor = primary
        closeButton.tintColor = secondary
        intensityLabel.textColor = secondary
        intensityDescription.textColor = secondary

        let normalAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: secondary, .font: UIFont.systemFont(ofSize: 11.5, weight: .medium)]
        let selectedAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: primary, .font: UIFont.systemFont(ofSize: 11.5, weight: .semibold)]

        for seg in [sectionTabs, intensityControl, topBarModeControl] {
            seg.overrideUserInterfaceStyle = isDark ? .dark : .light
            seg.selectedSegmentTintColor = isDark ? UIColor.white.withAlphaComponent(0.28) : .white
            seg.setTitleTextAttributes(normalAttrs, for: .normal)
            seg.setTitleTextAttributes(selectedAttrs, for: .selected)
        }

        let intensity = settings.effectiveAutocorrectIntensity
        if let idx = AutocorrectIntensity.allCases.firstIndex(of: intensity) {
            intensityControl.selectedSegmentIndex = idx
        }
        intensityDescription.text = intensity.description

        topBarModeLabel.textColor = secondary
        if let modeIdx = TopBarDisplayMode.allCases.firstIndex(of: settings.topBarMode) {
            topBarModeControl.selectedSegmentIndex = modeIdx
        }

        autoCapSwitch.isOn = settings.autoCapitalize
        doubleSpaceSwitch.isOn = settings.doubleSpacePeriod
        keyPopupSwitch.isOn = settings.enableKeyPopups
        hapticsSwitch.isOn = settings.enableHaptics
        keyFlicksSwitch.isOn = settings.enableKeyFlicks
        bubbleBarSwitch.isOn = settings.bubbleTopBarActions
        commaPeriodSwitch.isOn = settings.showCommaAndPeriod

        let cardColor = isDark ? UIColor.white.withAlphaComponent(0.12) : UIColor.white.withAlphaComponent(0.76)
        for card in rowCards { card.backgroundColor = cardColor }
        for label in rowTitleLabels { label.textColor = primary }

        shortcutsHintLabel.textColor = secondary
        for entry in shortcutControls {
            entry.control.overrideUserInterfaceStyle = isDark ? .dark : .light
            entry.control.selectedSegmentTintColor = isDark ? UIColor.white.withAlphaComponent(0.28) : .white
            entry.control.setTitleTextAttributes(normalAttrs, for: .normal)
            entry.control.setTitleTextAttributes(selectedAttrs, for: .selected)
            if settings.leftPinnedActions.contains(entry.action) {
                entry.control.selectedSegmentIndex = ShortcutPlacement.left.rawValue
            } else if settings.rightPinnedActions.contains(entry.action) {
                entry.control.selectedSegmentIndex = ShortcutPlacement.right.rawValue
            } else {
                entry.control.selectedSegmentIndex = ShortcutPlacement.off.rawValue
            }
            if let iconView = entry.control.superview?.subviews.first(where: { $0 is UIImageView }) as? UIImageView {
                iconView.tintColor = entry.control.selectedSegmentIndex == 0 ? secondary : primary
            }
        }
    }
}
