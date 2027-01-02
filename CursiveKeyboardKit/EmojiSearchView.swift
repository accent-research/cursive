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
    /// The word row's words: a swipe's other readings, or completions of the word being typed.
    public private(set) var words: [String] = []
    /// The words a swipe was read as (first: the one in the search), while its word is last.
    private var swipeReadings: [String] = []
    /// The word row under the results (portrait only: user, 2026-11-20).
    public var showsWords = false {
        didSet {
            wordBar.isHidden = !showsWords
            setNeedsLayout()
        }
    }

    /// How tall it is with the word row or without.
    public var preferredHeight: CGFloat {
        Self.height + (showsWords ? KeyboardView.topBarHeight : 0)
    }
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
    /// The word row: the keyboard's suggestions bar, so it scrolls to more words.
    let wordBar: SuggestionBarView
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
        wordBar = SuggestionBarView(theme: theme)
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
        cancelButton.accessibilityLabel = String(localized: "Cancel search", bundle: KeyboardKitStrings.bundle)
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        field.addSubview(cancelButton)
        emptyLabel.text = String(localized: "No Emoji Found", bundle: KeyboardKitStrings.bundle)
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
        wordBar.accessibilityIdentifier = "emojiSearchWords"
        wordBar.isHidden = true
        wordBar.onSelect = { [weak self] word in self?.pickWord(word) }
        addSubview(wordBar)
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
        swipeReadings = []
        show(query)
        let typed = EmojiCatalog.words(query)
        let typing = !(query.last?.isWhitespace ?? true)
        setWords(typing ? catalog.completions(of: query, after: Array(typed.dropLast()), limit: Self.wordLimit) : [])
    }

    /// A swipe while searching: its word is the next word of the search, and the row offers
    /// its other readings.
    public func swiped(_ readings: [String]) {
        let readings = readings.map { $0.lowercased() }
        guard let word = readings.first else { return }
        let separator = query.isEmpty || query.last?.isWhitespace == true ? "" : " "
        // The results are for every reading, not only the first (user, 2026-12-01): a swipe
        // that read "hears" for "heart" still shows hearts.
        show(query + separator + word, readings: readings.map { query + separator + $0 })
        swipeReadings = readings
        showReadings(current: word)
    }

    /// A word in the row: it replaces the swiped word, or finishes the word being typed.
    public func pickWord(_ word: String) {
        let kept = query.reversed().drop { !$0.isWhitespace }.reversed()
        if swipeReadings.contains(word) {
            show(String(kept) + word)
            showReadings(current: word)
        } else {
            setQuery(String(kept) + word + " ")
        }
    }

    /// Backspace: right after a swipe, the swiped word goes (with the space put before it);
    /// otherwise one character.
    public func deleteBackward() {
        let kept = String(query.reversed().drop { !$0.isWhitespace }.reversed())
        if swipeReadings.contains(where: { kept + $0 == query }) {
            setQuery(kept.last?.isWhitespace == true ? String(kept.dropLast()) : kept)
        } else {
            setQuery(String(query.dropLast()))
        }
    }

    /// How many completions the row offers (it scrolls).
    static let wordLimit = SuggestionBarView.maxSlots

    /// A swipe's readings in the bar, `current` (the one in the search) bold in the middle.
    private func showReadings(current: String) {
        words = swipeReadings.filter { $0 != current }
        wordBar.show(SwipeSuggestions(candidates: [current] + words, casing: .asIs))
    }

    private func setWords(_ new: [String]) {
        words = new
        wordBar.showWords(new)
    }

    /// Shows what matches `query` (or any of `readings`, the queries a swipe could mean).
    private func show(_ query: String, readings: [String] = []) {
        self.query = query
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let shown = { (emoji: EmojiCatalog.Emoji) in
            self.usesHistory ? self.history.shown(emoji.character) : emoji.character
        }
        if !trimmed.isEmpty {
            results = (readings.isEmpty ? catalog.search(trimmed) : catalog.search(anyOf: readings)).map(shown)
        } else if usesHistory, !history.recents.isEmpty {
            results = history.recents
        } else {
            results = catalog.emoji.prefix(Self.startCount).map(shown)
        }
        queryLabel.text = query.isEmpty
            ? String(localized: "Search Emoji", bundle: KeyboardKitStrings.bundle)
            : query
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
        let wordHeight = showsWords ? KeyboardView.topBarHeight : 0
        wordBar.frame = CGRect(x: 0, y: bounds.height - wordHeight, width: bounds.width, height: wordHeight)
        // Wider with private mode's eye beside the icon.
        let buttonWidth = max(48, (settingsButton.image(for: .normal)?.size.width ?? 0) + 16)
        let rowHeight = bounds.height - rowTop - wordHeight
        row.frame = CGRect(x: 0, y: rowTop, width: bounds.width - buttonWidth, height: rowHeight)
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
        wordBar.theme = theme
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
