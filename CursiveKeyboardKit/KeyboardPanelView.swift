import UIKit

/// The keyboard's own settings panel, opened from the top bar: things only the keyboard can
/// do, because their data lives in the keyboard's container (see `docs/privacy.md`).
/// The main page has private mode, a row opening the learned-words page, and swipe tuning
/// (status and delete; it's switched on in the app);
/// the learned-words page has a row per list (swipeable, not swipeable yet, suggested less),
/// each opening its own page (user, 2026-11-13: the lists grow long), and deletes them all.
public final class KeyboardPanelView: UIView, UITableViewDataSource, UITableViewDelegate {
    public var onAction: ((Action) -> Void)?

    private enum Section {
        case learning, wordsLink, swipeLearning // main page
        case wordLists, deleteAll, words // learned-words page (its list: swipeable words)
        case notYetSwipeable, demoted // one list per page
        case search // above each long list
        case sort // A–Z or by use, above the lists of learned words
        case typeAdded, addedWords // my added words: the type-out button, then the list
    }

    private enum Page {
        case main, words, waiting, demoted, added

        var parent: Page {
            switch self {
            case .main, .words: .main
            case .waiting, .demoted, .added: .words
            }
        }

        var title: String {
            switch self {
            case .main: "Cursive"
            case .words: "Learned words"
            case .waiting: "Not swipeable yet"
            case .demoted: "Suggested less"
            case .added: "My added words"
            }
        }
    }

    /// Rows at the top of the learned-words page opening the other lists, only those with words.
    private var wordListPages: [Page] {
        var pages: [Page] = []
        if !state.addedNotInPersonalDictionary.isEmpty { pages.append(.added) }
        if !state.notYetSwipeable.isEmpty { pages.append(.waiting) }
        if !state.demotedWords.isEmpty { pages.append(.demoted) }
        return pages
    }

    private var page = Page.main
    private var sections: [Section] {
        switch page {
        case .main: [.learning, .wordsLink, .swipeLearning]
        // The swipeable words are this page's own list (user, 2026-11-13), last: long lists
        // go at the bottom of a page, with every row and button above them.
        case .words: isSearching ? [.search, .words] : [.wordLists, .deleteAll, .sort, .search, .words]
        case .waiting: isSearching ? [.search, .notYetSwipeable] : [.sort, .search, .notYetSwipeable]
        case .demoted: [.search, .demoted]
        case .added: isSearching ? [.search, .addedWords] : [.typeAdded, .search, .addedWords]
        }
    }

    private func section(_ index: Int) -> Section? {
        sections.indices.contains(index) ? sections[index] : nil
    }

    public var theme: KeyboardTheme {
        didSet {
            guard theme != oldValue else { return }
            applyTheme()
            table.reloadData()
        }
    }

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let doneButton = UIButton(type: .system)
    private let hideKeyboardButton = UIButton(type: .system)
    /// Next to the hide button: switches the one-handed keyboard (user, 2026-11-13, moved here
    /// from the top bar to leave the suggestions their room). The keyboard sets its icon and
    /// action.
    public let oneHandedButton = UIButton(type: .system)
    /// The chevron and the page title together: the whole area goes back a level (user,
    /// 2026-11-13: less reaching than the chevron alone).
    private let backControl = UIControl()
    private let backChevron = UIImageView(image: UIImage(systemName: "chevron.left"))
    private let titleLabel = UILabel()
    private var state = State(
        privateMode: false, learningEnabled: true, learnedWords: [], swipeSampleCount: 0
    )
    /// Left hand: Done and the hide button on the left, the title on the right.
    public var isMirrored = false {
        didSet {
            guard isMirrored != oldValue else { return }
            NSLayoutConstraint.deactivate(isMirrored ? rightHandedHeader : leftHandedHeader)
            NSLayoutConstraint.activate(isMirrored ? leftHandedHeader : rightHandedHeader)
        }
    }

    private var rightHandedHeader: [NSLayoutConstraint] = []
    private var leftHandedHeader: [NSLayoutConstraint] = []

