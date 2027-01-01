import UIKit

/// Shared layout tokens for every in-keyboard Liquid Glass drawer
/// (`SettingsDrawerView`, `ClipboardDrawerView`, `EmojiDrawerView`).
enum DrawerMetrics {
    static let horizontalInset: CGFloat = 14
    static let topInset: CGFloat = 8
    static let bottomInset: CGFloat = 4
    static let headerHeight: CGFloat = 30
    static let headerBottomSpacing: CGFloat = 8
    static let sectionSpacing: CGFloat = 10
    static let cardCornerRadius: CGFloat = 13
    static let rowHeight: CGFloat = 38
    static let controlHeight: CGFloat = 26
    static let iconButtonSize: CGFloat = 26
    static let rowHorizontalPadding: CGFloat = 12
    static let separatorInset: CGFloat = 12
}

/// Resolved light/dark palette matching nativekey's single-layer translucent keycaps.
struct DrawerPalette {
    let isDark: Bool
    let primaryText: UIColor
    let secondaryText: UIColor
    let tertiaryText: UIColor
    let cardFill: UIColor
    let cardBorder: UIColor
    let separator: UIColor
    let iconButtonFill: UIColor
    let segmentSelectedFill: UIColor
    let accentFill: UIColor
    let accentForeground: UIColor

    @MainActor
    static func resolve(isDark: Bool) -> DrawerPalette {
        let solid = UIAccessibility.isReduceTransparencyEnabled
        if isDark {
            return DrawerPalette(
                isDark: true,
                primaryText: UIColor.white.withAlphaComponent(0.95),
                secondaryText: UIColor.white.withAlphaComponent(solid ? 0.72 : 0.60),
                tertiaryText: UIColor.white.withAlphaComponent(solid ? 0.52 : 0.40),
                cardFill: solid ? UIColor(white: 0.22, alpha: 1.0) : UIColor.white.withAlphaComponent(0.09),
                cardBorder: UIColor.white.withAlphaComponent(solid ? 0.16 : 0.09),
                separator: UIColor.white.withAlphaComponent(solid ? 0.18 : 0.10),
                iconButtonFill: UIColor.white.withAlphaComponent(solid ? 0.24 : 0.16),
                segmentSelectedFill: UIColor.white.withAlphaComponent(solid ? 0.34 : 0.24),
                accentFill: UIColor.white.withAlphaComponent(solid ? 0.28 : 0.20),
                accentForeground: .white
            )
        }
        return DrawerPalette(
            isDark: false,
            primaryText: UIColor.black.withAlphaComponent(0.90),
            secondaryText: UIColor.black.withAlphaComponent(solid ? 0.66 : 0.54),
            tertiaryText: UIColor.black.withAlphaComponent(solid ? 0.48 : 0.36),
            cardFill: solid ? .white : UIColor.white.withAlphaComponent(0.78),
            cardBorder: UIColor.black.withAlphaComponent(solid ? 0.12 : 0.06),
            separator: UIColor.black.withAlphaComponent(solid ? 0.14 : 0.08),
            iconButtonFill: UIColor.black.withAlphaComponent(solid ? 0.12 : 0.07),
            segmentSelectedFill: .white,
            accentFill: UIColor.systemBlue.withAlphaComponent(solid ? 0.20 : 0.14),
            accentForeground: .systemBlue
        )
    }
}

/// Reusable borderless circular frosted icon button used for Close, Clear, Delete, etc.
final class DrawerIconButton: UIButton {
    init(systemImage: String, accessibilityLabel: String, pointSize: CGFloat = 11.5, weight: UIImage.SymbolWeight = .semibold, action: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        )
        config.contentInsets = .zero
        config.cornerStyle = .capsule
        config.background.cornerRadius = DrawerMetrics.iconButtonSize * 0.5
        config.background.strokeWidth = 0
        self.configuration = config
        self.contentHorizontalAlignment = .center
        self.contentVerticalAlignment = .center
        self.accessibilityLabel = accessibilityLabel
        addAction(UIAction { _ in action() }, for: .touchUpInside)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: DrawerMetrics.iconButtonSize),
            heightAnchor.constraint(equalToConstant: DrawerMetrics.iconButtonSize)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Apple HIG minimum 44x44 pt hit target while keeping the crisp 26 pt visual capsule.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let padX = max(0, (44 - bounds.width) * 0.5)
        let padY = max(0, (44 - bounds.height) * 0.5)
        return bounds.insetBy(dx: -padX, dy: -padY).contains(point)
    }

    func apply(palette: DrawerPalette) {
        guard var config = configuration else { return }
        config.background.backgroundColor = palette.iconButtonFill
        config.baseForegroundColor = palette.primaryText.withAlphaComponent(0.86)
        configuration = config
    }
}

