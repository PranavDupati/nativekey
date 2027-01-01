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
    private var isAccentOverride: Bool? = nil
    private var hasFlickLabel: Bool = false
    private var flickProgress: CGFloat = 0
    private var flickColor: UIColor = .white
    private var restFlickColor: UIColor = .white
    private var flickResetGeneration: Int = 0
    private var normalBgColor: UIColor = .clear
    private var pressedBgColor: UIColor = .clear
    private var isPressedState: Bool = false
    private var isReleaseAnimating: Bool = false
    private static let pressedTransform = CGAffineTransform(scaleX: 0.96, y: 0.96)
    private static let releaseAnimKey = "rk"
    private static let adaptiveFrameRate = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    private static let releaseScaleAnimation: CABasicAnimation = {
        let anim = CABasicAnimation(keyPath: "transform.scale")
        anim.fromValue = 0.96
        anim.toValue = 1.0
        anim.duration = 0.065
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        anim.preferredFrameRateRange = adaptiveFrameRate
        return anim
    }()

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
        backgroundContainer.layer.cornerRadius = 11.0
        backgroundContainer.layer.borderWidth = 0.5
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
        iconView.contentMode = .center
        addSubview(iconView)

        // Without this VoiceOver cannot see the keys at all: it only finds the bare touch surface.
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityLabel = accessibleName(for: spec)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Not `frame`: a pressed key is scaled down, and setting its frame would leave it oversized.
        backgroundContainer.bounds = CGRect(origin: .zero, size: bounds.size)
        backgroundContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius: CGFloat = min(13.0, max(10.0, bounds.height * 0.24))
        backgroundContainer.layer.cornerRadius = radius
        if !isDarkTheme && bounds.width > 0 && bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        } else {
            layer.shadowPath = nil
        }

        if hasFlickLabel {
            applyFlickGeometry()
        } else {
            if case .character = spec.kind {
                let targetFontSize: CGFloat = bounds.height < 35 ? 17.5 : (bounds.height < 41 ? 20.5 : 24.0)
                if titleLabel.font.pointSize != targetFontSize {
                    titleLabel.font = .systemFont(ofSize: targetFontSize, weight: .regular)
                }
            }
            let yOffset: CGFloat = (spec.kind == .comma || spec.kind == .period) ? -2.0 : -0.5
            titleLabel.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: yOffset)
            titleLabel.alpha = 1.0
        }

        iconView.frame = bounds.insetBy(dx: 2, dy: 2)
    }

    /// Updates flick visuals directly without triggering a synchronous layout pass during 120 Hz drags.
    /// Mimics native iPadOS: the secondary glyph is rendered at full letter font size (scaled down at rest
    /// for razor-sharp pixels) and glides down to replace the main letter as it fades completely out.
    /// Scales proportionally so flick labels never collide with the main letter on compact (34 pt) or tall keys.
    private func applyFlickGeometry() {
        let h = bounds.height
        guard h > 8 else { return }
        let fullFontSize: CGFloat = max(16.0, min(22.0, h * 0.45))
        let restScale: CGFloat = h < 38 ? 0.42 : (h < 46 ? 0.45 : 0.48)
        let restCenterY: CGFloat = h * 0.20
        let activeCenterY: CGFloat = h * 0.47
        let p = flickProgress

        flickLabelView.font = .systemFont(ofSize: fullFontSize, weight: .regular)
        flickLabelView.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: fullFontSize + 6)
        flickLabelView.center = CGPoint(
            x: bounds.width * 0.5,
            y: restCenterY + (activeCenterY - restCenterY) * p
        )
        let scale = restScale + (1.0 - restScale) * p
        flickLabelView.transform = CGAffineTransform(scaleX: scale, y: scale)
        flickLabelView.textColor = (p > 0.35) ? flickColor : restFlickColor
        flickLabelView.alpha = 1.0

        let mainFontSize: CGFloat = h < 38 ? 17.5 : (h < 46 ? 20.5 : 22.0)
        switch spec.kind {
        case .character, .comma, .period:
            titleLabel.font = .systemFont(ofSize: mainFontSize, weight: .regular)
        default:
            break
        }
        let titleBaseY: CGFloat = h * 0.30
        titleLabel.frame = CGRect(
            x: 2,
            y: titleBaseY + p * (h * 0.18),
            width: bounds.width - 4,
            height: h * 0.66
        )
        // Completely fade out the main letter (matching native iPadOS frames) so only the promoted glyph shows.
        titleLabel.alpha = max(0.0, 1.0 - p * 1.45)
    }

    func apply(
        label: String,
        flickLabel: String? = nil,
        systemImage: String?,
        isDark: Bool,
        isActiveModifier: Bool,
        isAccentOverride: Bool? = nil
    ) {
        self.isDarkTheme = isDark
        self.isActiveModifier = isActiveModifier
        self.isAccentOverride = isAccentOverride
        self.hasFlickLabel = (flickLabel != nil && systemImage == nil)

        flickLabelView.text = flickLabel
        flickLabelView.isHidden = !hasFlickLabel
        flickProgress = 0

        titleLabel.text = systemImage == nil ? label : nil
        titleLabel.isHidden = (systemImage != nil)

        if let systemImage {
            let pointSize: CGFloat
            let weight: UIImage.SymbolWeight
            switch spec.kind {
            case .backspace:
                pointSize = 21.0
                weight = .regular
            case .returnKey:
                pointSize = 21.0
                weight = .regular
            case .shift:
                pointSize = 21.0
                weight = isActiveModifier ? .semibold : .regular
            case .dismiss:
                pointSize = 20.5
                weight = .regular
            case .shortcut:
                pointSize = 17.5
                weight = .regular
            default:
                pointSize = 20.5
                weight = .regular
            }
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        switch spec.kind {
        case .character, .comma, .period:
            titleLabel.font = .systemFont(ofSize: hasFlickLabel ? 21 : 24, weight: .regular)
        case .modeSwitch:
            titleLabel.font = .systemFont(ofSize: 17.0, weight: .regular)
        case .returnKey:
            titleLabel.font = .systemFont(ofSize: 16.5, weight: .regular)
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
            // Rebuild from the base letter. Uppercasing ß produces SS, which
            // cannot be converted back to the original alternate by lowercasing.
            spec = KeyboardLayoutData.charKey(text.lowercased(), upper: shiftState != .lowercase,
                                              includeFlick: spec.flickLabel != nil)
            titleLabel.text = spec.label
            accessibilityLabel = spec.label
        case .shift:
            isActiveModifier = (shiftState != .lowercase)
            let symbolName: String
            switch shiftState {
            case .lowercase:
                symbolName = "shift"
                accessibilityValue = nil
            case .shifted:
                symbolName = "shift.fill"
                accessibilityValue = "Selected"
            case .capsLocked:
                symbolName = "capslock.fill"
                accessibilityValue = "Caps Lock On"
            }
            let weight: UIImage.SymbolWeight = isActiveModifier ? .semibold : .regular
            iconView.image = UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 21.0, weight: weight))
            updateColors(pressed: false)
        default:
            break
        }
    }

    func setFlickProgress(_ progress: CGFloat) {
        let clamped = max(0, min(1, progress))
        flickResetGeneration += 1
        guard clamped != flickProgress else { return }
        flickProgress = clamped
        if hasFlickLabel {
            applyFlickGeometry()
        }
    }

    /// Snaps the keycap back from a flick state. When `committed` is true, briefly holds the
    /// promoted glyph in the center before easing back to the resting letter — matching iPadOS.
    func resetFlick(committed: Bool) {
        guard hasFlickLabel, flickProgress > 0 else { return }
        flickResetGeneration += 1
        let gen = flickResetGeneration

        if committed && !UIAccessibility.isReduceMotionEnabled {
            flickProgress = 1.0
            applyFlickGeometry()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
                guard let self, self.flickResetGeneration == gen else { return }
                UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    self.flickProgress = 0
                    self.applyFlickGeometry()
                }
            }
        } else {
            flickProgress = 0
            applyFlickGeometry()
        }
    }

    func setPressed(_ pressed: Bool) {
        guard pressed != isPressedState else { return }
        isPressedState = pressed
        backgroundContainer.backgroundColor = pressed ? pressedBgColor : normalBgColor
        if UIAccessibility.isReduceMotionEnabled {
            if isReleaseAnimating {
                backgroundContainer.layer.removeAnimation(forKey: Self.releaseAnimKey)
                isReleaseAnimating = false
            }
            backgroundContainer.transform = .identity
            return
        }
        if pressed {
            if isReleaseAnimating {
                backgroundContainer.layer.removeAnimation(forKey: Self.releaseAnimKey)
                isReleaseAnimating = false
            }
            backgroundContainer.transform = Self.pressedTransform
        } else {
            backgroundContainer.transform = .identity
            // Lightweight CABasicAnimation avoids UIView.animate's per-tap closure & transaction overhead.
            backgroundContainer.layer.add(Self.releaseScaleAnimation, forKey: Self.releaseAnimKey)
            isReleaseAnimating = true
        }
    }

    private func updateColors(pressed: Bool) {
        let fgColor: UIColor
        let normalBg: UIColor
        let pressedBg: UIColor

        let useAccent = isAccentOverride ?? spec.isAccent
        let solidFill = UIAccessibility.isReduceTransparencyEnabled

        if isDarkTheme {
            if useAccent {
                // Exact native iOS 26/27 action key (Go/Search/Send/Done): vivid system blue + pure white glyph.
                normalBg = UIColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
                pressedBg = UIColor(red: 0.0, green: 0.40, blue: 0.88, alpha: 1.0)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
            } else if spec.kind == .shift && isActiveModifier {
                normalBg = UIColor.white.withAlphaComponent(solidFill ? 0.50 : 0.36)
                pressedBg = UIColor.white.withAlphaComponent(solidFill ? 0.62 : 0.50)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
            } else if spec.isSecondary {
                // Native iOS 26/27 gives Shift, Backspace, and 123 the same frosted luminance as letter keys.
                normalBg = UIColor.white.withAlphaComponent(solidFill ? 0.34 : 0.24)
                pressedBg = UIColor.white.withAlphaComponent(solidFill ? 0.50 : 0.40)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
            } else if spec.kind == .space {
                normalBg = UIColor.white.withAlphaComponent(solidFill ? 0.34 : 0.24)
                pressedBg = UIColor.white.withAlphaComponent(solidFill ? 0.48 : 0.38)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
            } else {
                normalBg = UIColor.white.withAlphaComponent(solidFill ? 0.36 : 0.24)
                pressedBg = UIColor.white.withAlphaComponent(solidFill ? 0.52 : 0.42)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
            }
            flickColor = .white
            restFlickColor = UIColor.white.withAlphaComponent(0.54)
            flickLabelView.textColor = (flickProgress > 0.35) ? flickColor : restFlickColor
            if layer.shadowOpacity != 0.0 { layer.shadowOpacity = 0.0 }
        } else {
            if useAccent {
                normalBg = UIColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
                pressedBg = UIColor(red: 0.0, green: 0.40, blue: 0.88, alpha: 1.0)
                fgColor = .white
                backgroundContainer.layer.borderColor = UIColor.clear.cgColor
            } else if spec.kind == .shift && isActiveModifier {
                normalBg = .white
                pressedBg = .white
                fgColor = .label
                backgroundContainer.layer.borderColor = UIColor.black.withAlphaComponent(0.04).cgColor
            } else if spec.isSecondary {
                normalBg = solidFill ? UIColor(white: 0.78, alpha: 1.0) : UIColor(white: 0.72, alpha: 0.42)
                pressedBg = UIColor.white.withAlphaComponent(solidFill ? 1.0 : 0.95)
                fgColor = UIColor(white: 0.08, alpha: 0.92)
                backgroundContainer.layer.borderColor = UIColor.black.withAlphaComponent(0.04).cgColor
            } else {
                normalBg = UIColor.white.withAlphaComponent(solidFill ? 1.0 : 0.92)
                pressedBg = UIColor(white: 0.88, alpha: solidFill ? 1.0 : 0.95)
                fgColor = UIColor(white: 0.06, alpha: 0.96)
                backgroundContainer.layer.borderColor = UIColor.black.withAlphaComponent(0.04).cgColor
            }
            flickColor = UIColor(white: 0.06, alpha: 0.96)
            restFlickColor = UIColor.black.withAlphaComponent(0.45)
            flickLabelView.textColor = (flickProgress > 0.35) ? flickColor : restFlickColor
            if layer.shadowOpacity != 0.14 { layer.shadowOpacity = 0.14 }
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: 1)
            layer.shadowRadius = 0.5
        }

        normalBgColor = normalBg
        pressedBgColor = pressedBg
        isPressedState = pressed
        backgroundContainer.backgroundColor = pressed ? pressedBg : normalBg
        titleLabel.textColor = fgColor
        iconView.tintColor = fgColor
    }

    private func accessibleName(for spec: KeySpec) -> String {
        switch spec.kind {
        case .character(let text): return text
        case .shift: return "Shift"
        case .backspace: return "Delete"
        case .modeSwitch(let target, _):
            switch target {
            case .letters: return "Letters"
            case .numbers: return "Numbers"
            case .symbols: return "Symbols"
            }
        case .comma: return "Comma"
        case .period: return "Period"
        case .space: return "Space"
        case .returnKey: return "Return"
        case .dismiss: return "Dismiss Keyboard"
        case .shortcut(let action): return action.title
        }
    }
}
