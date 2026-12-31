import UIKit

@MainActor
protocol ClipboardDrawerDelegate: AnyObject {
    func clipboardDrawerDidSelect(text: String)
    func clipboardDrawerDidRequestCapturePasteboard()
    func clipboardDrawerDidTogglePin(_ item: ClipboardItem)
    func clipboardDrawerDidDelete(_ item: ClipboardItem)
    func clipboardDrawerDidRequestClearUnpinned()
    func clipboardDrawerDidCycleAutocorrectIntensity()
    func clipboardDrawerDidClose()
}

/// Liquid Glass in-keyboard Clipboard History panel.
/// Displays pinned & recent local snippets with zero network usage.
final class ClipboardDrawerView: UIView, UITableViewDataSource, UITableViewDelegate {
    weak var delegate: ClipboardDrawerDelegate?

    private let headerLabel = UILabel()
    private let statusLabel = UILabel()
    private let autocorrectButton = UIButton(type: .system)
    private let captureButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    private var items: [ClipboardItem] = []
    private var isDarkTheme: Bool = true
    private var hasFullAccess: Bool = false
    private var hasLoadedOnce: Bool = false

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

        headerLabel.text = "Clipboard History"
        headerLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerLabel)

        var captureConfig = UIButton.Configuration.plain()
        captureConfig.title = "Save Copied"
        captureConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return outgoing
        }
        captureConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        captureConfig.cornerStyle = .capsule
        captureButton.configuration = captureConfig
        captureButton.translatesAutoresizingMaskIntoConstraints = false
        captureButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.clipboardDrawerDidRequestCapturePasteboard()
        }, for: .touchUpInside)
        headerBar.addSubview(captureButton)

        clearButton.setImage(UIImage(systemName: "trash"), for: .normal)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.clipboardDrawerDidRequestClearUnpinned()
        }, for: .touchUpInside)
        headerBar.addSubview(clearButton)

        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.clipboardDrawerDidClose()
        }, for: .touchUpInside)
        headerBar.addSubview(closeButton)

        statusLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)

        var autoConfig = UIButton.Configuration.plain()
        autoConfig.title = "Auto: Balanced"
        autoConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 11, weight: .semibold)
            return outgoing
        }
        autoConfig.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8)
        autoConfig.cornerStyle = .capsule
        autocorrectButton.configuration = autoConfig
        autocorrectButton.translatesAutoresizingMaskIntoConstraints = false
        autocorrectButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        autocorrectButton.setContentHuggingPriority(.required, for: .horizontal)
        autocorrectButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.clipboardDrawerDidCycleAutocorrectIntensity()
        }, for: .touchUpInside)
        addSubview(autocorrectButton)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ClipboardItemCell.self, forCellReuseIdentifier: ClipboardItemCell.reuseID)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)

        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            headerBar.heightAnchor.constraint(equalToConstant: 32),

            headerLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            headerLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),

            clearButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            clearButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 28),
            clearButton.heightAnchor.constraint(equalToConstant: 28),

            captureButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -6),
            captureButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 2),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: autocorrectButton.leadingAnchor, constant: -8),

            autocorrectButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            autocorrectButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            emptyLabel.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }

    func update(
        items: [ClipboardItem],
        isDark: Bool,
        hasFullAccess: Bool,
        autocorrectIntensity: AutocorrectIntensity = .balanced,
        statusMessage: String?
    ) {
        let needsReload = !hasLoadedOnce || items != self.items || isDark != self.isDarkTheme
        hasLoadedOnce = true
        self.items = items
        self.isDarkTheme = isDark
        self.hasFullAccess = hasFullAccess

        let primary = isDark ? UIColor.white.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.88)
        let secondary = isDark ? UIColor.white.withAlphaComponent(0.62) : UIColor.black.withAlphaComponent(0.56)

        headerLabel.textColor = primary
        clearButton.tintColor = secondary
        closeButton.tintColor = secondary
        captureButton.configuration?.background.backgroundColor = isDark
            ? UIColor.white.withAlphaComponent(0.20)
            : UIColor.systemBlue.withAlphaComponent(0.14)
        captureButton.configuration?.baseForegroundColor = isDark ? .white : .systemBlue

        autocorrectButton.configuration?.title = "Auto: \(autocorrectIntensity.title)"
        autocorrectButton.configuration?.background.backgroundColor = autocorrectIntensity == .aggressive
            ? (isDark ? UIColor.systemBlue.withAlphaComponent(0.45) : UIColor.systemBlue.withAlphaComponent(0.22))
            : (isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08))
        autocorrectButton.configuration?.baseForegroundColor = isDark ? .white : (autocorrectIntensity == .off ? .secondaryLabel : .label)

        if let statusMessage {
            statusLabel.text = statusMessage
            statusLabel.textColor = isDark ? UIColor.systemYellow.withAlphaComponent(0.92) : UIColor.systemOrange
        } else if !hasFullAccess {
            statusLabel.text = "Allow Full Access in Settings to read iOS clipboard. Everything stays 100% local."
            statusLabel.textColor = secondary
        } else {
            statusLabel.text = "On-device only · Tap any clip to insert · Pin favorites"
            statusLabel.textColor = secondary
        }

        emptyLabel.text = hasFullAccess
            ? "No clips saved yet.\nCopy text anywhere, then tap “Save Copied”."
            : "Clipboard access needs Full Access enabled\nin Settings → General → Keyboard → Keyboards → nativekey."
        emptyLabel.textColor = secondary
        emptyLabel.isHidden = !items.isEmpty
        tableView.isHidden = items.isEmpty
        if needsReload {
            tableView.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: ClipboardItemCell.reuseID, for: indexPath) as? ClipboardItemCell else {
            return UITableViewCell()
        }
        let item = items[indexPath.row]
        cell.configure(
            item: item,
            isDark: isDarkTheme,
            onPin: { [weak self] in self?.delegate?.clipboardDrawerDidTogglePin(item) },
            onDelete: { [weak self] in self?.delegate?.clipboardDrawerDidDelete(item) }
        )
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = items[indexPath.row]
        delegate?.clipboardDrawerDidSelect(text: item.text)
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        48
    }
}

