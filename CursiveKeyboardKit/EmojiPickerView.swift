import UIKit

/// The emoji picker (user, 2026-11-19), laid out like Apple's: a search field on top, the
/// emoji in pages that scroll sideways (recents first), and a bar of categories between ABC
/// and backspace. Holding an emoji with skin tones offers them; the one picked is
/// remembered (`EmojiHistory`). The keyboard controller shows it in place of the keys.
public final class EmojiPickerView: UIView {
    /// An emoji tapped: what to type, and the emoji it's a tone of (or itself).
    public var onSelect: ((_ typed: String, _ base: String) -> Void)?
    public var onBackspace: (() -> Void)?
    /// ABC: back to the letters.
    public var onLetters: (() -> Void)?
    /// The search field was tapped.
    public var onSearch: (() -> Void)?

    public var theme: KeyboardTheme {
        didSet { applyTheme() }
    }

    let catalog: EmojiCatalog
    let history: EmojiHistory
    /// The pages shown: recents (if any), then every category.
    private(set) var sections: [(category: EmojiCatalog.Category, emoji: [String])] = []

    let searchButton = UIButton(type: .custom)
    let titleLabel = UILabel()
    let grid: UICollectionView
    private let layout = UICollectionViewFlowLayout()
    private let bar = UIStackView()
    let lettersButton = UIButton(type: .custom)
    let backspaceButton = UIButton(type: .custom)
    private(set) var categoryButtons: [EmojiCatalog.Category: UIButton] = [:]
    private var repeatTimer: Timer?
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

        var search = UIButton.Configuration.plain()
        search.image = UIImage(systemName: "magnifyingglass")
        search.imagePadding = 6
        search.title = "Search Emoji"
        search.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        searchButton.configuration = search
        searchButton.contentHorizontalAlignment = .leading
        searchButton.layer.cornerRadius = 10
        searchButton.layer.cornerCurve = .continuous
        searchButton.accessibilityIdentifier = "emojiSearch"
        searchButton.addAction(UIAction { [weak self] _ in self?.onSearch?() }, for: .touchUpInside)
        addSubview(searchButton)

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(titleLabel)

        grid.backgroundColor = .clear
        grid.showsHorizontalScrollIndicator = false
        grid.dataSource = self
        grid.delegate = self
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        grid.accessibilityIdentifier = "emojiGrid"
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.35
        grid.addGestureRecognizer(hold)
        addSubview(grid)

        lettersButton.setTitle("ABC", for: .normal)
        lettersButton.titleLabel?.font = .systemFont(ofSize: 16)
        lettersButton.accessibilityIdentifier = "emojiLetters"
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        backspaceButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        backspaceButton.accessibilityLabel = "Delete"
        backspaceButton.accessibilityIdentifier = "emojiBackspace"
        backspaceButton.addAction(UIAction { [weak self] _ in self?.startBackspace() }, for: .touchDown)
        for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel] {
            backspaceButton.addAction(UIAction { [weak self] _ in self?.stopBackspace() }, for: event)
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
        applyTheme()
        reload()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Reads recents and remembered tones again, and goes to the first page.
    public func reload() {
        dismissTones()
        var pages: [(EmojiCatalog.Category, [String])] = []
        if !history.recents.isEmpty {
            pages.append((.recents, history.recents))
        }
        for category in EmojiCatalog.Category.allCases where category != .recents {
            let emoji = catalog.byCategory[category] ?? []
            pages.append((category, emoji.map { history.shown($0.character) }))
        }
        sections = pages
        categoryButtons[.recents]?.isEnabled = !history.recents.isEmpty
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

    /// Rows of emoji: five like Apple's in portrait, fewer when short.
    var rowCount: Int {
        grid.bounds.height < 150 ? 3 : 5
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 8
        searchButton.frame = CGRect(x: inset, y: 4, width: bounds.width - 2 * inset, height: Self.searchHeight - 4)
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

    private func applyTheme() {
        backgroundColor = theme.background
        searchButton.backgroundColor = theme.keyFill
        searchButton.configuration?.baseForegroundColor = theme.barText
        titleLabel.textColor = theme.barText
        lettersButton.setTitleColor(theme.keyText, for: .normal)
        backspaceButton.tintColor = theme.keyText
        updateCategoryButtons()
    }

    private func setCurrent(_ category: EmojiCatalog.Category?) {
        currentCategory = category
        titleLabel.text = category?.title.uppercased()
        updateCategoryButtons()
    }

    private func updateCategoryButtons() {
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

    // MARK: Backspace

    private func startBackspace() {
        onBackspace?()
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                    MainActor.assumeIsolated { self?.onBackspace?() }
                }
            }
        }
    }

    private func stopBackspace() {
        repeatTimer?.invalidate()
        repeatTimer = nil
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
        cell.show(shown, name: catalog.emoji(for: shown)?.name, side: layout.itemSize.width)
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

/// One emoji in the grid or the search results.
final class EmojiCell: UICollectionViewCell {
    static let id = "emoji"
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ emoji: String, name: String?, side: CGFloat) {
        label.text = emoji
        label.font = .systemFont(ofSize: max(16, side * 0.72))
        accessibilityLabel = name ?? emoji
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }
}

/// The skin tones of a held emoji: the emoji as is, then its tones in a row, or for two
/// people a 5 × 5 grid (row: the first person's tone, column: the second's). Pick by sliding
/// onto one and letting go, or by tapping one.
final class EmojiTonePopup: UIView {
    let rows: [[String]]
    var onChoose: ((String) -> Void)?
    private var cells: [(variant: String, label: UILabel)] = []
    private let theme: KeyboardTheme
    private let padding: CGFloat = 4
    private(set) var highlighted: String?

    init(rows: [[String]], base _: String, cellSide: CGFloat, theme: KeyboardTheme) {
        self.rows = rows
        self.theme = theme
        let columns = rows.map(\.count).max() ?? 1
        super.init(frame: CGRect(
            x: 0, y: 0, width: CGFloat(columns) * cellSide + 2 * padding,
            height: CGFloat(rows.count) * cellSide + 2 * padding
        ))
        accessibilityIdentifier = "emojiTones"
        backgroundColor = theme.keyFill
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = theme.keyText.withAlphaComponent(0.35).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 6
        for (row, variants) in rows.enumerated() {
            for (column, variant) in variants.enumerated() {
                let label = UILabel(frame: CGRect(
                    x: padding + CGFloat(column) * cellSide, y: padding + CGFloat(row) * cellSide,
                    width: cellSide, height: cellSide
                ))
                label.text = variant
                label.textAlignment = .center
                label.font = .systemFont(ofSize: cellSide * 0.7)
                label.layer.cornerRadius = 6
                label.clipsToBounds = true
                label.isAccessibilityElement = true
                label.accessibilityTraits = .button
                addSubview(label)
                cells.append((variant, label))
            }
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var variants: [String] {
        cells.map(\.variant)
    }

    func variant(at point: CGPoint) -> String? {
        cells.first { $0.label.frame.contains(point) }?.variant
    }

    func highlight(at point: CGPoint?) {
        highlighted = point.flatMap(variant(at:))
        for cell in cells {
            cell.label.backgroundColor = cell.variant == highlighted ? theme.swipeTrail.withAlphaComponent(0.5) : .clear
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let choice = variant(at: gesture.location(in: self)) {
            onChoose?(choice)
        }
    }
}