/// Shared grouped inset card container with internal hairline dividers (like iOS Settings).
final class DrawerGroupedCard: UIView {
    private let stackView = UIStackView()
    private var separators: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerCurve = .continuous
        layer.cornerRadius = DrawerMetrics.cardCornerRadius
        layer.borderWidth = 0.5
        clipsToBounds = true

        stackView.axis = .vertical
        stackView.spacing = 0
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addRow(_ view: UIView, leadingSeparatorInset: CGFloat = DrawerMetrics.separatorInset) {
        if !stackView.arrangedSubviews.isEmpty {
            let holder = UIView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            let line = UIView()
            line.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(line)
            NSLayoutConstraint.activate([
                holder.heightAnchor.constraint(equalToConstant: 0.5),
                line.topAnchor.constraint(equalTo: holder.topAnchor),
                line.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: leadingSeparatorInset),
                line.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding)
            ])
            separators.append(line)
            stackView.addArrangedSubview(holder)
        }
        stackView.addArrangedSubview(view)
    }

    func apply(palette: DrawerPalette) {
        backgroundColor = palette.cardFill
        layer.borderColor = palette.cardBorder.cgColor
        for line in separators {
            line.backgroundColor = palette.separator
        }
    }
}

/// Shared section header row (short uppercase title + optional right-aligned hint).
final class DrawerSectionHeader: UIView {
    private let titleLabel = UILabel()
    private let hintLabel = UILabel()

    init(title: String, hint: String? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title.uppercased()
        titleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        hintLabel.text = hint
        hintLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        hintLabel.isHidden = (hint == nil)
        hintLabel.textAlignment = .right
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hintLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(palette: DrawerPalette) {
        titleLabel.textColor = palette.secondaryText
        hintLabel.textColor = palette.tertiaryText
    }
}

/// Floating iOS 26/27 Liquid Glass capsule matching the App Library search pill:
/// genuine `UIGlassEffect(style: .regular)` lens with crisp specular rim and soft elevation.
final class DrawerGlassCapsule: UIView {
    private let glassView = UIVisualEffectView(effect: nil)
    private var lastLayoutSize: CGSize = .zero
    private var appliedDark: Bool?
    private var appliedReduceTransparency: Bool?
    let contentView: UIView

    init(cornerRadius: CGFloat? = nil) {
        self.contentView = glassView.contentView
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowRadius = 10
        layer.shadowOpacity = 0.22

        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.layer.cornerCurve = .continuous
        if let cornerRadius {
            glassView.layer.cornerRadius = cornerRadius
        }
        glassView.clipsToBounds = true
        glassView.layer.borderWidth = 0
        addSubview(glassView)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        let r = bounds.height * 0.5
        glassView.layer.cornerRadius = r
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: r).cgPath
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let padX = max(0, (44 - bounds.width) * 0.5)
        let padY = max(0, (44 - bounds.height) * 0.5)
        return bounds.insetBy(dx: -padX, dy: -padY).contains(point)
    }

    func applyTheme(isDark: Bool) {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        guard appliedDark != isDark || appliedReduceTransparency != reduceTransparency else { return }
        appliedDark = isDark
        appliedReduceTransparency = reduceTransparency
        if reduceTransparency {
            glassView.effect = UIBlurEffect(style: isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
            glassView.layer.borderWidth = 0.5
            glassView.layer.borderColor = (isDark ? UIColor.white : UIColor.black).withAlphaComponent(0.12).cgColor
        } else if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            glass.tintColor = isDark
                ? UIColor(white: 0.16, alpha: 0.22)
                : UIColor(white: 0.98, alpha: 0.28)
            glassView.effect = glass
            // Let UIGlassEffect's native specular edge stand alone without a harsh double border.
            glassView.layer.borderWidth = 0
            glassView.layer.borderColor = nil
        } else {
            glassView.effect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemThinMaterialLight)
            glassView.layer.borderWidth = 0.5
            glassView.layer.borderColor = UIColor.white.withAlphaComponent(isDark ? 0.10 : 0.45).cgColor
        }
        layer.shadowOpacity = isDark ? 0.16 : 0.08
    }
}

