import UIKit

@MainActor
protocol EmojiDrawerDelegate: AnyObject {
    func emojiDrawerDidSelect(_ emoji: String)
    func emojiDrawerDidTapBackspace()
    func emojiDrawerDidClose()
}

final class EmojiDrawerView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    weak var delegate: EmojiDrawerDelegate?

    private let abcButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let categoryStack = UIStackView()
    private let collectionView: UICollectionView
    private var selectedCategoryIndex = 0
    private var isDarkTheme = true
    private var deleteTask: Task<Void, Never>?
    private var deleteRepeated = false

    private var currentEmojis: [String] {
        EmojiCatalog.categories[selectedCategoryIndex].emojis
    }

    override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        abcButton.setTitle("ABC", for: .normal)
        abcButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .semibold)
        abcButton.translatesAutoresizingMaskIntoConstraints = false
        abcButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.emojiDrawerDidClose()
        }, for: .touchUpInside)
        header.addSubview(abcButton)

        categoryStack.axis = .horizontal
        categoryStack.spacing = 8
        categoryStack.distribution = .fillEqually
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(categoryStack)

        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.accessibilityLabel = "Delete"
        deleteButton.addAction(UIAction { [weak self] _ in self?.startDeleteRepeat() }, for: .touchDown)
        deleteButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.deleteTask?.cancel()
            if !self.deleteRepeated { self.delegate?.emojiDrawerDidTapBackspace() }
        }, for: .touchUpInside)
        header.addSubview(deleteButton)

        collectionView.backgroundColor = .clear
        collectionView.showsVerticalScrollIndicator = false
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.style = .soft
            collectionView.bottomEdgeEffect.style = .soft
        }
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: DrawerMetrics.topInset),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DrawerMetrics.horizontalInset),
            header.heightAnchor.constraint(equalToConstant: DrawerMetrics.headerHeight),

            abcButton.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            abcButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            deleteButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            deleteButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 34),

            categoryStack.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            categoryStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            categoryStack.leadingAnchor.constraint(greaterThanOrEqualTo: abcButton.trailingAnchor, constant: 8),
            categoryStack.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -8),

            collectionView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DrawerMetrics.headerBottomSpacing),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DrawerMetrics.horizontalInset - 2),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(DrawerMetrics.horizontalInset - 2)),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DrawerMetrics.bottomInset)
        ])

        rebuildCategories()
    }

    private func startDeleteRepeat() {
        deleteTask?.cancel()
        deleteRepeated = false
        deleteTask = Task { @MainActor [weak self] in
            var delay = 440
            while true {
                try? await Task.sleep(for: .milliseconds(delay))
                // Ends on lift, cancel or dragging off the button; the rest covers a drawer that closed meanwhile.
                guard !Task.isCancelled, let self, self.deleteButton.isTracking, self.deleteButton.isTouchInside,
                      !self.isHidden, self.window != nil else { return }
                self.deleteRepeated = true
                self.delegate?.emojiDrawerDidTapBackspace()
                delay = 80
            }
        }
    }

    func applyTheme(isDark: Bool) {
        self.isDarkTheme = isDark
        let palette = DrawerPalette.resolve(isDark: isDark)
        abcButton.setTitleColor(palette.primaryText, for: .normal)
        deleteButton.tintColor = palette.primaryText
        rebuildCategories()
        collectionView.reloadData()
    }

    private func rebuildCategories() {
        categoryStack.arrangedSubviews.forEach {
            categoryStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        for (idx, category) in EmojiCatalog.categories.enumerated() {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: category.systemImage)
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            if idx == selectedCategoryIndex {
                config.baseForegroundColor = isDarkTheme ? .white : .systemBlue
                config.background.backgroundColor = isDarkTheme
                    ? UIColor.white.withAlphaComponent(0.22)
                    : UIColor.systemBlue.withAlphaComponent(0.16)
                config.background.cornerRadius = 10
            } else {
                config.baseForegroundColor = isDarkTheme
                    ? UIColor.white.withAlphaComponent(0.55)
                    : UIColor.black.withAlphaComponent(0.5)
            }
            button.configuration = config
            button.accessibilityLabel = category.title
            button.accessibilityTraits = idx == selectedCategoryIndex ? [.button, .selected] : .button
            button.addAction(UIAction { [weak self] _ in
                self?.selectedCategoryIndex = idx
                self?.rebuildCategories()
                self?.collectionView.reloadData()
                self?.collectionView.setContentOffset(.zero, animated: false)
            }, for: .touchUpInside)
            categoryStack.addArrangedSubview(button)
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        currentEmojis.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.reuseID, for: indexPath) as? EmojiCell else {
            return UICollectionViewCell()
        }
        cell.label.text = currentEmojis[indexPath.item]
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        delegate?.emojiDrawerDidSelect(currentEmojis[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let cols: CGFloat = collectionView.bounds.width > 500 ? 12 : 8
        let totalSpacing = (cols - 1) * 4
        let side = floor((collectionView.bounds.width - totalSpacing) / cols)
        return CGSize(width: max(32, side), height: 36)
    }
}

private final class EmojiCell: UICollectionViewCell {
    static let reuseID = "EmojiCell"
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 26)
        label.textAlignment = .center
        label.frame = contentView.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