private final class ClipboardItemCell: UITableViewCell {
    static let reuseID = "ClipboardItemCell"
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private let cardView = UIView()
    private let textSnippetLabel = UILabel()
    private let metaLabel = UILabel()
    private let pinButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    private var onPin: (() -> Void)?
    private var onDelete: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        cardView.layer.cornerRadius = 10
        cardView.layer.cornerCurve = .continuous
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        textSnippetLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        textSnippetLabel.lineBreakMode = .byTruncatingTail
        textSnippetLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(textSnippetLabel)

        metaLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(metaLabel)

        pinButton.translatesAutoresizingMaskIntoConstraints = false
        pinButton.addAction(UIAction { [weak self] _ in self?.onPin?() }, for: .touchUpInside)
        cardView.addSubview(pinButton)

        deleteButton.setImage(UIImage(systemName: "minus.circle"), for: .normal)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        cardView.addSubview(deleteButton)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2.5),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2.5),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),

            textSnippetLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
            textSnippetLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 6),
            textSnippetLabel.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -6),

            metaLabel.leadingAnchor.constraint(equalTo: textSnippetLabel.leadingAnchor),
            metaLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -5),

            deleteButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -6),
            deleteButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),

            pinButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -2),
            pinButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: 28),
            pinButton.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: ClipboardItem, isDark: Bool, onPin: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.onPin = onPin
        self.onDelete = onDelete

        cardView.backgroundColor = isDark
            ? UIColor.white.withAlphaComponent(item.isPinned ? 0.22 : 0.14)
            : UIColor.white.withAlphaComponent(item.isPinned ? 0.96 : 0.78)
        textSnippetLabel.text = item.previewText
        textSnippetLabel.textColor = isDark ? .white : .label

        let age = Self.relativeFormatter.localizedString(for: item.createdAt, relativeTo: Date())
        metaLabel.text = "\(item.isPinned ? "Pinned · " : "")\(item.characterCountLabel) · \(age)"
        metaLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.55) : UIColor.secondaryLabel

        let pinImage = item.isPinned ? "pin.fill" : "pin"
        pinButton.setImage(UIImage(systemName: pinImage), for: .normal)
        pinButton.tintColor = item.isPinned ? .systemOrange : (isDark ? UIColor.white.withAlphaComponent(0.6) : .secondaryLabel)
        deleteButton.tintColor = isDark ? UIColor.white.withAlphaComponent(0.45) : .tertiaryLabel
    }
}