    /// Destructive rows need a second tap; this holds the row armed by the first.
    private var armed: IndexPath?
    /// Added words left out of the next type-out (tapped off on their page). Reset when the
    /// page opens.
    private var skippedAdded: Set<String> = []

    /// What's typed into the search above a list with the keyboard's own keys (user,
    /// 2026-11-13: the lists grow unwieldy), lowercase; nil while not searching. While
    /// searching, the keyboard is taller, the panel above its keys, and only the search and
    /// the list show.
    public private(set) var searchQuery: String?

    public var isSearching: Bool {
        searchQuery != nil
    }

    public func setSearchQuery(_ query: String?) {
        guard query?.lowercased() != searchQuery else { return }
        searchQuery = query?.lowercased()
        armed = nil
        table.reloadData()
    }

    private func matches(_ word: String) -> Bool {
        guard let query = searchQuery, !query.isEmpty else { return true }
        return word.lowercased().contains(query)
    }

    /// The learned-word lists by use (most first) rather than alphabetically, the default
    /// (user, 2026-11-13). The keyboard keeps the choice.
    public var sortsByUse = false {
        didSet {
            if sortsByUse != oldValue {
                table.reloadData()
            }
        }
    }

    private func sorted(_ words: [LearnedWord]) -> [LearnedWord] {
        sortsByUse
            ? words.sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
            : words.sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
    }

    private var learnedShown: [LearnedWord] {
        sorted(state.learnedWords.filter { matches($0.word) })
    }

    private var waitingShown: [LearnedWord] {
        sorted(state.notYetSwipeable.filter { matches($0.word) })
    }

    private var demotedShown: [String] {
        state.demotedWords.filter(matches)
    }

    private var addedShown: [String] {
        state.addedNotInPersonalDictionary.filter(matches)
    }

    private var includedAdded: [String] {
        state.addedNotInPersonalDictionary.filter { !skippedAdded.contains($0) }
    }

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        let title = titleLabel
        title.text = "Cursive"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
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
        doneButton.setTitle("Done", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        doneButton.accessibilityIdentifier = "panelDone"
        doneButton.addAction(UIAction { [weak self] _ in self?.onAction?(.close) }, for: .touchUpInside)
        // Puts the keyboard away (user, 2026-11-12; some apps give no other way). Next to Done
        // on the right (user, 2026-11-13: long page titles clipped it in the middle).
        hideKeyboardButton.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hideKeyboardButton.accessibilityLabel = "Hide keyboard"
        hideKeyboardButton.accessibilityIdentifier = "panelHideKeyboard"
        hideKeyboardButton.addAction(
            UIAction { [weak self] _ in self?.onAction?(.hideKeyboard) }, for: .touchUpInside
        )

        table.dataSource = self
        table.delegate = self
        applyTheme()
        table.accessibilityIdentifier = "keyboardPanel"
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 32
        table.sectionFooterHeight = UITableView.automaticDimension
        table.estimatedSectionFooterHeight = 44
        table.sectionHeaderTopPadding = 0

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

    private func applyTheme() {
        backgroundColor = theme.background
        titleLabel.textColor = theme.keyText
        backChevron.tintColor = theme.keyText
        doneButton.tintColor = theme.keyText
        hideKeyboardButton.tintColor = theme.keyText
        table.backgroundColor = theme.background
        table.separatorColor = theme.barText.withAlphaComponent(0.2)
    }

    public func show(_ newState: State) {
        state = newState
        armed = nil
        table.reloadData()
    }

    /// Back to the main page (when the panel opens).
    public func showMainPage() {
        showPage(.main)
    }

    private func showPage(_ newPage: Page) {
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
        backControl.accessibilityLabel = newPage == .main ? newPage.title : "Back to \(newPage.parent.title)"
        titleLabel.text = newPage.title
        table.reloadData()
        if table.numberOfSections > 0 {
            table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        }
    }

    // MARK: - Table

    public func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    public func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch self.section(section) {
        case .learning, .wordsLink: 1
        case .search, .sort: 1
        case .words: max(learnedShown.count, 1)
        case .wordLists: wordListPages.count
        case .notYetSwipeable: max(waitingShown.count, 1)
        case .deleteAll: state.hasLearnedData ? 1 : 0
        case .typeAdded: 1
        case .addedWords: max(addedShown.count, 1)
        case .demoted: max(demotedShown.count, 1)
        // Status, delete this layout's; and every layout's when another layout has some too.
        case .swipeLearning: state.otherLayoutsSwipeCount > 0 ? 3 : 2
        case nil: 0
        }
    }

