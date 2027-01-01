import UIKit

/// NativeKey's Liquid Glass two-way backspace deletion scrubber.
/// Overlays Row 3 when dragging left from Backspace so you can preview
/// words/characters marked for deletion, slide back right to restore them,
/// and release to commit one undoable delete.
///
/// Interaction concept inspired by @peterdev934 ("backspace should work both ways"):
/// https://x.com/peterdev934/status/2137511379162599801
final class BackspaceScrubBarView: UIView {
    private let trackView = UIView()
    private let selectionFillView = UIView()
    private let ticksLayer = CAShapeLayer()
    private let thumbView = UIView()
    private let thumbIconView = UIImageView()

    private var isDarkTheme: Bool = true
    private var progress: CGFloat = 0 // 0 = right edge (keep all), 1 = left edge (delete all shown)
    private var stopCount: Int = 1
    private var lastTickSize: CGSize = .zero
    private var lastTickStopCount: Int = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        isUserInteractionEnabled = false
        backgroundColor = .clear
        alpha = 0
        isHidden = true

        trackView.layer.cornerCurve = .continuous
        trackView.layer.borderWidth = 0.7
        trackView.clipsToBounds = true
        addSubview(trackView)

        selectionFillView.layer.cornerCurve = .continuous
        trackView.addSubview(selectionFillView)

        ticksLayer.fillColor = UIColor.clear.cgColor
        ticksLayer.lineCap = .round
        ticksLayer.lineWidth = 1.1
        trackView.layer.addSublayer(ticksLayer)

        thumbView.layer.cornerCurve = .continuous
        thumbView.layer.borderWidth = 0.8
        thumbView.layer.shadowColor = UIColor.black.cgColor
        thumbView.layer.shadowOpacity = 0.24
        thumbView.layer.shadowOffset = CGSize(width: 0, height: 2)
        thumbView.layer.shadowRadius = 4
        addSubview(thumbView)

