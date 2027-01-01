import UIKit

@MainActor
protocol KeyboardTopBarDelegate: AnyObject {
    func topBarDidTapSuggestion(_ suggestion: String)
    func topBarDidTapAction(_ action: TopBarAction)
}

/// Matches the iOS 27 screenshot's clean top prediction bar with thin vertical dividers,
/// and supports customizable pinned shortcut actions on BOTH the left and right sides.
/// Reuses buttons in place on keystrokes to avoid Auto Layout teardown churn & blank flashes.
final class KeyboardTopBarView: UIView {
    weak var delegate: KeyboardTopBarDelegate?
    var onToggleFloating: (() -> Void)?

    private struct LayoutSignature: Equatable {
        let mode: TopBarDisplayMode
        let showingPredictions: Bool
        let leftActions: [TopBarAction]
        let rightActions: [TopBarAction]
        let maxSuggestions: Int
        let showFloatToggle: Bool
        let isFloating: Bool
        let bubbleActions: Bool
        let showSettingsInPredictions: Bool
        let isDark: Bool
    }

    private let stackView = UIStackView()
    private var stackLeadingConstraint: NSLayoutConstraint?
    private var stackTrailingConstraint: NSLayoutConstraint?
    private var lastSignature: LayoutSignature?
    private var predictionButtons: [UIButton] = []
    private var lastHighlightedSuggestionIndex: Int?
    private var actionButtons: [(action: TopBarAction, button: UIButton, lastHighlighted: Bool, lastDisabled: Bool)] = []
    private var currentSuggestions: [String] = ["I", "The", "I'm"]
    private var isDarkTheme: Bool = true
    private var isBubbled: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fill
        stackView.spacing = 0
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        let lead = stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18)
        let trail = stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        stackLeadingConstraint = lead
        stackTrailingConstraint = trail

        NSLayoutConstraint.activate([
            lead,
            trail,
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
    }

    func update(
        mode: TopBarDisplayMode,
        showingPredictions: Bool,
        leftActions: [TopBarAction],
        rightActions: [TopBarAction],
        suggestions: [String],
        highlightedSuggestionIndex: Int? = nil,
        maxSuggestions: Int = 3,
        showFloatToggle: Bool = false,
        isFloating: Bool = false,
        bubbleActions: Bool = false,
        showSettingsInPredictions: Bool = false,
        isDark: Bool,
        clipboardCount: Int,
        canUndo: Bool,
        canRedo: Bool,
        isClipboardActive: Bool,
        isEmojiActive: Bool,
        isSettingsActive: Bool = false
    ) {
        self.isDarkTheme = isDark
        self.isBubbled = bubbleActions
        self.currentSuggestions = suggestions.isEmpty ? ["I", "The", "I'm"] : suggestions

        let sig = LayoutSignature(
            mode: mode,
            showingPredictions: showingPredictions,
            leftActions: leftActions,
            rightActions: rightActions,
            maxSuggestions: maxSuggestions,
            showFloatToggle: showFloatToggle,
            isFloating: isFloating,
            bubbleActions: bubbleActions,
            showSettingsInPredictions: showSettingsInPredictions,
            isDark: isDark
        )

        let rebuilt = (sig != lastSignature)
        if rebuilt {
            lastSignature = sig
            lastHighlightedSuggestionIndex = nil
            rebuild(sig: sig)
        }

        // Fast in-place updates — disable implicit UIButton fade so 60 WPM typing never looks dim/blank!
        let highlightChanged = rebuilt || (highlightedSuggestionIndex != lastHighlightedSuggestionIndex)
        lastHighlightedSuggestionIndex = highlightedSuggestionIndex

        UIView.performWithoutAnimation {
            for (idx, button) in predictionButtons.enumerated() {
                let word = idx < currentSuggestions.count ? currentSuggestions[idx] : ""
                if button.currentTitle != word {
                    button.setTitle(word, for: .normal)
                }
                // Keep equal-width slots in the stack even when only one word matches.
                let shouldEnable = !word.isEmpty
                if button.isEnabled != shouldEnable {
                    button.isEnabled = shouldEnable
                }
                if button.isAccessibilityElement != shouldEnable {
                    button.isAccessibilityElement = shouldEnable
                }
                if button.alpha != 1.0 {
                    button.alpha = 1.0
                }

                if highlightChanged {
                    let isHighlightedWord = (highlightedSuggestionIndex == idx)
                    let normalColor = isDark ? UIColor.white.withAlphaComponent(0.90) : UIColor.black.withAlphaComponent(0.86)
                    if isHighlightedWord {
                        button.titleLabel?.font = .systemFont(ofSize: 16.5, weight: .semibold)
                        button.setTitleColor(isDark ? .white : .systemBlue, for: .normal)
                        button.backgroundColor = isDark
                            ? UIColor.white.withAlphaComponent(0.20)
                            : UIColor.systemBlue.withAlphaComponent(0.14)
                        button.layer.cornerRadius = 9
                        button.layer.cornerCurve = .continuous
                    } else {
                        button.titleLabel?.font = .systemFont(ofSize: 16.5, weight: .regular)
                        button.setTitleColor(normalColor, for: .normal)
                        button.setTitleColor(normalColor.withAlphaComponent(0.30), for: .disabled)
                        button.setTitleColor(normalColor.withAlphaComponent(0.40), for: .highlighted)
                        button.backgroundColor = .clear
                    }
                }
            }
        }

        for idx in actionButtons.indices {
            let action = actionButtons[idx].action
            let button = actionButtons[idx].button
            let isHighlighted = (action == .clipboard && isClipboardActive) ||
                (action == .emoji && isEmojiActive) ||
                (action == .settings && isSettingsActive)
            let isDisabled = (action == .undo && !canUndo) || (action == .redo && !canRedo)

            guard isHighlighted != actionButtons[idx].lastHighlighted || isDisabled != actionButtons[idx].lastDisabled else {
                continue
            }
            actionButtons[idx].lastHighlighted = isHighlighted
            actionButtons[idx].lastDisabled = isDisabled

            if button.isEnabled == isDisabled {
                button.isEnabled = !isDisabled
            }

            if var config = button.configuration {
                if isBubbled {
                    // Borderless soft frosted circle with crisp solid white SF Symbol, matching
                    // Function Keyboard (by Jake Mor) — same matte translucency as our keycaps.
                    config.cornerStyle = .capsule
                    config.background.cornerRadius = 17
                    config.background.strokeWidth = 0
                    config.background.strokeColor = .clear
                    if isHighlighted {
                        config.baseForegroundColor = isDark ? .white : .systemBlue
                        config.background.backgroundColor = isDark
                            ? UIColor.white.withAlphaComponent(0.38)
                            : UIColor.systemBlue.withAlphaComponent(0.18)
                    } else {
                        let baseColor = isDark ? UIColor.white : UIColor(white: 0.12, alpha: 0.92)
                        config.baseForegroundColor = isDisabled ? baseColor.withAlphaComponent(0.36) : baseColor
                        config.background.backgroundColor = isDark
                            ? UIColor.white.withAlphaComponent(isDisabled ? 0.14 : 0.24)
                            : UIColor.white.withAlphaComponent(isDisabled ? 0.62 : 0.92)
                    }
                } else {
                    if isHighlighted {
                        config.baseForegroundColor = isDark ? .white : .systemBlue
                        config.background.backgroundColor = isDark
                            ? UIColor.white.withAlphaComponent(0.22)
                            : UIColor.systemBlue.withAlphaComponent(0.16)
                        config.background.cornerRadius = 10
                    } else {
                        let baseColor = isDark ? UIColor.white.withAlphaComponent(0.80) : UIColor.black.withAlphaComponent(0.76)
                        config.baseForegroundColor = isDisabled ? baseColor.withAlphaComponent(0.32) : baseColor
                        config.background.backgroundColor = .clear
                    }
                    config.background.strokeWidth = 0
                }
                button.configuration = config
            }
        }
    }

    private func rebuild(sig: LayoutSignature) {
        stackView.arrangedSubviews.forEach { view in
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        predictionButtons.removeAll()
        actionButtons.removeAll()

        let edgeInset: CGFloat = sig.bubbleActions ? 8 : 18
        stackLeadingConstraint?.constant = edgeInset
        stackTrailingConstraint?.constant = -edgeInset

        switch sig.showingPredictions ? TopBarDisplayMode.predictions : sig.mode {
        case .predictions:
            stackView.addArrangedSubview(makePredictionStack(count: sig.maxSuggestions))
            if sig.showingPredictions {
                stackView.addArrangedSubview(sig.bubbleActions ? makeSpacer(width: 6) : makeDivider())
                let back = makeActionGroup([.predictions], bubbled: sig.bubbleActions)
                actionButtons.last?.button.accessibilityLabel = "Return to shortcuts"
                stackView.addArrangedSubview(back)
            } else if sig.showSettingsInPredictions {
                stackView.addArrangedSubview(sig.bubbleActions ? makeSpacer(width: 6) : makeDivider())
                stackView.addArrangedSubview(makeActionGroup([.settings], bubbled: sig.bubbleActions))
            }
            if sig.showFloatToggle {
                stackView.addArrangedSubview(sig.bubbleActions ? makeSpacer(width: 6) : makeDivider())
                stackView.addArrangedSubview(makeFloatToggleButton(isFloating: sig.isFloating, bubbled: sig.bubbleActions))
            }

        case .shortcuts:
            var combined: [TopBarAction] = []
            for action in sig.leftActions + sig.rightActions where !combined.contains(action) {
                combined.append(action)
            }
            let actionsToShow = combined.isEmpty ? [.clipboard, .undo, .redo, .paste] : Array(combined.prefix(sig.isFloating ? 5 : 7))
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.distribution = .fill
            row.spacing = sig.bubbleActions ? 8 : 4
            // Only buttons share widths. Divider views have a fixed 9-point width.
            var firstButton: UIButton?
            func addButton(_ button: UIButton) {
                row.addArrangedSubview(button)
                if !sig.bubbleActions {
                    if let firstButton {
                        button.widthAnchor.constraint(equalTo: firstButton.widthAnchor).isActive = true
                    } else {
                        firstButton = button
                    }
                }
            }
            if sig.bubbleActions {
                row.distribution = .equalCentering
            }
            for (idx, action) in actionsToShow.enumerated() {
                if idx > 0 && !sig.bubbleActions {
                    row.addArrangedSubview(makeDivider())
                }
                addButton(makeActionButton(for: action, compact: false, bubbled: sig.bubbleActions))
            }
            if sig.showFloatToggle {
                if !sig.bubbleActions { row.addArrangedSubview(makeDivider()) }
                addButton(makeFloatToggleButton(isFloating: sig.isFloating, bubbled: sig.bubbleActions))
            }
            stackView.addArrangedSubview(row)

        case .hybrid:
            let leftList = Array(sig.leftActions.prefix(sig.isFloating ? 1 : 2))
            let rightList = Array(sig.rightActions.prefix(sig.isFloating ? 1 : 2))

            if !leftList.isEmpty {
                stackView.addArrangedSubview(makeActionGroup(leftList, bubbled: sig.bubbleActions))
                stackView.addArrangedSubview(sig.bubbleActions ? makeSpacer(width: 6) : makeDivider())
            }

            stackView.addArrangedSubview(makePredictionStack(count: sig.maxSuggestions))

            if !rightList.isEmpty || sig.showFloatToggle {
                stackView.addArrangedSubview(sig.bubbleActions ? makeSpacer(width: 6) : makeDivider())
                let rightGroup = makeActionGroup(rightList, bubbled: sig.bubbleActions)
                if sig.showFloatToggle {
                    let floatBtn = makeFloatToggleButton(isFloating: sig.isFloating, bubbled: sig.bubbleActions)
                    floatBtn.widthAnchor.constraint(equalToConstant: sig.bubbleActions ? 34 : 32).isActive = true
                    rightGroup.addArrangedSubview(floatBtn)
                }
                stackView.addArrangedSubview(rightGroup)
            }
        }
    }

    private func makeActionGroup(_ actions: [TopBarAction], bubbled: Bool) -> UIStackView {
        let bar = UIStackView()
        bar.axis = .horizontal
        bar.alignment = .center
        bar.distribution = .fill
        bar.spacing = bubbled ? 6 : 2
        for action in actions {
            let button = makeActionButton(for: action, compact: true, bubbled: bubbled)
            if !bubbled {
                button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            }
            bar.addArrangedSubview(button)
        }
        return bar
    }

    private func makeSpacer(width: CGFloat) -> UIView {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        return v
    }

    private func makePredictionStack(count: Int) -> UIStackView {
        let container = UIStackView()
        container.axis = .horizontal
        container.alignment = .center
        container.distribution = .fill
        container.spacing = 0

        for index in 0..<count {
            if index > 0 {
                container.addArrangedSubview(makeDivider())
            }
            let button = UIButton(type: .custom) // `.system` fades every title change in from blank.
            button.tag = index
            button.titleLabel?.font = .systemFont(ofSize: 16.5, weight: .regular)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.7
            let fg = isDarkTheme ? UIColor.white.withAlphaComponent(0.76) : UIColor.black.withAlphaComponent(0.78)
            button.setTitleColor(fg, for: .normal)
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let word = button?.currentTitle, !word.isEmpty else { return }
                self?.delegate?.topBarDidTapSuggestion(word)
            }, for: .touchUpInside)
            container.addArrangedSubview(button)
            predictionButtons.append(button)
        }

        if let first = predictionButtons.first {
            for other in predictionButtons.dropFirst() {
                other.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }

        return container
    }

    private func bubbleSymbolConfiguration(for action: TopBarAction) -> UIImage.SymbolConfiguration {
        // Tall multi-sheet glyphs (clipboard/copy) render taller per point size than symmetric icons,
        // so scale them down slightly to keep generous, balanced breathing room inside the 36pt circle.
        let pointSize: CGFloat
        switch action {
        case .clipboard, .copy:
            pointSize = 11.5
        case .paste:
            pointSize = 12.0
        default:
            pointSize = 13.0
        }
        return UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold, scale: .medium)
    }

    private func makeActionButton(for action: TopBarAction, compact: Bool, bubbled: Bool) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        let iconName = bubbled ? action.filledSystemImage : action.systemImage
        let iconConfig = bubbled
            ? bubbleSymbolConfiguration(for: action)
            : UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        config.image = UIImage(systemName: iconName, withConfiguration: iconConfig)
        config.contentInsets = bubbled
            ? .zero
            : NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        config.baseForegroundColor = bubbled
            ? (isDarkTheme ? .white : UIColor(white: 0.12, alpha: 0.92))
            : (isDarkTheme ? UIColor.white.withAlphaComponent(0.80) : UIColor.black.withAlphaComponent(0.76))
        if bubbled {
            config.cornerStyle = .capsule
            config.background.cornerRadius = 17
            config.background.strokeWidth = 0
            config.background.strokeColor = .clear
            config.background.backgroundColor = isDarkTheme
                ? UIColor.white.withAlphaComponent(0.24)
                : UIColor.white.withAlphaComponent(0.92)
            button.widthAnchor.constraint(equalToConstant: 34).isActive = true
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        } else {
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }
        button.contentHorizontalAlignment = .center
        button.contentVerticalAlignment = .center
        button.configuration = config
        button.accessibilityLabel = action.title
        button.addAction(UIAction { [weak self] _ in
            self?.delegate?.topBarDidTapAction(action)
        }, for: .touchUpInside)

        actionButtons.append((action: action, button: button, lastHighlighted: false, lastDisabled: false))
        return button
    }

    private func makeFloatToggleButton(isFloating: Bool, bubbled: Bool) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        let icon = isFloating ? "rectangle.expand.vertical" : "pip.enter"
        let iconConfig = bubbled
            ? UIImage.SymbolConfiguration(pointSize: 13.0, weight: .semibold, scale: .medium)
            : UIImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
        config.image = UIImage(systemName: icon, withConfiguration: iconConfig)
        config.contentInsets = bubbled
            ? .zero
            : NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        config.baseForegroundColor = bubbled
            ? (isDarkTheme ? .white : UIColor(white: 0.12, alpha: 0.92))
            : (isDarkTheme ? UIColor.white.withAlphaComponent(0.78) : UIColor.black.withAlphaComponent(0.74))
        if bubbled {
            config.cornerStyle = .capsule
            config.background.cornerRadius = 17
            config.background.strokeWidth = 0
            config.background.strokeColor = .clear
            config.background.backgroundColor = isDarkTheme
                ? UIColor.white.withAlphaComponent(0.24)
                : UIColor.white.withAlphaComponent(0.92)
            button.widthAnchor.constraint(equalToConstant: 34).isActive = true
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        } else {
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }
        button.contentHorizontalAlignment = .center
        button.contentVerticalAlignment = .center
        button.configuration = config
        button.accessibilityLabel = isFloating ? "Dock Full Width" : "Compact Floating Keyboard"
        button.addAction(UIAction { [weak self] _ in
            self?.onToggleFloating?()
        }, for: .touchUpInside)
        return button
    }

    private func makeDivider() -> UIView {
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.layer.cornerRadius = 0.5
        line.backgroundColor = isDarkTheme
            ? UIColor.white.withAlphaComponent(0.20)
            : UIColor.black.withAlphaComponent(0.14)
        holder.addSubview(line)

        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 9),
            holder.heightAnchor.constraint(equalToConstant: 24),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: 1),
            line.heightAnchor.constraint(equalToConstant: 20)
        ])
        return holder
    }
}
