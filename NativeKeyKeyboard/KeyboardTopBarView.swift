import UIKit

@MainActor
protocol KeyboardTopBarDelegate: AnyObject {
    func topBarDidTapSuggestion(_ suggestion: String)
    func topBarDidTapAction(_ action: TopBarAction)
}

/// Matches the iOS 27 screenshot's clean top prediction bar with thin vertical dividers,
/// and supports customizable pinned shortcut actions on BOTH the left and right sides.
final class KeyboardTopBarView: UIView {
    weak var delegate: KeyboardTopBarDelegate?

    private let stackView = UIStackView()
    private var isDarkTheme: Bool = true
    private var currentMode: TopBarDisplayMode = .hybrid
    private var leftPinnedActions: [TopBarAction] = [.clipboard]
    private var rightPinnedActions: [TopBarAction] = [.undo]
    private var suggestions: [String] = ["I", "The", "I'm"]
    private var clipboardCount: Int = 0
    private var canUndo: Bool = false
    private var canRedo: Bool = false
    private var isClipboardActive: Bool = false
    private var isEmojiActive: Bool = false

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

        // Generous horizontal inset so icons sit cleanly inside the 34pt top corner curves.
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
    }

    private var maxSuggestions: Int = 3
    private var showFloatToggle: Bool = false
    private var isFloating: Bool = false
    var onToggleFloating: (() -> Void)?

    func update(
        mode: TopBarDisplayMode,
        leftActions: [TopBarAction],
        rightActions: [TopBarAction],
        suggestions: [String],
        maxSuggestions: Int = 3,
        showFloatToggle: Bool = false,
        isFloating: Bool = false,
        isDark: Bool,
        clipboardCount: Int,
        canUndo: Bool,
        canRedo: Bool,
        isClipboardActive: Bool,
        isEmojiActive: Bool
    ) {
        self.currentMode = mode
        self.leftPinnedActions = leftActions
        self.rightPinnedActions = rightActions
        self.maxSuggestions = maxSuggestions
        self.showFloatToggle = showFloatToggle
        self.isFloating = isFloating
        self.suggestions = suggestions.isEmpty ? ["I", "The", "I'm"] : suggestions
        self.isDarkTheme = isDark
        self.clipboardCount = clipboardCount
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isClipboardActive = isClipboardActive
        self.isEmojiActive = isEmojiActive
        rebuild()
    }

    private func rebuild() {
        stackView.arrangedSubviews.forEach { view in
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        switch currentMode {
        case .predictions:
            stackView.addArrangedSubview(makePredictionStack(words: Array(suggestions.prefix(maxSuggestions))))
            if showFloatToggle {
                stackView.addArrangedSubview(makeDivider())
                stackView.addArrangedSubview(makeFloatToggleButton())
            }

        case .shortcuts:
            var combined: [TopBarAction] = []
            for action in leftPinnedActions + rightPinnedActions where !combined.contains(action) {
                combined.append(action)
            }
            let actionsToShow = combined.isEmpty ? [.clipboard, .undo, .redo, .paste] : Array(combined.prefix(7))
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.distribution = .fillEqually
            row.spacing = 4
            for (idx, action) in actionsToShow.enumerated() {
                if idx > 0 {
                    row.addArrangedSubview(makeDivider())
                }
                row.addArrangedSubview(makeActionButton(for: action, compact: false))
            }
            if showFloatToggle {
                row.addArrangedSubview(makeDivider())
                row.addArrangedSubview(makeFloatToggleButton())
            }
            stackView.addArrangedSubview(row)

        case .hybrid:
            let leftList = Array(leftPinnedActions.prefix(isFloating ? 1 : 2))
            let rightList = Array(rightPinnedActions.prefix(isFloating ? 1 : 2))

            if !leftList.isEmpty {
                stackView.addArrangedSubview(makeActionGroup(leftList))
                stackView.addArrangedSubview(makeDivider())
            }

            stackView.addArrangedSubview(makePredictionStack(words: Array(suggestions.prefix(maxSuggestions))))

            if !rightList.isEmpty || showFloatToggle {
                stackView.addArrangedSubview(makeDivider())
                let rightGroup = makeActionGroup(rightList)
                if showFloatToggle {
                    let floatBtn = makeFloatToggleButton()
                    floatBtn.widthAnchor.constraint(equalToConstant: 32).isActive = true
                    rightGroup.addArrangedSubview(floatBtn)
                }
                stackView.addArrangedSubview(rightGroup)
            }
        }
    }

    private func makeFloatToggleButton() -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        let icon = isFloating ? "rectangle.expand.vertical" : "pip.enter"
        config.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14.5, weight: .medium))
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        config.baseForegroundColor = isDarkTheme ? UIColor.white.withAlphaComponent(0.78) : UIColor.black.withAlphaComponent(0.74)
        button.configuration = config
        button.accessibilityLabel = isFloating ? "Dock Full Width" : "Compact Floating Keyboard"
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        button.addAction(UIAction { [weak self] _ in
            self?.onToggleFloating?()
        }, for: .touchUpInside)
        return button
    }

    private func makeActionGroup(_ actions: [TopBarAction]) -> UIStackView {
        let bar = UIStackView()
        bar.axis = .horizontal
        bar.alignment = .center
        bar.distribution = .fill
        bar.spacing = 2
        for action in actions {
            let button = makeActionButton(for: action, compact: true)
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            bar.addArrangedSubview(button)
        }
        return bar
    }

    private func makePredictionStack(words: [String]) -> UIStackView {
        let container = UIStackView()
        container.axis = .horizontal
        container.alignment = .center
        container.distribution = .fill
        container.spacing = 0

        var buttons: [UIButton] = []
        for (index, word) in words.enumerated() {
            if index > 0 {
                container.addArrangedSubview(makeDivider())
            }
            let button = UIButton(type: .system)
            button.setTitle(word, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 16.5, weight: .regular)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            let fg = isDarkTheme ? UIColor.white.withAlphaComponent(0.76) : UIColor.black.withAlphaComponent(0.78)
            button.setTitleColor(fg, for: .normal)
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.delegate?.topBarDidTapSuggestion(word)
            }, for: .touchUpInside)
            container.addArrangedSubview(button)
            buttons.append(button)
        }

        if let first = buttons.first {
            for other in buttons.dropFirst() {
                other.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }

        return container
    }

    private func makeActionButton(for action: TopBarAction, compact: Bool) -> UIButton {
        let button = UIButton(type: .system)
        let isHighlightedToggle = (action == .clipboard && isClipboardActive) || (action == .emoji && isEmojiActive)
        let isActionDisabled = (action == .undo && !canUndo) || (action == .redo && !canRedo)

        var config = UIButton.Configuration.plain()
        let iconConfig = UIImage.SymbolConfiguration(pointSize: compact ? 15 : 15, weight: .medium)
        config.image = UIImage(systemName: action.systemImage, withConfiguration: iconConfig)
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)

        if isHighlightedToggle {
            config.baseForegroundColor = isDarkTheme ? .white : .systemBlue
            config.background.backgroundColor = isDarkTheme
                ? UIColor.white.withAlphaComponent(0.22)
                : UIColor.systemBlue.withAlphaComponent(0.16)
            config.background.cornerRadius = 10
        } else {
            let baseColor = isDarkTheme ? UIColor.white.withAlphaComponent(0.80) : UIColor.black.withAlphaComponent(0.76)
            config.baseForegroundColor = isActionDisabled ? baseColor.withAlphaComponent(0.32) : baseColor
            config.background.backgroundColor = .clear
        }

        button.configuration = config
        button.isEnabled = !isActionDisabled
        button.accessibilityLabel = action.title
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true

        button.addAction(UIAction { [weak self] _ in
            self?.delegate?.topBarDidTapAction(action)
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