        thumbIconView.image = UIImage(
            systemName: "delete.left.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        thumbIconView.contentMode = .scaleAspectFit
        thumbView.addSubview(thumbIconView)

        applyTheme(isDark: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let trackInset: CGFloat = 6
        let trackRect = bounds.insetBy(dx: trackInset, dy: 2)
        guard trackRect.width > 48 && trackRect.height > 20 else { return }

        trackView.frame = trackRect
        trackView.layer.cornerRadius = trackRect.height * 0.5
        updateScrubGeometry()
        rebuildTicks(in: trackView.bounds)
    }

    func applyTheme(isDark: Bool) {
        self.isDarkTheme = isDark
        if isDark {
            trackView.backgroundColor = UIColor.white.withAlphaComponent(0.11)
            trackView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
            selectionFillView.backgroundColor = UIColor.systemRed.withAlphaComponent(0.30)
            ticksLayer.strokeColor = UIColor.white.withAlphaComponent(0.26).cgColor
            thumbView.backgroundColor = UIColor.white.withAlphaComponent(0.92)
            thumbView.layer.borderColor = UIColor.white.withAlphaComponent(0.96).cgColor
            thumbIconView.tintColor = UIColor(white: 0.14, alpha: 0.92)
        } else {
            trackView.backgroundColor = UIColor.black.withAlphaComponent(0.06)
            trackView.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
            selectionFillView.backgroundColor = UIColor.systemRed.withAlphaComponent(0.20)
            ticksLayer.strokeColor = UIColor.black.withAlphaComponent(0.22).cgColor
            thumbView.backgroundColor = UIColor.white.withAlphaComponent(0.98)
            thumbView.layer.borderColor = UIColor.black.withAlphaComponent(0.10).cgColor
            thumbIconView.tintColor = UIColor.systemRed
        }
    }

    func update(progress: CGFloat, stopCount: Int, hasDeletion: Bool) {
        self.progress = max(0, min(1, progress))
        self.stopCount = max(1, stopCount)
        if hasDeletion {
            thumbIconView.tintColor = isDarkTheme ? UIColor.systemRed : UIColor.systemRed
        } else {
            thumbIconView.tintColor = isDarkTheme ? UIColor(white: 0.14, alpha: 0.92) : UIColor.black.withAlphaComponent(0.76)
        }
        updateScrubGeometry()
        rebuildTicks(in: trackView.bounds)
    }

    private func updateScrubGeometry() {
        let tb = trackView.bounds
        guard tb.width > 48 else { return }

        let thumbWidth: CGFloat = min(54, max(44, tb.height * 1.18))
        let thumbHeight: CGFloat = max(28, tb.height - 6)
        let travel = max(1, tb.width - thumbWidth - 6)
        let thumbXInTrack = 3 + travel * (1 - progress)

        let thumbFrame = CGRect(
            x: trackView.frame.minX + thumbXInTrack,
            y: trackView.frame.midY - thumbHeight / 2,
            width: thumbWidth,
            height: thumbHeight
        )
        thumbView.frame = thumbFrame
        thumbView.layer.cornerRadius = thumbHeight * 0.5
        thumbView.layer.shadowPath = UIBezierPath(
            roundedRect: thumbView.bounds,
            cornerRadius: thumbView.layer.cornerRadius
        ).cgPath

        let iconSize: CGFloat = min(20, thumbHeight * 0.56)
        thumbIconView.frame = CGRect(
            x: (thumbWidth - iconSize) / 2,
            y: (thumbHeight - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )

        // Highlight from the thumb center to the trailing edge of the track.
        let fillStartX = thumbXInTrack + thumbWidth * 0.5
        let fillWidth = max(0, tb.width - fillStartX - 3)
        selectionFillView.frame = CGRect(x: fillStartX, y: 3, width: fillWidth, height: max(0, tb.height - 6))
        selectionFillView.layer.cornerRadius = max(0, (tb.height - 6) * 0.5)
        selectionFillView.isHidden = progress <= 0.01
    }

    private func rebuildTicks(in rect: CGRect) {
        guard rect.width > 48 else {
            ticksLayer.path = nil
            lastTickSize = .zero
            lastTickStopCount = -1
            return
        }
        guard rect.size != lastTickSize || stopCount != lastTickStopCount else { return }
        lastTickSize = rect.size
        lastTickStopCount = stopCount
        let path = UIBezierPath()
        let majorStops = max(1, min(stopCount, 12))
        let usableLeft: CGFloat = 24
        let usableRight: CGFloat = rect.width - 24
        let span = max(1, usableRight - usableLeft)

        for i in 0...majorStops {
            let x = usableLeft + span * CGFloat(i) / CGFloat(majorStops)
            let isMajor = (i == 0 || i == majorStops || i % 2 == 0)
            let tickH: CGFloat = isMajor ? rect.height * 0.36 : rect.height * 0.20
            path.move(to: CGPoint(x: x, y: rect.midY - tickH / 2))
            path.addLine(to: CGPoint(x: x, y: rect.midY + tickH / 2))
        }
        ticksLayer.path = path.cgPath
        ticksLayer.frame = rect
    }

    /// Computes non-overlapping word-boundary (or character fallback) delete lengths from `beforeText`.
    static func buildStops(for beforeText: String) -> [Int] {
        guard !beforeText.isEmpty else { return [0] }
        let chars = Array(beforeText)
        let maxWindow = min(chars.count, 60)
        let tail = Array(chars[(chars.count - maxWindow)...])

        var stops: [Int] = [0]
        var i = tail.count
        while i > 0 {
            // Include any trailing whitespace before the preceding word so one stop feels natural.
            while i > 0 && tail[i - 1].isWhitespace {
                i -= 1
            }
            if i == 0 {
                let count = tail.count
                if stops.last != count { stops.append(count) }
                break
            }
            let ch = tail[i - 1]
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" {
                while i > 0 && (tail[i - 1].isLetter || tail[i - 1].isNumber || tail[i - 1] == "'" || tail[i - 1] == "’") {
                    i -= 1
                }
            } else {
                i -= 1
            }
            let count = tail.count - i
            if count > (stops.last ?? 0) {
                stops.append(count)
            }
            if stops.count >= 14 { break }
        }

        // For single short words (e.g. "hello"), fall back to smooth character-by-character stops.
        if stops.count <= 2 && tail.count >= 2 && tail.count <= 18 {
            return Array(0...tail.count)
        }
        return stops
    }
}