    /// Custom header and footer views: the system ones are dark grey, unreadable on the
    /// keyboard's near-black background.
    public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        sectionLabel(
            self.tableView(tableView, titleForHeaderInSection: section),
            font: .systemFont(ofSize: 15, weight: .semibold)
        )
    }

    public func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        sectionLabel(self.tableView(tableView, titleForFooterInSection: section), font: .systemFont(ofSize: 13))
    }

    /// Hides the "delete all" and "type added" sections entirely while they're empty.
    public func tableView(_: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if isHiddenSection(section) {
            return .leastNonzeroMagnitude
        }
        // The search row sits close under what's above it; while searching, room is short.
        if self.section(section) == .search {
            return 4
        }
        return UITableView.automaticDimension
    }

    public func tableView(_: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        if isHiddenSection(section) {
            return .leastNonzeroMagnitude
        }
        // Sort and Search sit together just above the list.
        return self.section(section) == .sort ? 4 : UITableView.automaticDimension
    }

    private func isHiddenSection(_ section: Int) -> Bool {
        switch self.section(section) {
        case .deleteAll: !state.hasLearnedData
        case .wordLists: wordListPages.isEmpty
        default: false
        }
    }

    private func sectionLabel(_ text: String?, font: UIFont) -> UIView? {
        guard let text else { return nil }
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = theme.barText
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.layoutMarginsGuide.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.layoutMarginsGuide.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        return container
    }

    public func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch self.section(section) {
        case .learning: "Privacy"
        case .swipeLearning: state.layoutTitle == "QWERTY" ? "Swipe tuning" : "Swipe tuning (\(state.layoutTitle))"
        case .words: isSearching ? "Matches (\(learnedShown.count))" : "Swipeable (\(state.learnedWords.count))"
        case .wordsLink, .wordLists, .notYetSwipeable, .demoted, .deleteAll, .typeAdded, .addedWords, .search, .sort,
             nil: nil
        }
    }

    public func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        // While searching there's little room: no explanations.
        if isSearching {
            return nil
        }
        return switch self.section(section) {
        case .learning where state.privateModeIsAutomatic:
            "On by itself in this field (passwords, email, numbers and the like): nothing is learned or "
                + "logged and learned words aren't used. Your personal dictionary still works."
        case .learning:
            state.learningEnabled
                ? "Private mode pauses learning and stops using learned words until you turn it off (your personal "
                + "dictionary still works). "
                + "It turns on by itself in password, email, number and similar fields."
                : "Learn my words is off in the Cursive app."
        case .wordsLink:
            "Words and how often you use them, nothing else. Stays on this iPhone. Words you add on "
                + "purpose, or import from a file, are in the Cursive app's Personal dictionary."
        case .wordLists, .search, .sort: nil
        case .words:
            "Words learned from your typing, which you can now swipe. Swipe left to forget a word, or "
                + "long-press it in the suggestions bar."
        case .notYetSwipeable:
            "New words seen once, and likely typos (one letter off a common word) until they're used "
                + "4 times within a day. These don't change swiping. Swipe right to add one now."
        case .swipeLearning:
            "Kept swipes (each one's shape, the words offered and the one you kept) stay on this iPhone "
                + "and are never backed up."
        case .demoted:
            "Ranked lower: asked for, or turned down lately. Words you turn down only a little are "
                + "still swipeable and recover with use. Swipe left to restore one."
        case .typeAdded:
            "Types the ticked words into the text field, one per line: do it in the Cursive app's "
                + "Personal dictionary → Add words to keep them there. Tap a word to leave it out; swipe "
                + "left to forget it."
        case .addedWords: nil
        case .deleteAll, nil: nil
        }
    }

    public func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = theme.keyFill
        cell.textLabel?.textColor = theme.keyText
        cell.detailTextLabel?.textColor = theme.barText
        cell.selectionStyle = .none
        fill(cell, at: indexPath)
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if section(indexPath.section) == .wordsLink {
            showPage(.words)
            return
        }
        if section(indexPath.section) == .wordLists, indexPath.row < wordListPages.count {
            showPage(wordListPages[indexPath.row])
            return
        }
        if section(indexPath.section) == .search {
            onAction?(isSearching ? .endSearch : .beginSearch)
            return
        }
        if section(indexPath.section) == .typeAdded {
            if !includedAdded.isEmpty {
                onAction?(.typeAddedWords(includedAdded))
            }
            return
        }
        if section(indexPath.section) == .addedWords, indexPath.row < addedShown.count {
            let word = addedShown[indexPath.row]
            if skippedAdded.remove(word) == nil {
                skippedAdded.insert(word)
            }
            tableView.reloadData()
            return
        }
        guard let action = destructiveAction(at: indexPath) else { return }
        if armed == indexPath {
            armed = nil
            onAction?(action)
        } else {
            let previous = armed
            armed = indexPath
            tableView.reloadRows(at: [indexPath] + (previous.map { [$0] } ?? []), with: .none)
        }
    }

    public func tableView(
        _: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard section(indexPath.section) == .notYetSwipeable, indexPath.row < waitingShown.count else {
            return nil
        }
        let word = waitingShown[indexPath.row].word
        let add = UIContextualAction(style: .normal, title: "Add now") { [weak self] _, _, done in
            self?.onAction?(.addNow(word))
            done(true)
        }
        add.backgroundColor = theme.swipeTrail
        return UISwipeActionsConfiguration(actions: [add])
    }

    public func tableView(
        _: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let word: String
        switch section(indexPath.section) {
        case .words where indexPath.row < learnedShown.count:
            word = learnedShown[indexPath.row].word
        case .notYetSwipeable where indexPath.row < waitingShown.count:
            word = waitingShown[indexPath.row].word
        case .addedWords where indexPath.row < addedShown.count:
            word = addedShown[indexPath.row]
        case .demoted where indexPath.row < demotedShown.count:
            let demoted = demotedShown[indexPath.row]
            let restore = UIContextualAction(style: .normal, title: "Restore") { [weak self] _, _, done in
                self?.onAction?(.restore(demoted))
                done(true)
            }
            restore.backgroundColor = theme.swipeTrail
            return UISwipeActionsConfiguration(actions: [restore])
        default:
            return nil
        }
        let forget = UIContextualAction(style: .destructive, title: "Forget") { [weak self] _, _, done in
            self?.onAction?(.forget(word))
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [forget])
    }
}