/// Hosts a scrollable drawer view underneath floating Liquid Glass capsules with iOS 26/27
/// progressive scroll-edge blur (`UIScrollEdgeEffect.Style.soft`) and a gentle feathered fade
/// so blurred rows remain subtly visible behind the glass lenses (like App Library) with zero seams.
final class DrawerScrollEdgeContainer: UIView {
    private let scrollHost = UIView()
    private let fadeMask = CAGradientLayer()
    private var lastLayoutSize: CGSize = .zero
    private let topFadeHeight: CGFloat
    private let topClearHeight: CGFloat
    private let bottomFadeHeight: CGFloat

    init(topClearHeight: CGFloat = 34, topFadeHeight: CGFloat = 14, bottomFadeHeight: CGFloat = 14) {
        self.topClearHeight = topClearHeight
        self.topFadeHeight = topFadeHeight
        self.bottomFadeHeight = bottomFadeHeight
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear

        scrollHost.translatesAutoresizingMaskIntoConstraints = false
        scrollHost.backgroundColor = .clear
        fadeMask.startPoint = CGPoint(x: 0.5, y: 0.0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1.0)
        fadeMask.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.62).cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.white.withAlphaComponent(0.28).cgColor
        ]
        scrollHost.layer.mask = fadeMask
        addSubview(scrollHost)

        NSLayoutConstraint.activate([
            scrollHost.topAnchor.constraint(equalTo: topAnchor),
            scrollHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollHost.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func configureSoftEdges(on scrollView: UIScrollView, topInset: CGFloat, bottomInset: CGFloat) {
        scrollView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        scrollView.scrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.style = .soft
            scrollView.topEdgeEffect.isHidden = false
            scrollView.bottomEdgeEffect.style = .soft
            scrollView.bottomEdgeEffect.isHidden = false
        }
    }

    func applyTheme(isDark: Bool) {
        // Native UIScrollEdgeEffect handles progressive blur directly on scrolled content.
    }

    func installScrollView(_ scrollView: UIScrollView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollHost.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: scrollHost.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: scrollHost.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: scrollHost.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: scrollHost.bottomAnchor)
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        guard h > 1, bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size

        // Keep blurred rows softly visible right behind the floating Liquid Glass header
        // capsules (matching App Library), dissolving cleanly only at the very top/bottom edges.
        fadeMask.frame = bounds
        let pTopMid = max(0.02, min(0.28, (topClearHeight * 0.55) / h))
        let pFull = max(pTopMid, min(0.55, (topClearHeight + topFadeHeight) / h))
        let pBotStart = max(pFull, min(1.0, (h - bottomFadeHeight) / h))
        fadeMask.locations = [
            0.0,
            NSNumber(value: Double(pTopMid)),
            NSNumber(value: Double(pFull)),
            NSNumber(value: Double(pBotStart)),
            1.0
        ]
    }
}

/// Shared styling helper for `UISegmentedControl` and toggle rows inside drawers.
@MainActor
enum DrawerStyle {
    static func apply(to segmentedControl: UISegmentedControl, palette: DrawerPalette, fontSize: CGFloat = 11.5) {
        segmentedControl.overrideUserInterfaceStyle = palette.isDark ? .dark : .light
        segmentedControl.selectedSegmentTintColor = palette.segmentSelectedFill
        segmentedControl.setTitleTextAttributes([
            .foregroundColor: palette.secondaryText,
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium)
        ], for: .normal)
        segmentedControl.setTitleTextAttributes([
            .foregroundColor: palette.primaryText,
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        ], for: .selected)
    }

    static func makeToggleRow(title: String, toggle: UISwitch, onChange: @escaping () -> Void) -> (row: UIView, label: UILabel) {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        toggle.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.accessibilityLabel = title
        label.isAccessibilityElement = false // The switch already speaks it.
        toggle.addAction(UIAction { _ in onChange() }, for: .valueChanged)
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: DrawerMetrics.rowHeight),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: DrawerMetrics.rowHorizontalPadding),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -DrawerMetrics.rowHorizontalPadding + 4),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return (row, label)
    }
}
