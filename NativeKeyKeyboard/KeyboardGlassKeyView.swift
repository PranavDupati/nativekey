import UIKit

/// Single-layer translucent keycap calibrated to sit directly on iOS 27's native
/// Liquid Glass keyboard sheet — NO nested UIGlassEffect halos and NO chunky borders.
final class KeyboardGlassKeyView: UIView {
    var spec: KeySpec

    private let backgroundContainer = UIView()
    private let flickLabelView = UILabel()
    private let titleLabel = UILabel()
    private let iconView = UIImageView()

    private var isDarkTheme: Bool = true
    private var isActiveModifier: Bool = false
    private var hasFlickLabel: Bool = false
    private var flickProgress: CGFloat = 0

    init(spec: KeySpec) {
        self.spec = spec
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        isUserInteractionEnabled = false
        backgroundColor = .clear

        backgroundContainer.isUserInteractionEnabled = false
        backgroundContainer.layer.cornerCurve = .continuous
        backgroundContainer.layer.cornerRadius = 9.0
        backgroundContainer.clipsToBounds = true
        addSubview(backgroundContainer)

        flickLabelView.isUserInteractionEnabled = false
        flickLabelView.textAlignment = .center
        flickLabelView.font = .systemFont(ofSize: 11.5, weight: .regular)
        flickLabelView.isHidden = true
        addSubview(flickLabelView)

        titleLabel.isUserInteractionEnabled = false
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.7
        addSubview(titleLabel)

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .scaleAspectFit
        addSubview(iconView)

        accessibilityTraits = .keyboardKey
        accessibilityLabel = accessibleName(for: spec)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundContainer.frame = bounds
        let radius: CGFloat = bounds.height > 48 ? 10.0 : 8.5
        backgroundContainer.layer.cornerRadius = radius

        if hasFlickLabel {
            let isCompact = bounds.height < 48
            let drop = flickProgress * (bounds.height * 0.28)
            flickLabelView.font = .systemFont(ofSize: isCompact ? 9.5 : 11.5, weight: .regular)
            flickLabelView.frame = CGRect(x: 0, y: (isCompact ? 2.5 : 4.0) + drop, width: bounds.width, height: isCompact ? 11 : 14)
            flickLabelView.transform = CGAffineTransform(scaleX: 1.0 + flickProgress * 0.55, y: 1.0 + flickProgress * 0.55)
            flickLabelView.alpha = 0.48 + flickProgress * 0.52

            titleLabel.frame = CGRect(x: 2, y: bounds.height * (isCompact ? 0.26 : 0.29) + drop * 0.5, width: bounds.width - 4, height: bounds.height * 0.66)
            titleLabel.alpha = max(0.18, 1.0 - flickProgress * 0.78)
        } else {
            let yOffset: CGFloat = (spec.kind == .comma || spec.kind == .period) ? -2.0 : -0.5
            titleLabel.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: yOffset)
            titleLabel.alpha = 1.0
        }

        let iconSize = min(bounds.height * 0.42, 20.5)
        iconView.frame = CGRect(
            x: (bounds.width - iconSize) / 2,
            y: (bounds.height - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
    }

    func apply(
        label: String,
        flickLabel: String? = nil,
        systemImage: String?,
        isDark: Bool,
        isActiveModifier: Bool,
        usesNativeGlass: Bool
    ) {
        self.isDarkTheme = isDark
        self.isActiveModifier = isActiveModifier
        self.hasFlickLabel = (flickLabel != nil && systemImage == nil)

        flickLabelView.text = flickLabel
        flickLabelView.isHidden = !hasFlickLabel
        flickProgress = 0

        titleLabel.text = systemImage == nil ? label : nil
        titleLabel.isHidden = (systemImage != nil)

        if let systemImage {
            let weight: UIImage.SymbolWeight = (spec.kind == .shift && isActiveModifier) ? .semibold : .regular
            let config = UIImage.SymbolConfiguration(pointSize: spec.kind == .returnKey ? 18.5 : 18, weight: weight)
            iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        switch spec.kind {
        case .character:
            titleLabel.font = .systemFont(ofSize: hasFlickLabel ? 21 : 23, weight: .regular)
        case .comma, .period:
            titleLabel.font = .systemFont(ofSize: hasFlickLabel ? 21 : 23, weight: .regular)
        case .modeSwitch, .returnKey:
            titleLabel.font = .systemFont(ofSize: 15.5, weight: .regular)
        default:
            titleLabel.font = .systemFont(ofSize: 17, weight: .regular)
        }

        updateColors(pressed: false)
        setNeedsLayout()
    }

    /// Ultra-fast in-place label/icon update used on Shift & Auto-Cap so we NEVER rebuild UIViews mid-typing!
    func updateForShiftState(_ shiftState: ShiftState, isDark: Bool) {
        self.isDarkTheme = isDark
        switch spec.kind {
        case .character(let text):
            let updated = (shiftState == .lowercase) ? text.lowercased() : text.uppercased()
            spec = KeySpec(
                id: spec.id,
                kind: .character(updated),
                label: updated,
                flickLabel: spec.flickLabel,
                systemImage: spec.systemImage,
                widthWeight: spec.widthWeight,
                alternatives: spec.alternatives.map { shiftState == .lowercase ? $0.lowercased() : $0.uppercased() },
                isAccent: spec.isAccent,
                isSecondary: spec.isSecondary
            )
            titleLabel.text = updated
            accessibilityLabel = updated
        case .shift:
            isActiveModifier = (shiftState != .lowercase)
            let symbolName: String
            switch shiftState {
            case .lowercase: symbolName = "shift"
            case .shifted: symbolName = "shift.fill"
            case .capsLocked: symbolName = "capslock.fill"
            }
            let weight: UIImage.SymbolWeight = isActiveModifier ? .semibold : .regular
            iconView.image = UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: weight))
            updateColors(pressed: false)
        default:
            break
        }
    }

