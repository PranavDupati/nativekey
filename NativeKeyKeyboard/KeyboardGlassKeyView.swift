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
    private var flickRestRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (1, 1, 1, 0.36)
    private var flickPeakRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (1, 1, 1, 1.0)
    private var flickPressedBgColor: UIColor = UIColor.white.withAlphaComponent(0.11)
    private var isFlickHoldingDark: Bool = false
    private var flickDisplayLink: CADisplayLink?
    private var flickAnimStartTime: CFTimeInterval = 0
    private var flickAnimHoldDuration: CFTimeInterval = 0
    private var flickAnimReturnDuration: CFTimeInterval = 0.20
    private var flickAnimStartProgress: CGFloat = 0
    private var flickFontHeight: CGFloat = 0
    private var flickBaseMainFontSize: CGFloat = 0
    private var flickLastColorWasPeak: Bool = false
    private var normalBgColor: UIColor = .clear
    private var pressedBgColor: UIColor = .clear
    private var isPressedState: Bool = false
    private var isReleaseAnimating: Bool = false
    private static let pressedTransform = CGAffineTransform(scaleX: 0.96, y: 0.96)
    private static let releaseAnimKey = "rk"
    private static let adaptiveFrameRate = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    private static let flickReturnDuration: CFTimeInterval = 0.20
    private static let flickHoldDuration: CFTimeInterval = 0.05
    private static let flickSplitProgress: CGFloat = 0.31
    private static let flickEaseExponent: Double = 1.65

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var target: KeyboardGlassKeyView?
        init(target: KeyboardGlassKeyView) { self.target = target }
        @objc func tick(_ link: CADisplayLink) {
            guard let target else {
                link.invalidate()
                return
            }
            target.handleFlickTick(link)
        }
    }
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

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            stopFlickDisplayLink()
        }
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
            let h = bounds.height
            if h > 8 {
                let targetFlickFont = max(15.0, min(22.0, h * 0.44))
                if targetFlickFont != flickFontHeight {
                    flickFontHeight = targetFlickFont
                    flickLabelView.font = .systemFont(ofSize: targetFlickFont, weight: .regular)
                }
                let targetMainFont: CGFloat = h < 38 ? 17.5 : (h < 46 ? 20.5 : 22.0)
                if targetMainFont != flickBaseMainFontSize {
                    flickBaseMainFontSize = targetMainFont
                    switch spec.kind {
                    case .character, .comma, .period:
                        titleLabel.font = .systemFont(ofSize: targetMainFont, weight: .regular)
                    default:
                        break
                    }
                }
            }
            applyFlickGeometry()
        } else {
            if case .character = spec.kind {
                let targetFontSize: CGFloat = bounds.height < 35 ? 17.5 : (bounds.height < 41 ? 20.5 : 24.0)
                if titleLabel.font.pointSize != targetFontSize {
                    titleLabel.font = .systemFont(ofSize: targetFontSize, weight: .regular)
                }
            }
            let yOffset: CGFloat = (spec.kind == .comma || spec.kind == .period) ? -2.0 : -0.5
            titleLabel.transform = .identity
            titleLabel.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: yOffset)
            titleLabel.alpha = 1.0
        }

        iconView.frame = bounds.insetBy(dx: 2, dy: 2)
    }

    /// Updates flick visuals purely via GPU-friendly transform/center/alpha (no layout pass, no font churn)
    /// matching frame-by-frame measurements of iPadOS 27's native key flick:
    /// - Keycap stays full size (no 0.96 shrink) and darkens (~35%) until return completes.
    /// - Secondary glyph: rest `0.253 H` / `0.60×` / muted → peak `0.514 H` / `1.00×` / pure white.
    /// - Secondary glyph stays pure white for `p ∈ [0.31, 1.0]` and fades color over `p ∈ [0.0, 0.31]`.
    /// - Primary glyph only exists for `p ∈ [0.0, 0.31]`: slides `+0.115 H` down, scales `1.0 → 0.62`, fades `1.0 → 0.0`.
    private func applyFlickGeometry() {
        let h = bounds.height
        guard h > 8 else { return }
        let fullFontSize = flickFontHeight > 0 ? flickFontHeight : max(15.0, min(22.0, h * 0.44))
        // Matches iPadOS Q–P resting proportion (cap height ~0.144 H, subtle muted hint at top).
        let restScale: CGFloat = 0.46
        let restCenterY: CGFloat = h * 0.255
        let activeCenterY: CGFloat = h * 0.514
        let p = flickProgress

        flickLabelView.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: fullFontSize + 6)
        flickLabelView.center = CGPoint(
            x: bounds.width * 0.5,
            y: restCenterY + (activeCenterY - restCenterY) * p
        )
        let fScale = restScale + (1.0 - restScale) * p
        flickLabelView.transform = CGAffineTransform(scaleX: fScale, y: fScale)
        if p >= Self.flickSplitProgress {
            if !flickLastColorWasPeak {
                flickLabelView.textColor = flickColor
                flickLastColorWasPeak = true
            }
        } else {
            flickLastColorWasPeak = false
            let t = p / Self.flickSplitProgress
            let r = flickRestRGBA.r + (flickPeakRGBA.r - flickRestRGBA.r) * t
            let g = flickRestRGBA.g + (flickPeakRGBA.g - flickRestRGBA.g) * t
            let b = flickRestRGBA.b + (flickPeakRGBA.b - flickRestRGBA.b) * t
            let a = flickRestRGBA.a + (flickPeakRGBA.a - flickRestRGBA.a) * t
            flickLabelView.textColor = UIColor(red: r, green: g, blue: b, alpha: a)
        }
        flickLabelView.alpha = 1.0

        let mainRestCenterY: CGFloat = h * 0.675
        let q = min(1.0, p / Self.flickSplitProgress)
        let mainAlpha = 1.0 - q
        let mainScale = 1.0 - 0.38 * q
        titleLabel.bounds = CGRect(x: 0, y: 0, width: max(1, bounds.width - 4), height: h * 0.56)
        titleLabel.center = CGPoint(
            x: bounds.width * 0.5,
            y: mainRestCenterY + (h * 0.115) * q
        )
        titleLabel.transform = (q == 0) ? .identity : CGAffineTransform(scaleX: mainScale, y: mainScale)
        titleLabel.alpha = mainAlpha
    }

    private func stopFlickDisplayLink() {
        flickDisplayLink?.invalidate()
        flickDisplayLink = nil
    }

    private func handleFlickTick(_ link: CADisplayLink) {
        let elapsed = link.timestamp - flickAnimStartTime
        if elapsed < flickAnimHoldDuration {
            return
        }
        let retElapsed = elapsed - flickAnimHoldDuration
        if retElapsed >= flickAnimReturnDuration {
            stopFlickDisplayLink()
            flickProgress = 0
            isFlickHoldingDark = false
            applyFlickGeometry()
            backgroundContainer.backgroundColor = isPressedState ? pressedBgColor : normalBgColor
            return
        }
        let u = max(0.0, min(1.0, retElapsed / flickAnimReturnDuration))
        let eased = CGFloat(pow(1.0 - u, Self.flickEaseExponent))
        flickProgress = flickAnimStartProgress * eased
        applyFlickGeometry()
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

        stopFlickDisplayLink()
        isFlickHoldingDark = false
        flickLastColorWasPeak = false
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
            case .shortcut, .customButton:
                pointSize = 17.5
                weight = .regular
            default:
                pointSize = 20.5
                weight = .regular
            }
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
                ?? (spec.kind == .customButton ? UIImage(systemName: "command", withConfiguration: config) : nil)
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
        stopFlickDisplayLink()
        if clamped > 0 {
            if !isFlickHoldingDark {
                isFlickHoldingDark = true
                // Native iPadOS flick keeps the keycap full size (no 0.96 shrink) and visibly darkened.
                if isReleaseAnimating {
                    backgroundContainer.layer.removeAnimation(forKey: Self.releaseAnimKey)
                    isReleaseAnimating = false
                }
                backgroundContainer.transform = .identity
                backgroundContainer.backgroundColor = flickPressedBgColor
            }
        } else if isFlickHoldingDark {
            isFlickHoldingDark = false
            backgroundContainer.backgroundColor = isPressedState ? pressedBgColor : normalBgColor
        }
        guard clamped != flickProgress else { return }
        flickProgress = clamped
        if hasFlickLabel {
            applyFlickGeometry()
        }
    }

    /// Replicates iPadOS 27's exact measured flick release at 120 Hz:
    /// - Holds the promoted glyph centered in pure white for ~50 ms while the keycap stays darkened.
    /// - Animates `p: 1 → 0` over 200 ms with `(1 - u)^1.65` ease-out:
    ///   secondary glyph lifts & shrinks (`0.514H/1.00× → 0.253H/0.60×`), fading color over `p ∈ [0.31, 0]`;
    ///   primary glyph fades back in at `p = 0.31` rising from `0.81H/0.62× → 0.695H/1.00×`.
    /// - Restores resting keycap luminance cleanly once `p` reaches `0`.
    func resetFlick(committed: Bool) {
        guard hasFlickLabel, (flickProgress > 0 || isFlickHoldingDark) else { return }
        stopFlickDisplayLink()

        if committed && !UIAccessibility.isReduceMotionEnabled {
            flickProgress = 1.0
            isFlickHoldingDark = true
            backgroundContainer.transform = .identity
            backgroundContainer.backgroundColor = flickPressedBgColor
            applyFlickGeometry()
            flickAnimStartTime = CACurrentMediaTime()
            flickAnimHoldDuration = Self.flickHoldDuration
            flickAnimReturnDuration = Self.flickReturnDuration
            flickAnimStartProgress = 1.0
            let link = CADisplayLink(target: DisplayLinkProxy(target: self), selector: #selector(DisplayLinkProxy.tick(_:)))
            link.preferredFrameRateRange = Self.adaptiveFrameRate
            link.add(to: .main, forMode: .common)
            flickDisplayLink = link
        } else if flickProgress > 0.05 && !UIAccessibility.isReduceMotionEnabled {
            flickAnimStartTime = CACurrentMediaTime()
            flickAnimHoldDuration = 0
            flickAnimReturnDuration = max(0.06, Self.flickReturnDuration * Double(flickProgress))
            flickAnimStartProgress = flickProgress
            let link = CADisplayLink(target: DisplayLinkProxy(target: self), selector: #selector(DisplayLinkProxy.tick(_:)))
            link.preferredFrameRateRange = Self.adaptiveFrameRate
            link.add(to: .main, forMode: .common)
            flickDisplayLink = link
        } else {
            flickProgress = 0
            isFlickHoldingDark = false
            backgroundContainer.backgroundColor = isPressedState ? pressedBgColor : normalBgColor
            applyFlickGeometry()
        }
    }

    func setPressed(_ pressed: Bool) {
        guard pressed != isPressedState else { return }
        isPressedState = pressed
        // Hold darkened keycap luminance through the 200 ms flick return on release,
        // but interrupt immediately if the user taps this key again for zero-latency typing.
        if isFlickHoldingDark {
            if !pressed { return }
            stopFlickDisplayLink()
            flickProgress = 0
            isFlickHoldingDark = false
            applyFlickGeometry()
        }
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
            restFlickColor = UIColor.white.withAlphaComponent(0.36)
            flickPeakRGBA = (1, 1, 1, 1.0)
            flickRestRGBA = (1, 1, 1, 0.36)
            flickPressedBgColor = UIColor.white.withAlphaComponent(solidFill ? 0.18 : 0.10)
            flickLastColorWasPeak = false
            flickLabelView.textColor = (flickProgress >= Self.flickSplitProgress) ? flickColor : restFlickColor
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
            restFlickColor = UIColor.black.withAlphaComponent(0.36)
            flickPeakRGBA = (0.06, 0.06, 0.06, 0.96)
            flickRestRGBA = (0, 0, 0, 0.36)
            flickPressedBgColor = UIColor(white: 0.78, alpha: solidFill ? 1.0 : 0.88)
            flickLastColorWasPeak = false
            flickLabelView.textColor = (flickProgress >= Self.flickSplitProgress) ? flickColor : restFlickColor
            if layer.shadowOpacity != 0.14 { layer.shadowOpacity = 0.14 }
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: 1)
            layer.shadowRadius = 0.5
        }

        normalBgColor = normalBg
        pressedBgColor = pressedBg
        isPressedState = pressed
        backgroundContainer.backgroundColor = isFlickHoldingDark ? flickPressedBgColor : (pressed ? pressedBg : normalBg)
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
        case .customButton: return "Custom Shortcut"
        }
    }
}