private extension KeyboardPanelView {
    // MARK: - Cells

    func fill(_ cell: UITableViewCell, at indexPath: IndexPath) {
        switch section(indexPath.section) {
        case .learning:
            configureSwitch(
                cell, title: "Private mode", isOn: state.privateMode,
                enabled: state.learningEnabled && !state.privateModeIsAutomatic
            ) { [weak self] isOn in self?.onAction?(.setPrivateMode(isOn)) }
                .accessibilityIdentifier = "privateModeSwitch"
        case .wordsLink:
            cell.textLabel?.text = "Learned words"
            let waiting = state.notYetSwipeable.count
            cell.detailTextLabel?.text = "\(state.learnedWords.count)" + (waiting > 0 ? " · \(waiting) waiting" : "")
            configureLink(cell, identifier: "learnedWordsLink")
        case .wordLists:
            let listPage = wordListPages[indexPath.row]
            cell.textLabel?.text = listPage.title
            cell.detailTextLabel?.text = switch listPage {
            case .waiting: "\(state.notYetSwipeable.count)"
            case .demoted: "\(state.demotedWords.count)"
            case .added: "\(state.addedNotInPersonalDictionary.count)"
            default: ""
            }
            configureLink(cell, identifier: "wordList-\(listPage.title)")
        case .words:
            let shown = learnedShown
            if indexPath.row < shown.count {
                let entry = shown[indexPath.row]
                cell.textLabel?.text = entry.word
                cell.detailTextLabel?.text = entry.added ? "added · \(entry.count)" : "\(entry.count)"
            } else {
                cell.textLabel?.text = isSearching ? "No matches" : "Nothing learned yet"
                cell.textLabel?.textColor = theme.barText
            }
        case .typeAdded:
            configureTypeAdded(cell)
        case .demoted where indexPath.row < demotedShown.count:
            configurePlain(cell, text: demotedShown[indexPath.row])
        case .deleteAll:
            configureDestructive(cell, at: indexPath, title: "Delete all learned data", identifier: "deleteLearned")
        case .notYetSwipeable where indexPath.row < waitingShown.count:
            let entry = waitingShown[indexPath.row]
            configurePlain(cell, text: entry.word, detail: "\(entry.count)")
        case .addedWords where indexPath.row < addedShown.count:
            configureAddedWord(cell, word: addedShown[indexPath.row])
        case .demoted, .notYetSwipeable, .addedWords:
            configurePlain(cell, text: isSearching ? "No matches" : "None")
        case .search:
            configureSearch(cell)
        case .sort:
            configureSort(cell)
        case .swipeLearning:
            configureSwipeLearning(cell, at: indexPath)
        case nil:
            break
        }
    }