    func setFlickProgress(_ progress: CGFloat) {
        let clamped = max(0, min(1, progress))
        flickProgress = clamped
        setNeedsLayout()
        layoutIfNeeded()
    }

    func setPressed(_ pressed: Bool) {
        updateColors(pressed: pressed)
        UIView.animate(withDuration: pressed ? 0.04 : 0.12, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.backgroundContainer.transform = pressed ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
        }
    }

    private func updateColors(pressed: Bool) {
        let fgColor: UIColor
        let bgColor: UIColor

        if isDarkTheme {
            if spec.isAccent {
                // Matches Apple's clean frosted bright-gray Return/Search key without nested glass borders.
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.70)
                    : UIColor.white.withAlphaComponent(0.52)
                fgColor = UIColor(white: 0.18, alpha: 0.80)
            } else if spec.kind == .shift && isActiveModifier {
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.46)
                    : UIColor.white.withAlphaComponent(0.28)
                fgColor = .white
            } else if spec.isSecondary {
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.32)
                    : UIColor.white.withAlphaComponent(0.18)
                fgColor = UIColor.white.withAlphaComponent(0.95)
            } else if spec.kind == .space {
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.38)
                    : UIColor.white.withAlphaComponent(0.24)
                fgColor = UIColor.white.withAlphaComponent(0.96)
            } else {
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.42)
                    : UIColor.white.withAlphaComponent(0.24)
                fgColor = UIColor.white.withAlphaComponent(0.98)
            }
            flickLabelView.textColor = UIColor.white.withAlphaComponent(0.54)
            layer.shadowOpacity = 0.0
        } else {
            if spec.isAccent {
                bgColor = pressed
                    ? UIColor.systemBlue.withAlphaComponent(0.82)
                    : UIColor.systemBlue.withAlphaComponent(0.94)
                fgColor = .white
            } else if spec.kind == .shift && isActiveModifier {
                bgColor = .white
                fgColor = .label
            } else if spec.isSecondary {
                bgColor = pressed
                    ? UIColor.white.withAlphaComponent(0.95)
                    : UIColor(white: 0.72, alpha: 0.42)
                fgColor = UIColor(white: 0.08, alpha: 0.92)
            } else {
                bgColor = pressed
                    ? UIColor(white: 0.88, alpha: 0.95)
                    : UIColor.white.withAlphaComponent(0.92)
                fgColor = UIColor(white: 0.06, alpha: 0.96)
            }
            flickLabelView.textColor = UIColor.black.withAlphaComponent(0.45)
            layer.shadowOpacity = 0.14
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: 1)
            layer.shadowRadius = 0.5
        }

        backgroundContainer.backgroundColor = bgColor
        titleLabel.textColor = fgColor
        iconView.tintColor = fgColor
    }

    private func accessibleName(for spec: KeySpec) -> String {
        switch spec.kind {
        case .character(let text): return text
        case .shift: return "Shift"
        case .backspace: return "Delete"
        case .modeSwitch(_, let label): return label
        case .comma: return "Comma"
        case .period: return "Period"
        case .space: return "Space"
        case .returnKey: return "Return"
        case .dismiss: return "Dismiss Keyboard"
        }
    }
}
