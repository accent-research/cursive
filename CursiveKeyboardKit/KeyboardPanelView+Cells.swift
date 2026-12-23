import UIKit

extension KeyboardPanelView {
    // MARK: - Cells

    func fill(_ cell: UITableViewCell, at indexPath: IndexPath) {
        switch section(indexPath.section) {
        case .language:
            configureLanguageDropdown(cell)
        case .learning:
            configureSwitch(
                cell,
                title: String(localized: "Private mode", bundle: KeyboardKitStrings.bundle),
                isOn: state.privateMode,
                enabled: state.learningEnabled && !state.privateModeIsAutomatic
            ) { [weak self] isOn in self?.onAction?(.setPrivateMode(isOn)) }
                .accessibilityIdentifier = "privateModeSwitch"
        case .wordsLink:
            configureWordsLinkCell(cell)
        case .wordLists:
            configureWordListLink(cell, page: wordListPages[indexPath.row])
        case .words:
            configureLearnedWord(cell, row: indexPath.row)
        case .typeAdded:
            configureTypeAdded(cell)
        case .demoted where indexPath.row < demotedShown.count:
            configurePlain(cell, text: demotedShown[indexPath.row])
        case .deleteAll:
            configureDestructive(
                cell,
                at: indexPath,
                title: String(localized: "Delete all learned data", bundle: KeyboardKitStrings.bundle),
                identifier: "deleteLearned"
            )
        case .notYetSwipeable where indexPath.row < waitingShown.count:
            let entry = waitingShown[indexPath.row]
            configurePlain(cell, text: entry.word, detail: "\(entry.count)")
        case .addedWords where indexPath.row < addedShown.count:
            configureAddedWord(cell, word: addedShown[indexPath.row])
        case .demoted, .notYetSwipeable, .addedWords:
            let emptyText = isSearching
                ? String(localized: "No matches", bundle: KeyboardKitStrings.bundle)
                : String(localized: "None", bundle: KeyboardKitStrings.bundle)
            configurePlain(cell, text: emptyText)
        case .search:
            configureSearch(cell)
        case .sort:
            configureSort(cell)
        case nil:
            break
        }
    }

    private func configureWordsLinkCell(_ cell: UITableViewCell) {
        cell.textLabel?.text = String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
        let waiting = state.notYetSwipeable.count
        let countText = "\(state.learnedWords.count)"
        if waiting > 0 {
            cell.detailTextLabel?.text = String(
                localized: "\(countText) · \(waiting) waiting",
                bundle: KeyboardKitStrings.bundle
            )
        } else {
            cell.detailTextLabel?.text = countText
        }
        configureLink(cell, identifier: "learnedWordsLink")
    }

