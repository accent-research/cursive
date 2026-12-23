import UIKit

/// The emoji picker (user, 2026-11-19), laid out like Apple's: a search field on top, the
/// emoji in pages that scroll sideways (recents first), and a bar of categories between ABC
/// and backspace. Holding an emoji with skin tones offers them; the one picked is
/// remembered (`EmojiHistory`). The keyboard controller shows it in place of the keys.
public final class EmojiPickerView: UIView {
    /// An emoji tapped: what to type, and the emoji it's a tone of (or itself).
    public var onSelect: ((_ typed: String, _ base: String) -> Void)?
    /// The backspace pressed and let go (the keyboard runs its repeat in between).
    public var onBackspaceDown: (() -> Void)?
    public var onBackspaceUp: (() -> Void)?
    /// ABC: back to the letters.
    public var onLetters: (() -> Void)?
    /// The search field was tapped.
    public var onSearch: (() -> Void)?

    /// Shown or hidden: the keyboard hides what it covers, since with the system background
    /// it has nothing opaque to cover it with.
    public var onVisibilityChange: (() -> Void)?

    override public var isHidden: Bool {
        didSet {
            if isHidden != oldValue {
                onVisibilityChange?()
            }
        }
    }

    public var theme: KeyboardTheme {
        didSet { applyTheme() }
    }

    let catalog: EmojiCatalog
    let history: EmojiHistory
    /// Recents and remembered skin tones are shown only while learning is on (they're what
    /// learning keeps); otherwise the plain list.
    public var usesHistory = true
    /// The pages shown: recents (if any), then every category.
    private(set) var sections: [(category: EmojiCatalog.Category, emoji: [String])] = []

    let searchButton = UIButton(type: .custom)
    /// The keyboard's settings button, at the end of the search row: the picker covers the
    /// bar it normally sits in (user, 2026-11-19).
    public let settingsButton = UIButton(type: .system)
    let titleLabel = UILabel()
    let grid: UICollectionView
    private let layout = UICollectionViewFlowLayout()
    private let bar = UIStackView()
    let lettersButton = UIButton(type: .custom)
    let backspaceButton = AccessibleBackspaceButton(type: .custom)
    private(set) var categoryButtons: [EmojiCatalog.Category: UIButton] = [:]
    /// The skin-tone choice open over the grid, if any.
    private(set) var tonePopup: EmojiTonePopup?
    /// The page the grid is on (its first visible column).
    private(set) var currentCategory: EmojiCatalog.Category?

    static let searchHeight: CGFloat = 36
    static let barHeight: CGFloat = 40

    public init(theme: KeyboardTheme, catalog: EmojiCatalog, history: EmojiHistory) {
        self.theme = theme
        self.catalog = catalog
        self.history = history
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        accessibilityIdentifier = "emojiPicker"

        setUpSearchRow()
        setUpGrid()
        setUpBottomRow()
        applyTheme()
        reload()
    }

    /// Search, settings and the category title above the grid.
    private func setUpSearchRow() {
        var search = UIButton.Configuration.plain()
        search.image = UIImage(systemName: "magnifyingglass")
        search.imagePadding = 6
        search.title = String(localized: "Search Emoji", bundle: KeyboardKitStrings.bundle)
        search.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        searchButton.configuration = search
        searchButton.contentHorizontalAlignment = .leading
        searchButton.layer.cornerRadius = 10
        searchButton.layer.cornerCurve = .continuous
        searchButton.accessibilityIdentifier = "emojiSearch"
        searchButton.addAction(UIAction { [weak self] _ in self?.onSearch?() }, for: .touchUpInside)
        addSubview(searchButton)
        settingsButton.accessibilityIdentifier = "emojiSettings"
        addSubview(settingsButton)

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(titleLabel)
    }

    private func setUpGrid() {
        grid.backgroundColor = .clear
        grid.showsHorizontalScrollIndicator = false
        SuggestionBarView.hideEdgeEffects(grid)
        grid.dataSource = self
        grid.delegate = self
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        grid.accessibilityIdentifier = "emojiGrid"
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.35
        grid.addGestureRecognizer(hold)
        addSubview(grid)
    }

