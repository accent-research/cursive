import UIKit

/// The keyboard's own settings panel, opened from the top bar: things only the keyboard can
/// do, because their data lives in the keyboard's container (see `docs/privacy.md`).
/// The main page has private mode and a row opening the learned-words page;
/// the learned-words page has a row per list (swipeable, not swipeable yet, suggested less),
/// each opening its own page (user, 2026-11-13: the lists grow long), and deletes them all.
public final class KeyboardPanelView: UIView, UITableViewDataSource, UITableViewDelegate {
    public var onAction: ((Action) -> Void)?

    enum Section {
        case learning, wordsLink // main page
        case wordLists, deleteAll, words // learned-words page (its list: swipeable words)
        case notYetSwipeable, demoted // one list per page
        case search // above each long list
        case sort // A–Z or by use, above the lists of learned words
        case typeAdded, addedWords // my added words: the type-out button, then the list
    }

    /// Rows at the top of the learned-words page opening the other lists, only those with words.
    var wordListPages: [Page] {
        var pages: [Page] = []
        if !state.addedNotInPersonalDictionary.isEmpty {
            pages.append(.added)
        }
        if !state.notYetSwipeable.isEmpty {
            pages.append(.waiting)
        }
        if !state.demotedWords.isEmpty {
            pages.append(.demoted)
        }
        return pages
    }

    var page = Page.main
    var sections: [Section] {
        switch page {
        case .main:
            state.wordListsLocked ? [.learning, .wordsLink, .deleteAll] : [.learning, .wordsLink]
        // The swipeable words are this page's own list (user, 2026-11-13), last: long lists
        // go at the bottom of a page, with every row and button above them.
        case .words: isSearching ? [.search, .words] : [.wordLists, .deleteAll, .sort, .search, .words]
        case .waiting: isSearching ? [.search, .notYetSwipeable] : [.sort, .search, .notYetSwipeable]
        case .demoted: [.search, .demoted]
        case .added: isSearching ? [.search, .addedWords] : [.typeAdded, .search, .addedWords]
        }
    }