    /// Swipe tuning: what it has done (or that it's off), and delete.
    func configureSwipeLearning(_ cell: UITableViewCell, at indexPath: IndexPath) {
        if indexPath.row == 0 {
            configurePlain(cell, text: state.swipeTuningSummary)
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.font = .systemFont(ofSize: 15)
            cell.accessibilityIdentifier = "swipeTuningSummary"
        } else if indexPath.row == 1 {
            let noun = state.swipeSampleCount == 1 ? "swipe" : "swipes"
            let title = state.otherLayoutsSwipeCount > 0
                ? "Delete \(state.layoutTitle) swipe data (\(state.swipeSampleCount) \(noun))"
                : "Delete swipe data (\(state.swipeSampleCount) \(noun))"
            configureDestructive(
                cell, at: indexPath, title: title, identifier: "deleteSwipeData", enabled: state.swipeSampleCount > 0
            )
        } else {
            let total = state.swipeSampleCount + state.otherLayoutsSwipeCount
            configureDestructive(
                cell, at: indexPath, title: "Delete swipe data for all layouts (\(total))",
                identifier: "deleteSwipeDataAllLayouts"
            )
        }
    }

    func configureLink(_ cell: UITableViewCell, identifier: String) {
        cell.accessoryView = UIImageView(image: UIImage(systemName: "chevron.right"))
        cell.accessoryView?.tintColor = theme.barText
        cell.accessibilityIdentifier = identifier
        cell.selectionStyle = .default
    }

    func configurePlain(_ cell: UITableViewCell, text: String, detail: String? = nil) {
        cell.textLabel?.text = text
        cell.textLabel?.textColor = theme.barText
        cell.detailTextLabel?.text = detail
    }

    func configureTypeAdded(_ cell: UITableViewCell) {
        let count = includedAdded.count
        cell.textLabel?.text = count == 1 ? "Type 1 word" : "Type \(count) words"
        cell.textLabel?.textColor = count > 0 ? theme.swipeTrail : theme.barText.withAlphaComponent(0.4)
        cell.accessibilityIdentifier = "typeAddedWords"
        cell.selectionStyle = count > 0 ? .default : .none
    }