    private func configureLanguageDropdown(_ cell: UITableViewCell) {
        let languageLabel = String(localized: "Language", bundle: KeyboardKitStrings.bundle)
        cell.textLabel?.text = languageLabel
        cell.textLabel?.textColor = theme.keyText
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.title = state.activeLanguage.title
        config.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 4)
        config.baseForegroundColor = theme.swipeTrail
        button.configuration = config
        button.showsMenuAsPrimaryAction = true
        button.changesSelectionAsPrimaryAction = false
        button.accessibilityIdentifier = "languageDropdown"
        button.accessibilityLabel = languageLabel
        button.accessibilityValue = state.activeLanguage.title
        let actions = state.availableLanguages.map { lang in
            UIAction(
                title: lang.title,
                subtitle: lang.nativeTitle != lang.title ? lang.nativeTitle : nil,
                state: lang == state.activeLanguage ? .on : .off
            ) { [weak self] _ in
                self?.onAction?(.selectLanguage(lang))
            }
        }
        button.menu = UIMenu(children: actions)
        button.sizeToFit()
        cell.accessoryView = button
    }

    private func configureWordListLink(_ cell: UITableViewCell, page: Page) {
        cell.textLabel?.text = page.title
        cell.detailTextLabel?.text = switch page {
        case .waiting: "\(state.notYetSwipeable.count)"
        case .demoted: "\(state.demotedWords.count)"
        case .added: "\(state.addedNotInPersonalDictionary.count)"
        default: ""
        }
        configureLink(cell, identifier: "wordList-\(page.identifier)")
    }

    private func configureLearnedWord(_ cell: UITableViewCell, row: Int) {
        let shown = learnedShown
        if row < shown.count {
            let entry = shown[row]
            cell.textLabel?.text = entry.word
            cell.detailTextLabel?.text = entry.added
                ? String(localized: "added · \(entry.count)", bundle: KeyboardKitStrings.bundle)
                : "\(entry.count)"
        } else {
            cell.textLabel?.text = isSearching
                ? String(localized: "No matches", bundle: KeyboardKitStrings.bundle)
                : String(localized: "Nothing learned yet", bundle: KeyboardKitStrings.bundle)
            cell.textLabel?.textColor = theme.barText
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
        cell.textLabel?.text = count == 1
            ? String(localized: "Type 1 word", bundle: KeyboardKitStrings.bundle)
            : String(localized: "Type \(count) words", bundle: KeyboardKitStrings.bundle)
        cell.textLabel?.textColor = count > 0 ? theme.swipeTrail : theme.barText.withAlphaComponent(0.4)
        cell.accessibilityTraits = count > 0 ? .button : [.button, .notEnabled]
        cell.accessibilityIdentifier = "typeAddedWords"
        cell.selectionStyle = count > 0 ? .default : .none
    }

    /// Sort: A–Z or By use.
    func configureSort(_ cell: UITableViewCell) {
        cell.textLabel?.text = String(localized: "Sort", bundle: KeyboardKitStrings.bundle)
        cell.textLabel?.textColor = theme.keyText
        let control = UISegmentedControl(items: [
            String(localized: "A–Z", bundle: KeyboardKitStrings.bundle),
            String(localized: "By use", bundle: KeyboardKitStrings.bundle),
        ])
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
                cell.textLabel?.text = String(localized: "Type to search|", bundle: KeyboardKitStrings.bundle)
                cell.textLabel?.textColor = theme.barText
            }
            let stop = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
            stop.tintColor = theme.barText
            cell.accessoryView = stop
            cell.accessibilityLabel = String(localized: "Search: \(query)", bundle: KeyboardKitStrings.bundle)
            cell.accessibilityHint = String(localized: "Tap to stop searching.", bundle: KeyboardKitStrings.bundle)
        } else {
            cell.textLabel?.text = String(localized: "Search", bundle: KeyboardKitStrings.bundle)
            cell.textLabel?.textColor = theme.barText
            cell.accessibilityHint = String(
                localized: "Type with the keyboard to find a word.",
                bundle: KeyboardKitStrings.bundle
            )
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
        cell.accessibilityValue = included
            ? String(localized: "Will be typed", bundle: KeyboardKitStrings.bundle)
            : String(localized: "Left out", bundle: KeyboardKitStrings.bundle)
        cell.selectionStyle = .default
    }

    func destructiveAction(at indexPath: IndexPath) -> Action? {
        switch section(indexPath.section) {
        case .deleteAll where state.hasLearnedData:
            .deleteAllLearned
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
        cell.textLabel?.text = isArmed
            ? String(localized: "Tap again to confirm", bundle: KeyboardKitStrings.bundle)
            : title
        cell.textLabel?.textColor = enabled ? UIColor.systemRed : theme.barText.withAlphaComponent(0.4)
        let destructiveFont = UIFont.systemFont(ofSize: 17, weight: isArmed ? .semibold : .regular)
        cell.textLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: destructiveFont, maximumPointSize: 23)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        cell.accessibilityIdentifier = identifier
        cell.selectionStyle = enabled ? .default : .none
    }
}