    /// ABC, the category buttons and backspace below the grid.
    private func setUpBottomRow() {
        lettersButton.setTitle("ABC", for: .normal)
        lettersButton.titleLabel?.font = .systemFont(ofSize: 16)
        let lettersLabel = String(localized: "Letters", bundle: KeyboardKitStrings.bundle)
        lettersButton.accessibilityLabel = lettersLabel
        lettersButton.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([lettersLabel, "Letters", "ABC"])
        lettersButton.accessibilityIdentifier = "emojiLetters"
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        backspaceButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        let deleteLabel = String(localized: "Delete", bundle: KeyboardKitStrings.bundle)
        let backspaceLabel = String(localized: "Backspace", bundle: KeyboardKitStrings.bundle)
        backspaceButton.accessibilityLabel = deleteLabel
        backspaceButton.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([
            deleteLabel, backspaceLabel, "Delete", "Backspace",
        ])
        backspaceButton.accessibilityIdentifier = "emojiBackspace"
        backspaceButton.onAccessibilityActivate = { [weak self] in
            self?.onBackspaceDown?()
            self?.onBackspaceUp?()
        }
        backspaceButton.addAction(UIAction { [weak self] _ in self?.onBackspaceDown?() }, for: .touchDown)
        for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel] {
            backspaceButton.addAction(UIAction { [weak self] _ in self?.onBackspaceUp?() }, for: event)
        }
        bar.axis = .horizontal
        bar.distribution = .fillEqually
        for category in EmojiCatalog.Category.allCases {
            let button = UIButton(type: .custom)
            button.setImage(UIImage(
                systemName: category.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)
            ), for: .normal)
            button.accessibilityLabel = category.title
            button.addAction(UIAction { [weak self] _ in self?.show(category) }, for: .touchUpInside)
            categoryButtons[category] = button
            bar.addArrangedSubview(button)
        }
        addSubview(lettersButton)
        addSubview(bar)
        addSubview(backspaceButton)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Reads recents and remembered tones again, and goes to the first page.
    public func reload() {
        dismissTones()
        var pages: [(EmojiCatalog.Category, [String])] = []
        let recents = usesHistory ? history.recents : []
        if !recents.isEmpty {
            pages.append((.recents, recents))
        }
        for category in EmojiCatalog.Category.allCases where category != .recents {
            let emoji = catalog.byCategory[category] ?? []
            pages.append((category, emoji.map { usesHistory ? history.shown($0.character) : $0.character }))
        }
        sections = pages
        categoryButtons[.recents]?.isEnabled = !recents.isEmpty
        grid.reloadData()
        grid.contentOffset = .zero
        setCurrent(sections.first?.category)
    }

    /// Scrolls to `category`'s first emoji.
    public func show(_ category: EmojiCatalog.Category) {
        guard let section = sections.firstIndex(where: { $0.category == category }),
              !sections[section].emoji.isEmpty else { return }
        dismissTones()
        grid.layoutIfNeeded()
        if let frame = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: section))?.frame {
            let maxX = max(0, grid.contentSize.width - grid.bounds.width)
            grid.contentOffset.x = min(max(0, frame.minX - layout.sectionInset.left), maxX)
        }
        setCurrent(category)
    }

    /// Rows of emoji: four in portrait (user, 2026-11-19: five, like Apple's, were too
    /// small), three when short.
    var rowCount: Int {
        grid.bounds.height < 150 ? 3 : 4
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 8
        // Wider with private mode's eye beside the icon.
        let settingsWidth = max(44, (settingsButton.image(for: .normal)?.size.width ?? 0) + 12)
        searchButton.frame = CGRect(
            x: inset, y: 4, width: bounds.width - 2 * inset - settingsWidth, height: Self.searchHeight - 4
        )
        settingsButton.frame = CGRect(
            x: searchButton.frame.maxX, y: 4, width: settingsWidth + inset, height: Self.searchHeight - 4
        )
        titleLabel.frame = CGRect(x: inset + 4, y: Self.searchHeight + 2, width: bounds.width - 2 * inset, height: 16)
        let barTop = bounds.height - Self.barHeight
        let gridTop = titleLabel.frame.maxY + 2
        grid.frame = CGRect(x: 0, y: gridTop, width: bounds.width, height: max(0, barTop - gridTop))
        let side = floor(grid.bounds.height / CGFloat(rowCount))
        if layout.itemSize.width != side, side > 0 {
            layout.itemSize = CGSize(width: side, height: side)
            layout.sectionInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
            layout.invalidateLayout()
        }
        let edge: CGFloat = min(56, bounds.width * 0.13)
        lettersButton.frame = CGRect(x: 0, y: barTop, width: edge, height: Self.barHeight)
        backspaceButton.frame = CGRect(x: bounds.width - edge, y: barTop, width: edge, height: Self.barHeight)
        bar.frame = CGRect(x: edge, y: barTop, width: bounds.width - 2 * edge, height: Self.barHeight)
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            if let indexPath = grid.indexPathForItem(at: gesture.location(in: grid)) {
                showTones(at: indexPath)
            }
        case .changed:
            tonePopup?.highlight(at: convert(point, to: tonePopup))
        case .ended:
            // Letting go on a tone picks it; elsewhere the pop-up stays open for a tap.
            if let popup = tonePopup, let choice = popup.variant(at: convert(point, to: popup)) {
                popup.onChoose?(choice)
            } else {
                tonePopup?.highlight(at: nil)
            }
        default:
            dismissTones()
        }
    }

    override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // A tap outside the open pop-up closes it, and does nothing else.
        if let popup = tonePopup, !popup.frame.contains(point) {
            if event?.type == .touches {
                dismissTones()
            }
            return self
        }
        return super.hitTest(point, with: event)
    }
}

