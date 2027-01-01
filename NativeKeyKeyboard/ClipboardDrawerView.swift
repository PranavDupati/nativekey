import UIKit

@MainActor
protocol ClipboardDrawerDelegate: AnyObject {
    func clipboardDrawerDidSelect(text: String)
    func clipboardDrawerDidRequestCapturePasteboard()
    func clipboardDrawerDidTogglePin(_ item: ClipboardItem)
    func clipboardDrawerDidDelete(_ item: ClipboardItem)
    func clipboardDrawerDidRequestClearUnpinned()
    func clipboardDrawerDidClose()
}

/// Liquid Glass in-keyboard Clipboard History panel.
/// Displays pinned & recent local snippets with zero network usage.
final class ClipboardDrawerView: UIView, UITableViewDataSource, UITableViewDelegate {
    weak var delegate: ClipboardDrawerDelegate?

    private let headerLabel = UILabel()
    private let statusLabel = UILabel()
    private let captureButton = UIButton(type: .system)
    private lazy var clearButton = DrawerIconButton(
        systemImage: "trash",
        accessibilityLabel: "Clear Unpinned Clips",
        pointSize: 11.5,
        weight: .medium
    ) { [weak self] in
        self?.delegate?.clipboardDrawerDidRequestClearUnpinned()
    }
    private lazy var closeButton = DrawerIconButton(
        systemImage: "xmark",
        accessibilityLabel: "Close Clipboard History",
        pointSize: 11,
        weight: .bold
    ) { [weak self] in
        self?.delegate?.clipboardDrawerDidClose()
    }
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private var tableTopWithStatus: NSLayoutConstraint?
    private var tableTopNoStatus: NSLayoutConstraint?

    private var items: [ClipboardItem] = []
    private var isDarkTheme: Bool = true
    private var hasFullAccess: Bool = false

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

        headerLabel.text = "Clipboard"
        headerLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerLabel)

        var captureConfig = UIButton.Configuration.plain()
        captureConfig.title = "Save Copied"
        captureConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 12, weight: .semibold)
            return outgoing
        }
        captureConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 11, bottom: 0, trailing: 11)
        captureConfig.cornerStyle = .capsule
        captureButton.configuration = captureConfig
        captureButton.translatesAutoresizingMaskIntoConstraints = false
        captureButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.clipboardDrawerDidRequestCapturePasteboard()
        }, for: .touchUpInside)
        headerBar.addSubview(captureButton)
        headerBar.addSubview(clearButton)
        headerBar.addSubview(closeButton)

        statusLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        if #available(iOS 26.0, *) {
            tableView.topEdgeEffect.style = .soft
            tableView.bottomEdgeEffect.style = .soft
        }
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

        let topWithStatus = tableView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6)
        let topNoStatus = tableView.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 6)
        tableTopWithStatus = topWithStatus
        tableTopNoStatus = topNoStatus

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor, constant: DrawerMetrics.topInset),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DrawerMetrics.horizontalInset),
            headerBar.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            headerLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 2),
            headerLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            // Away from Close: one missed tap must not wipe the history.
            clearButton.leadingAnchor.constraint(equalTo: headerLabel.trailingAnchor, constant: 12),
            clearButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            captureButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            captureButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            captureButton.heightAnchor.constraint(equalToConstant: DrawerMetrics.iconButtonSize),

            statusLabel.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 3),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset + 2),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(DrawerMetrics.horizontalInset + 2)),

            topNoStatus,
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset - 4),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(DrawerMetrics.horizontalInset - 4)),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DrawerMetrics.bottomInset),

            emptyLabel.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }

    func update(items: [ClipboardItem], isDark: Bool, hasFullAccess: Bool, statusMessage: String?) {
        self.items = items
        self.isDarkTheme = isDark
        self.hasFullAccess = hasFullAccess

        let palette = DrawerPalette.resolve(isDark: isDark)

        headerLabel.textColor = palette.primaryText
        clearButton.apply(palette: palette)
        clearButton.isHidden = items.isEmpty
        closeButton.apply(palette: palette)
        captureButton.configuration?.background.backgroundColor = palette.accentFill
        captureButton.configuration?.baseForegroundColor = palette.accentForeground

        if let statusMessage {
            statusLabel.text = statusMessage
            statusLabel.textColor = isDark ? UIColor.systemYellow.withAlphaComponent(0.92) : UIColor.systemOrange
            statusLabel.isHidden = false
            tableTopNoStatus?.isActive = false
            tableTopWithStatus?.isActive = true
        } else if !hasFullAccess {
            statusLabel.text = "Allow Full Access in Settings to read iOS clipboard."
            statusLabel.textColor = palette.secondaryText
            statusLabel.isHidden = false
            tableTopNoStatus?.isActive = false
            tableTopWithStatus?.isActive = true
        } else {
            statusLabel.text = nil
            statusLabel.isHidden = true
            tableTopWithStatus?.isActive = false
            tableTopNoStatus?.isActive = true
        }

        emptyLabel.text = hasFullAccess
            ? "No clips yet"
            : "Enable Full Access in Settings"
        emptyLabel.textColor = palette.secondaryText
        emptyLabel.isHidden = !items.isEmpty
        tableView.isHidden = items.isEmpty
        tableView.reloadData()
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