    func section(_ index: Int) -> Section? {
        sections.indices.contains(index) ? sections[index] : nil
    }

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
        didSet {
            guard theme != oldValue else { return }
            applyTheme()
            table.reloadData()
        }
    }

    public var showsButtonShapes = false {
        didSet {
            guard showsButtonShapes != oldValue else { return }
            applyButtonShapes()
        }
    }

    let table = UITableView(frame: .zero, style: .insetGrouped)
    let doneButton = UIButton(type: .system)
    let hideKeyboardButton = UIButton(type: .system)
    /// Next to the hide button: switches the one-handed keyboard (user, 2026-11-13, moved here
    /// from the top bar to leave the suggestions their room). The keyboard sets its icon and
    /// action.
    public let oneHandedButton = UIButton(type: .system)
    /// Off where the keys have their own hide-keyboard key (the iPad).
    public var showsHideKeyboardButton = true {
        didSet { hideKeyboardButton.isHidden = !showsHideKeyboardButton }
    }

    /// The chevron and the page title together: the whole area goes back a level (user,
    /// 2026-11-13: less reaching than the chevron alone).
    let backControl = UIControl()
    let backChevron = UIImageView(image: UIImage(systemName: "chevron.left"))
    let titleLabel = UILabel()
    var state = State(
        privateMode: false, learningEnabled: true, learnedWords: []
    )
    /// Left hand: Done and the hide button on the left, the title on the right.
    public var isMirrored = false {
        didSet {
            guard isMirrored != oldValue else { return }
            NSLayoutConstraint.deactivate(isMirrored ? rightHandedHeader : leftHandedHeader)
            NSLayoutConstraint.activate(isMirrored ? leftHandedHeader : rightHandedHeader)
        }
    }

    var rightHandedHeader: [NSLayoutConstraint] = []
    var leftHandedHeader: [NSLayoutConstraint] = []

    /// Destructive rows need a second tap; this holds the row armed by the first.
    var armed: IndexPath?
    /// Added words left out of the next type-out (tapped off on their page). Reset when the
    /// page opens.
    var skippedAdded: Set<String> = []

    /// What's typed into the search above a list with the keyboard's own keys (user,
    /// 2026-11-13: the lists grow unwieldy), lowercase; nil while not searching. While
    /// searching, the keyboard is taller, the panel above its keys, and only the search and
    /// the list show.
    public internal(set) var searchQuery: String?

    /// The learned-word lists by use (most first) rather than alphabetically, the default
    /// (user, 2026-11-13). The keyboard keeps the choice.
    public var sortsByUse = false {
        didSet {
            if sortsByUse != oldValue {
                table.reloadData()
            }
        }
    }

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        let header = setUpHeader()
        setUpButtons()
        setUpTable()
        layOut(header: header)
    }

    /// The title with the back chevron, on a control that goes up a page.
    private func setUpHeader() -> UIStackView {
        let title = titleLabel
        title.text = "Cursive"
        title.font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 22)
        title.adjustsFontForContentSizeCategory = true
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        backChevron.contentMode = .center
        backChevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        backChevron.isHidden = true
        let header = UIStackView(arrangedSubviews: [backChevron, title])
        header.spacing = 6
        header.alignment = .center
        header.isUserInteractionEnabled = false
        header.translatesAutoresizingMaskIntoConstraints = false
        backControl.addSubview(header)
        backControl.isEnabled = false
        backControl.isAccessibilityElement = true
        backControl.accessibilityTraits = .button
        backControl.accessibilityLabel = "Cursive"
        backControl.accessibilityIdentifier = "panelBack"
        backControl.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                showPage(page.parent)
            }, for: .touchUpInside
        )
        return header
    }

    /// Done, Hide keyboard.
    private func setUpButtons() {
        doneButton.titleLabel?.font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 22)
        doneButton.titleLabel?.adjustsFontForContentSizeCategory = true
        doneButton.accessibilityIdentifier = "panelDone"
        doneButton.addAction(UIAction { [weak self] _ in self?.onAction?(.close) }, for: .touchUpInside)
        // Puts the keyboard away (user, 2026-11-12; some apps give no other way). Next to Done
        // on the right (user, 2026-11-13: long page titles clipped it in the middle).
        hideKeyboardButton.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hideKeyboardButton.accessibilityIdentifier = "panelHideKeyboard"
        hideKeyboardButton.addAction(
            UIAction { [weak self] _ in self?.onAction?(.hideKeyboard) }, for: .touchUpInside
        )
        applyLocalizedChrome()
    }

    private func applyLocalizedChrome() {
        applyButtonShapes()
        let doneTitle = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
        let closeTitle = String(localized: "Close", bundle: KeyboardKitStrings.bundle)
        doneButton.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([
            doneTitle, closeTitle, "Done", "Close",
        ])
        let hideTitle = String(localized: "Hide keyboard", bundle: KeyboardKitStrings.bundle)
        let dismissTitle = String(localized: "Dismiss keyboard", bundle: KeyboardKitStrings.bundle)
        hideKeyboardButton.accessibilityLabel = hideTitle
        hideKeyboardButton.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([
            hideTitle, dismissTitle, "Hide keyboard", "Dismiss keyboard",
        ])
        titleLabel.text = page.title
        backControl.accessibilityLabel = page == .main
            ? page.title
            : String(localized: "Back to \(page.parent.title)", bundle: KeyboardKitStrings.bundle)
    }

    private func setUpTable() {
        table.dataSource = self
        table.delegate = self
        applyTheme()
        table.accessibilityIdentifier = "keyboardPanel"
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 32
        table.sectionFooterHeight = UITableView.automaticDimension
        table.estimatedSectionFooterHeight = 44
        table.sectionHeaderTopPadding = 0
    }

    /// The header row (mirrored for the left hand) above the table.
    private func layOut(header: UIStackView) {
        oneHandedButton.accessibilityIdentifier = "oneHandedButton"
        for view in [backControl, doneButton, hideKeyboardButton, oneHandedButton, table] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        rightHandedHeader = [
            backControl.leadingAnchor.constraint(equalTo: leadingAnchor),
            backControl.trailingAnchor.constraint(lessThanOrEqualTo: oneHandedButton.leadingAnchor, constant: -8),
            oneHandedButton.trailingAnchor.constraint(equalTo: hideKeyboardButton.leadingAnchor, constant: -4),
            header.leadingAnchor.constraint(equalTo: backControl.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: backControl.trailingAnchor, constant: -8),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            hideKeyboardButton.trailingAnchor.constraint(equalTo: doneButton.leadingAnchor, constant: -8),
        ]
        leftHandedHeader = [
            doneButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            hideKeyboardButton.leadingAnchor.constraint(equalTo: doneButton.trailingAnchor, constant: 8),
            oneHandedButton.leadingAnchor.constraint(equalTo: hideKeyboardButton.trailingAnchor, constant: 4),
            backControl.leadingAnchor.constraint(greaterThanOrEqualTo: oneHandedButton.trailingAnchor, constant: 8),
            backControl.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.leadingAnchor.constraint(equalTo: backControl.leadingAnchor, constant: 8),
            header.trailingAnchor.constraint(equalTo: backControl.trailingAnchor, constant: -16),
        ]
        NSLayoutConstraint.activate(rightHandedHeader + [
            backControl.topAnchor.constraint(equalTo: topAnchor),
            backControl.heightAnchor.constraint(equalToConstant: 44),
            header.centerYAnchor.constraint(equalTo: backControl.centerYAnchor),
            backChevron.widthAnchor.constraint(equalToConstant: 14),
            doneButton.centerYAnchor.constraint(equalTo: backControl.centerYAnchor),
            hideKeyboardButton.centerYAnchor.constraint(equalTo: backControl.centerYAnchor),
            hideKeyboardButton.widthAnchor.constraint(equalToConstant: 44),
            hideKeyboardButton.heightAnchor.constraint(equalToConstant: 44),
            oneHandedButton.centerYAnchor.constraint(equalTo: backControl.centerYAnchor),
            oneHandedButton.widthAnchor.constraint(equalToConstant: 44),
            oneHandedButton.heightAnchor.constraint(equalToConstant: 44),
            table.topAnchor.constraint(equalTo: backControl.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func show(_ newState: State) {
        state = newState
        armed = nil
        if newState.wordListsLocked && page != .main {
            showPage(.main)
            return
        }
        applyLocalizedChrome()
        table.reloadData()
    }

    /// Back to the main page (when the panel opens).
    public func showMainPage() {
        showPage(.main)
    }

    func showPage(_ newPage: Page) {
        if isSearching {
            searchQuery = nil
            onAction?(.endSearch)
        }
        page = newPage
        armed = nil
        if newPage == .added {
            skippedAdded = []
        }
        backChevron.isHidden = newPage == .main
        backControl.isEnabled = newPage != .main
        applyLocalizedChrome()
        table.reloadData()
        if table.numberOfSections > 0 {
            table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        }
    }
}

extension KeyboardPanelView {
    enum Page {
        case main, words, waiting, demoted, added

        var parent: Page {
            switch self {
            case .main, .words: .main
            case .waiting, .demoted, .added: .words
            }
        }

        var identifier: String {
            switch self {
            case .main: "Cursive"
            case .words: "Learned words"
            case .waiting: "Not swipeable yet"
            case .demoted: "Suggested less"
            case .added: "My added words"
            }
        }

        var title: String {
            switch self {
            case .main: "Cursive"
            case .words: String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
            case .waiting: String(localized: "Not swipeable yet", bundle: KeyboardKitStrings.bundle)
            case .demoted: String(localized: "Suggested less", bundle: KeyboardKitStrings.bundle)
            case .added: String(localized: "My added words", bundle: KeyboardKitStrings.bundle)
            }
        }
    }

    func applyTheme() {
        backgroundColor = theme.surface
        titleLabel.textColor = theme.keyText
        backChevron.tintColor = theme.keyText
        doneButton.tintColor = theme.keyText
        hideKeyboardButton.tintColor = theme.keyText
        oneHandedButton.tintColor = theme.keyText
        table.backgroundColor = theme.surface
        table.separatorColor = theme.barText.withAlphaComponent(0.2)
        applyButtonShapes()
    }

    func applyButtonShapes() {
        let font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 22)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme.keyText]
        if showsButtonShapes {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        let doneTitle = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
        doneButton.setAttributedTitle(NSAttributedString(string: doneTitle, attributes: attributes), for: .normal)
        KeyAccessibility.applyIconButtonShape(to: hideKeyboardButton, enabled: showsButtonShapes, theme: theme)
        KeyAccessibility.applyIconButtonShape(to: oneHandedButton, enabled: showsButtonShapes, theme: theme)
    }
}