extension EmojiPickerView {
    func applyTheme() {
        backgroundColor = theme.surface
        searchButton.backgroundColor = theme.keyFill
        searchButton.configuration?.baseForegroundColor = theme.barText
        titleLabel.textColor = theme.barText
        lettersButton.setTitleColor(theme.keyText, for: .normal)
        backspaceButton.tintColor = theme.keyText
        updateCategoryButtons()
    }

    func setCurrent(_ category: EmojiCatalog.Category?) {
        currentCategory = category
        titleLabel.text = category?.title.uppercased()
        updateCategoryButtons()
    }

    func updateCategoryButtons() {
        for (category, button) in categoryButtons {
            button.tintColor = category == currentCategory ? theme.keyText : theme.barText.withAlphaComponent(0.6)
            button.backgroundColor = category == currentCategory ? theme.keyFill : .clear
            button.layer.cornerRadius = 8
            button.accessibilityTraits = category == currentCategory ? [.button, .selected] : .button
        }
    }

    // MARK: Choosing

    /// The emoji at `indexPath` is tapped: types it as shown (with its remembered tone).
    func select(at indexPath: IndexPath) {
        let shown = sections[indexPath.section].emoji[indexPath.item]
        onSelect?(shown, catalog.emoji(for: shown)?.character ?? shown)
    }

    /// Opens the skin tones of the emoji at `indexPath`, if it has any. Returns the pop-up.
    @discardableResult
    func showTones(at indexPath: IndexPath) -> EmojiTonePopup? {
        dismissTones()
        let shown = sections[indexPath.section].emoji[indexPath.item]
        guard let item = catalog.emoji(for: shown), item.hasTones,
              let cell = layout.layoutAttributesForItem(at: indexPath)
        else { return nil }
        let rows = item.tones.count == 25
            ? [[item.character]] + stride(from: 0, to: 25, by: 5).map { Array(item.tones[$0 ..< $0 + 5]) }
            : [[item.character] + item.tones]
        let popup = EmojiTonePopup(rows: rows, base: item.character, cellSide: min(cell.size.width, 40), theme: theme)
        let cellFrame = grid.convert(cell.frame, to: self)
        var origin = CGPoint(x: cellFrame.midX - popup.bounds.width / 2, y: cellFrame.minY - popup.bounds.height - 4)
        origin.x = min(max(4, origin.x), bounds.width - popup.bounds.width - 4)
        origin.y = max(4, origin.y)
        popup.frame.origin = origin
        popup.onChoose = { [weak self] typed in
            self?.dismissTones()
            self?.onSelect?(typed, item.character)
        }
        addSubview(popup)
        tonePopup = popup
        return popup
    }

    public func dismissTones() {
        tonePopup?.removeFromSuperview()
        tonePopup = nil
    }
}

extension EmojiPickerView: UICollectionViewDataSource, UICollectionViewDelegate {
    public func numberOfSections(in _: UICollectionView) -> Int {
        sections.count
    }

    public func collectionView(_: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].emoji.count
    }

    public func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = view.dequeueReusableCell(withReuseIdentifier: EmojiCell.id, for: indexPath) as? EmojiCell
        else { return UICollectionViewCell() }
        let shown = sections[indexPath.section].emoji[indexPath.item]
        let item = catalog.emoji(for: shown)
        let tonesAction: (() -> Bool)? = item?.hasTones == true
            ? { [weak self] in self?.showTones(at: indexPath) != nil }
            : nil
        cell.show(shown, name: item?.name, side: layout.itemSize.width, tonesAction: tonesAction)
        return cell
    }

    public func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        select(at: indexPath)
        grid.deselectItem(at: indexPath, animated: false)
    }

    public func scrollViewDidScroll(_: UIScrollView) {
        dismissTones()
        let probe = CGPoint(x: grid.contentOffset.x + layout.sectionInset.left + 1, y: 1)
        if let indexPath = grid.indexPathForItem(at: probe) ?? grid.indexPathsForVisibleItems.min(),
           sections.indices.contains(indexPath.section),
           sections[indexPath.section].category != currentCategory
        {
            setCurrent(sections[indexPath.section].category)
        }
    }
}