    /// Sort: A–Z or By use.
    func configureSort(_ cell: UITableViewCell) {
        cell.textLabel?.text = "Sort"
        cell.textLabel?.textColor = theme.keyText
        let control = UISegmentedControl(items: ["A–Z", "By use"])
        control.selectedSegmentIndex = sortsByUse ? 1 : 0
        control.selectedSegmentTintColor = theme.swipeTrail
        control.backgroundColor = theme.pressedFill
        control.setTitleTextAttributes([.foregroundColor: theme.keyText], for: .normal)
        control.accessibilityIdentifier = "panelSort"
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            sortsByUse = control.selectedSegmentIndex == 1
            onAction?(.setSortByUse(sortsByUse))
        }, for: .valueChanged)
        control.sizeToFit()
        cell.accessoryView = control
    }

    /// "Search", or while searching what's typed with a caret and a button to stop.
    func configureSearch(_ cell: UITableViewCell) {
        cell.imageView?.image = UIImage(systemName: "magnifyingglass")
        cell.imageView?.tintColor = theme.barText
        if let query = searchQuery {
            cell.textLabel?.text = query + "|"
            cell.textLabel?.textColor = theme.keyText
            if query.isEmpty {
                cell.textLabel?.text = "Type to search|"
                cell.textLabel?.textColor = theme.barText
            }
            let stop = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
            stop.tintColor = theme.barText
            cell.accessoryView = stop
            cell.accessibilityLabel = "Search: \(query)"
            cell.accessibilityHint = "Tap to stop searching."
        } else {
            cell.textLabel?.text = "Search"
            cell.textLabel?.textColor = theme.barText
            cell.accessibilityHint = "Type with the keyboard to find a word."
        }
        cell.accessibilityIdentifier = "panelSearch"
        cell.selectionStyle = .default
    }

    /// A tick for words that will be typed; a left-out word is dimmed.
    func configureAddedWord(_ cell: UITableViewCell, word: String) {
        let included = !skippedAdded.contains(word)
        cell.textLabel?.text = word
        cell.textLabel?.textColor = included ? theme.keyText : theme.barText.withAlphaComponent(0.5)
        let tick = UIImageView(image: UIImage(systemName: included ? "checkmark.circle.fill" : "circle"))
        tick.tintColor = included ? theme.swipeTrail : theme.barText
        cell.accessoryView = tick
        cell.accessibilityValue = included ? "Will be typed" : "Left out"
        cell.selectionStyle = .default
    }

    func destructiveAction(at indexPath: IndexPath) -> Action? {
        switch section(indexPath.section) {
        case .deleteAll where state.hasLearnedData:
            .deleteAllLearned
        case .swipeLearning where indexPath.row == 1 && state.swipeSampleCount > 0:
            .deleteSwipeData
        case .swipeLearning where indexPath.row == 2:
            .deleteSwipeDataAllLayouts
        default:
            nil
        }
    }

    @discardableResult
    func configureSwitch(
        _ cell: UITableViewCell, title: String, isOn: Bool, enabled: Bool, onChange: @escaping (Bool) -> Void
    ) -> UISwitch {
        cell.textLabel?.text = title
        cell.textLabel?.alpha = enabled ? 1 : 0.4
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.isEnabled = enabled
        toggle.onTintColor = theme.swipeTrail
        // A visible "off" track (the default is near-invisible on the dark background).
        toggle.backgroundColor = theme.pressedFill
        toggle.layer.cornerRadius = toggle.bounds.height / 2
        toggle.addAction(UIAction { _ in onChange(toggle.isOn) }, for: .valueChanged)
        cell.accessoryView = toggle
        return toggle
    }

    func configureDestructive(
        _ cell: UITableViewCell, at indexPath: IndexPath, title: String, identifier: String, enabled: Bool = true
    ) {
        let isArmed = armed == indexPath
        cell.textLabel?.text = isArmed ? "Tap again to confirm" : title
        cell.textLabel?.textColor = enabled ? UIColor.systemRed : theme.barText.withAlphaComponent(0.4)
        cell.textLabel?.font = .systemFont(ofSize: 17, weight: isArmed ? .semibold : .regular)
        cell.accessibilityIdentifier = identifier
        cell.selectionStyle = enabled ? .default : .none
    }
}
