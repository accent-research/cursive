import UIKit

/// Searching emoji, like Apple's keyboard: a search field and one row of results above the
/// letter keys, which type into the field. With nothing typed it shows the recent emoji.
public final class EmojiSearchView: UIView {
    /// An emoji tapped: what to type, and the emoji it's a tone of (or itself).
    public var onSelect: ((_ typed: String, _ base: String) -> Void)?
    /// The field's clear button: back to the picker.
    public var onCancel: (() -> Void)?
    /// The keyboard's settings button, which sits at the end of the results row while
    /// searching (user, 2026-11-19: in line with the emoji, so the bar's row isn't needed).
    public let settingsButton = UIButton(type: .system)

    public var theme: KeyboardTheme {
        didSet { applyTheme() }
    }

    public private(set) var query = ""
    private(set) var results: [String] = []
    let catalog: EmojiCatalog
    let history: EmojiHistory
    /// Recents and remembered skin tones only while learning is on (see `EmojiPickerView`).
    public var usesHistory = true
    /// How many emoji the row starts with before anything is typed.
    static let startCount = 60

    private let field = UIView()
    private let icon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    let queryLabel = UILabel()
    let cancelButton = UIButton(type: .custom)
    let emptyLabel = UILabel()
    let row: UICollectionView
    private let layout = UICollectionViewFlowLayout()

    /// How tall it is. It takes the suggestions bar's place, so the keyboard grows by this
    /// less the bar's height while searching (a little more room at the top than at first,
    /// user, 2026-11-19: "a little cramped").
    public static let height: CGFloat = 104

    public init(theme: KeyboardTheme, catalog: EmojiCatalog, history: EmojiHistory) {
        self.theme = theme
        self.catalog = catalog
        self.history = history
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.itemSize = CGSize(width: 44, height: 44)
        layout.sectionInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        row = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        accessibilityIdentifier = "emojiSearchView"
        field.layer.cornerRadius = 10
        field.layer.cornerCurve = .continuous
        addSubview(field)
        icon.contentMode = .center
        field.addSubview(icon)
        queryLabel.font = .systemFont(ofSize: 16)
        queryLabel.accessibilityIdentifier = "emojiSearchQuery"
        field.addSubview(queryLabel)
        cancelButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        cancelButton.accessibilityLabel = "Cancel search"
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        field.addSubview(cancelButton)
        emptyLabel.text = "No Emoji Found"
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textAlignment = .center
        addSubview(emptyLabel)
        row.backgroundColor = .clear
        row.showsHorizontalScrollIndicator = false
        SuggestionBarView.hideEdgeEffects(row)
        row.dataSource = self
        row.delegate = self
        row.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        row.accessibilityIdentifier = "emojiSearchResults"
        addSubview(row)
        settingsButton.accessibilityIdentifier = "emojiSearchSettings"
        addSubview(settingsButton)
        applyTheme()
        setQuery("")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows what matches `query`, each with its remembered tone. With nothing typed: the
    /// recent emoji while learning is on, otherwise (or before any) the start of the list
    /// (user, 2026-11-19).
    public func setQuery(_ query: String) {
        self.query = query
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let shown = { (emoji: EmojiCatalog.Emoji) in
            self.usesHistory ? self.history.shown(emoji.character) : emoji.character
        }
        if !trimmed.isEmpty {
            results = catalog.search(trimmed).map(shown)
        } else if usesHistory, !history.recents.isEmpty {
            results = history.recents
        } else {
            results = catalog.emoji.prefix(Self.startCount).map(shown)
        }
        queryLabel.text = query.isEmpty ? "Search Emoji" : query
        queryLabel.alpha = query.isEmpty ? 0.5 : 1
        emptyLabel.isHidden = !(results.isEmpty && !trimmed.isEmpty)
        row.reloadData()
        row.contentOffset = .zero
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        field.frame = CGRect(x: 8, y: 12, width: bounds.width - 16, height: 36)
        icon.frame = CGRect(x: 4, y: 0, width: 28, height: field.bounds.height)
        cancelButton.frame = CGRect(x: field.bounds.width - 34, y: 0, width: 34, height: field.bounds.height)
        queryLabel.frame = CGRect(x: 34, y: 0, width: field.bounds.width - 70, height: field.bounds.height)
        let rowTop = field.frame.maxY + 4
        // Wider with private mode's eye beside the icon.
        let buttonWidth = max(48, (settingsButton.image(for: .normal)?.size.width ?? 0) + 16)
        row.frame = CGRect(x: 0, y: rowTop, width: bounds.width - buttonWidth, height: bounds.height - rowTop)
        settingsButton.frame = CGRect(x: row.frame.maxX, y: rowTop, width: buttonWidth, height: row.frame.height)
        emptyLabel.frame = row.frame
    }

    private func applyTheme() {
        backgroundColor = theme.surface
        field.backgroundColor = theme.keyFill
        icon.tintColor = theme.barText
        queryLabel.textColor = theme.keyText
        cancelButton.tintColor = theme.barText
        emptyLabel.textColor = theme.barText
    }

    func select(at index: Int) {
        let shown = results[index]
        onSelect?(shown, catalog.emoji(for: shown)?.character ?? shown)
    }
}

extension EmojiSearchView: UICollectionViewDataSource, UICollectionViewDelegate {
    public func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
        results.count
    }

    public func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = view.dequeueReusableCell(withReuseIdentifier: EmojiCell.id, for: indexPath) as? EmojiCell
        else { return UICollectionViewCell() }
        let shown = results[indexPath.item]
        cell.show(shown, name: catalog.emoji(for: shown)?.name, side: 44)
        return cell
    }

    public func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        select(at: indexPath.item)
        row.deselectItem(at: indexPath, animated: false)
    }
}
