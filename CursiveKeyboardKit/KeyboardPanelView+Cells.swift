import UIKit

extension KeyboardPanelView {
    // MARK: - Cells

    func fill(_ cell: UITableViewCell, at indexPath: IndexPath) {
        switch section(indexPath.section) {
        case .language:
            configureLanguageDropdown(cell)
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
            configureWordListLink(cell, page: wordListPages[indexPath.row])
        case .words:
            configureLearnedWord(cell, row: indexPath.row)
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
        case nil:
            break
        }
    }

    private func configureLanguageDropdown(_ cell: UITableViewCell) {
        cell.textLabel?.text = "Language"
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
        button.accessibilityLabel = "Language"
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
        configureLink(cell, identifier: "wordList-\(page.title)")
    }

    private func configureLearnedWord(_ cell: UITableViewCell, row: Int) {
        let shown = learnedShown
        if row < shown.count {
            let entry = shown[row]
            cell.textLabel?.text = entry.word
            cell.detailTextLabel?.text = entry.added ? "added · \(entry.count)" : "\(entry.count)"
        } else {
            cell.textLabel?.text = isSearching ? "No matches" : "Nothing learned yet"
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
        cell.textLabel?.text = count == 1 ? "Type 1 word" : "Type \(count) words"
        cell.textLabel?.textColor = count > 0 ? theme.swipeTrail : theme.barText.withAlphaComponent(0.4)
        cell.accessibilityTraits = count > 0 ? .button : [.button, .notEnabled]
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
        let destructiveFont = UIFont.systemFont(ofSize: 17, weight: isArmed ? .semibold : .regular)
        cell.textLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: destructiveFont, maximumPointSize: 23)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        cell.accessibilityIdentifier = identifier
        cell.selectionStyle = enabled ? .default : .none
    }
}
