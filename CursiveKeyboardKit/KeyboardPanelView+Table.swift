import UIKit

public extension KeyboardPanelView {
    // MARK: - Table

    func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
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
        case nil: 0
        }
    }

    /// Custom header and footer views: the system ones are dark grey, unreadable on the
    /// keyboard's near-black background.
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        sectionLabel(
            self.tableView(tableView, titleForHeaderInSection: section),
            font: .systemFont(ofSize: 15, weight: .semibold),
            style: .subheadline,
            maximumSize: 21
        )
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        sectionLabel(
            self.tableView(tableView, titleForFooterInSection: section),
            font: .systemFont(ofSize: 13),
            style: .footnote,
            maximumSize: 18
        )
    }

    /// Hides the "delete all" and "type added" sections entirely while they're empty.
    func tableView(_: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if isHiddenSection(section) {
            return .leastNonzeroMagnitude
        }
        // The search row sits close under what's above it; while searching, room is short.
        if self.section(section) == .search {
            return 4
        }
        return UITableView.automaticDimension
    }

    func tableView(_: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        if isHiddenSection(section) {
            return .leastNonzeroMagnitude
        }
        // Sort and Search sit together just above the list.
        return self.section(section) == .sort ? 4 : UITableView.automaticDimension
    }

    internal func isHiddenSection(_ section: Int) -> Bool {
        switch self.section(section) {
        case .deleteAll: !state.hasLearnedData
        case .wordLists: wordListPages.isEmpty
        default: false
        }
    }

    internal func sectionLabel(
        _ text: String?, font: UIFont, style: UIFont.TextStyle = .subheadline, maximumSize: CGFloat = 21
    ) -> UIView? {
        guard let text else { return nil }
        let label = UILabel()
        label.text = text
        label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: maximumSize)
        label.adjustsFontForContentSizeCategory = true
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

    func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch self.section(section) {
        case .learning: return String(localized: "Privacy", bundle: KeyboardKitStrings.bundle)
        case .words:
            if isSearching {
                return String(localized: "Matches (\(learnedShown.count))", bundle: KeyboardKitStrings.bundle)
            }
            return String(localized: "Swipeable (\(state.learnedWords.count))", bundle: KeyboardKitStrings.bundle)
        case .wordsLink, .wordLists, .notYetSwipeable, .demoted, .deleteAll, .typeAdded, .addedWords,
             .search, .sort, nil: return nil
        }
    }

    func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        // While searching there's little room: no explanations.
        if isSearching {
            return nil
        }
        switch self.section(section) {
        case .learning where state.privateModeIsAutomatic:
            return String(localized: """
                On by itself in this field (passwords, email, numbers and the like): nothing is learned or \
                logged and learned words aren't used. Your personal dictionary still works.
                """, bundle: KeyboardKitStrings.bundle)
        case .learning:
            if state.learningEnabled {
                return String(localized: """
                    Private mode pauses learning and stops using learned words until you turn it off (your personal \
                    dictionary still works). It turns on by itself in password, email, number and similar fields.
                    """, bundle: KeyboardKitStrings.bundle)
            }
            return String(localized: "Learn my words is off in the Cursive app.", bundle: KeyboardKitStrings.bundle)
        case .wordsLink:
            return wordsLinkFooter()
        case .wordLists, .search, .sort: return nil
        case .words:
            return String(localized: """
                Words learned from your typing, which you can now swipe. Swipe left to forget a word, or \
                long-press it in the suggestions bar.
                """, bundle: KeyboardKitStrings.bundle)
        case .notYetSwipeable:
            return String(localized: """
                New words seen once, and likely typos (one letter off a common word) until they're used \
                4 times within a day. These don't change swiping. Swipe right to add one now.
                """, bundle: KeyboardKitStrings.bundle)
        case .demoted:
            return String(localized: """
                Ranked lower: asked for, or turned down lately. Words you turn down only a little are \
                still swipeable and recover with use. Swipe left to restore one.
                """, bundle: KeyboardKitStrings.bundle)
        case .typeAdded:
            return String(localized: """
                Types the ticked words into the text field, one per line: do it in the Cursive app's \
                Personal dictionary → Add words to keep them there. Tap a word to leave it out; swipe \
                left to forget it.
                """, bundle: KeyboardKitStrings.bundle)
        case .addedWords: return nil
        case .deleteAll, nil: return nil
        }
    }

    private func wordsLinkFooter() -> String {
        if let notice = state.wordListsLockNotice {
            return notice
        }
        if state.wordListsLocked {
            return String(
                localized: """
                    Authenticate to view, search, or edit learned words. Swiping and predictions \
                    still use them unless Private mode is on.
                    """,
                bundle: KeyboardKitStrings.bundle
            )
        }
        return String(localized: """
            Words and how often you use them, nothing else. Stays on this \(UIDevice.current.model). Words you \
            add on purpose, or import from a file, are in the Cursive app's Personal dictionary.
            """, bundle: KeyboardKitStrings.bundle)
    }

    func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = theme.keyFill
        cell.textLabel?.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .systemFont(ofSize: 17), maximumPointSize: 23)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = theme.keyText
        cell.detailTextLabel?.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15), maximumPointSize: 20)
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = theme.barText
        cell.selectionStyle = .none
        fill(cell, at: indexPath)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if section(indexPath.section) == .wordsLink {
            if state.wordListsLocked {
                onAction?(.unlockWordLists)
            } else {
                showPage(.words)
            }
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

    func tableView(
        _: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard section(indexPath.section) == .notYetSwipeable, indexPath.row < waitingShown.count else {
            return nil
        }
        let word = waitingShown[indexPath.row].word
        let add = UIContextualAction(
            style: .normal,
            title: String(localized: "Add now", bundle: KeyboardKitStrings.bundle)
        ) { [weak self] _, _, done in
            self?.onAction?(.addNow(word))
            done(true)
        }
        add.backgroundColor = theme.swipeTrail
        return UISwipeActionsConfiguration(actions: [add])
    }

    func tableView(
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
            let restore = UIContextualAction(
                style: .normal,
                title: String(localized: "Restore", bundle: KeyboardKitStrings.bundle)
            ) { [weak self] _, _, done in
                self?.onAction?(.restore(demoted))
                done(true)
            }
            restore.backgroundColor = theme.swipeTrail
            return UISwipeActionsConfiguration(actions: [restore])
        default:
            return nil
        }
        let forget = UIContextualAction(
            style: .destructive,
            title: String(localized: "Forget", bundle: KeyboardKitStrings.bundle)
        ) { [weak self] _, _, done in
            self?.onAction?(.forget(word))
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [forget])
    }
}
