import UIKit

/// The keyboard's own settings panel, opened from the top bar: things only the keyboard can
/// do, because their data lives in the keyboard's container (see `docs/privacy.md`).
/// Private mode, learned words (view, forget, delete all), words not swipeable yet, and the
/// swipe log.
public final class KeyboardPanelView: UIView, UITableViewDataSource, UITableViewDelegate {
    public var onAction: ((Action) -> Void)?

    private enum Section: Int, CaseIterable {
        case learning, words, notYetSwipeable, swipeLog
    }

    private let theme: KeyboardTheme
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let doneButton = UIButton(type: .system)
    private var state = State(
        privateMode: false, learningEnabled: true, learnedWords: [], swipeLogEnabled: false, swipeLogEntries: 0
    )
    /// Destructive rows need a second tap; this holds the row armed by the first.
    private var armed: IndexPath?

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = theme.background

        let title = UILabel()
        title.text = "Cursive"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = theme.keyText
        doneButton.setTitle("Done", for: .normal)
        doneButton.tintColor = theme.keyText
        doneButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        doneButton.accessibilityIdentifier = "panelDone"
        doneButton.addAction(UIAction { [weak self] _ in self?.onAction?(.close) }, for: .touchUpInside)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = theme.background
        table.separatorColor = theme.barText.withAlphaComponent(0.2)
        table.accessibilityIdentifier = "keyboardPanel"
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 32
        table.sectionFooterHeight = UITableView.automaticDimension
        table.estimatedSectionFooterHeight = 44

        for view in [title, doneButton, table] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.topAnchor.constraint(equalTo: topAnchor),
            title.heightAnchor.constraint(equalToConstant: 40),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            doneButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            table.topAnchor.constraint(equalTo: title.bottomAnchor),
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
        table.reloadData()
    }

    // MARK: - Table

    public func numberOfSections(in _: UITableView) -> Int {
        Section.allCases.count
    }

    public func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .learning: 1
        case .words: max(state.learnedWords.count, 1) + (state.hasLearnedData ? 1 : 0)
        case .notYetSwipeable: state.notYetSwipeable.count
        case .swipeLog: 2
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

    /// Hides the "not swipeable yet" section entirely while it's empty.
    public func tableView(_: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        isHiddenSection(section) ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    public func tableView(_: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        isHiddenSection(section) ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    private func isHiddenSection(_ section: Int) -> Bool {
        Section(rawValue: section) == .notYetSwipeable && state.notYetSwipeable.isEmpty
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
        switch Section(rawValue: section) {
        case .learning: "Learning"
        case .words: "Learned words (\(state.learnedWords.count))"
        case .notYetSwipeable:
            state.notYetSwipeable.isEmpty ? nil : "Not swipeable yet (\(state.notYetSwipeable.count))"
        case .swipeLog: "Swipe log"
        case nil: nil
        }
    }

    public func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .learning:
            state.learningEnabled
                ? "Private mode pauses learning and uses only the built-in dictionary until you turn it off. "
                + "It turns on by itself in password, email, number and similar fields."
                : "Learning is off in the Cursive app."
        case .words:
            "Words and how often you use them, nothing else. Stays on this iPhone. Swipe left to forget one, "
                + "or long-press it in the suggestions bar."
        case .notYetSwipeable:
            state.notYetSwipeable.isEmpty ? nil
                : "New words seen once, and likely typos (one letter off a common word) until they're used "
                + "4 times within a day. These don't change swiping."
        case .swipeLog:
            "Off by default. Records swipe shapes and the words offered, to test the keyboard. "
                + "Stays on this iPhone and is never backed up."
        case nil: nil
        }
    }

    public func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = theme.keyFill
        cell.textLabel?.textColor = theme.keyText
        cell.detailTextLabel?.textColor = theme.barText
        cell.selectionStyle = .none
        switch Section(rawValue: indexPath.section) {
        case .learning:
            configureSwitch(
                cell, title: "Private mode", isOn: state.privateMode, enabled: state.learningEnabled
            ) { [weak self] isOn in self?.onAction?(.setPrivateMode(isOn)) }
                .accessibilityIdentifier = "privateModeSwitch"
        case .words:
            if indexPath.row < state.learnedWords.count {
                let entry = state.learnedWords[indexPath.row]
                cell.textLabel?.text = entry.word
                cell.detailTextLabel?.text = entry.added ? "added · \(entry.count)" : "\(entry.count)"
            } else if state.learnedWords.isEmpty, indexPath.row == 0 {
                cell.textLabel?.text = "Nothing learned yet"
                cell.textLabel?.textColor = theme.barText
            } else {
                configureDestructive(
                    cell, at: indexPath, title: "Delete all learned data", identifier: "deleteLearned"
                )
            }
        case .notYetSwipeable:
            let entry = state.notYetSwipeable[indexPath.row]
            cell.textLabel?.text = entry.word
            cell.textLabel?.textColor = theme.barText
            cell.detailTextLabel?.text = "\(entry.count)"
        case .swipeLog:
            if indexPath.row == 0 {
                configureSwitch(
                    cell, title: "Log my swipes", isOn: state.swipeLogEnabled, enabled: true
                ) { [weak self] isOn in self?.onAction?(.setSwipeLog(isOn)) }
                    .accessibilityIdentifier = "swipeLogSwitch"
            } else {
                let noun = state.swipeLogEntries == 1 ? "swipe" : "swipes"
                configureDestructive(
                    cell, at: indexPath, title: "Clear swipe log (\(state.swipeLogEntries) \(noun))",
                    identifier: "clearSwipeLog", enabled: state.swipeLogEntries > 0
                )
            }
        case nil:
            break
        }
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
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
        _: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let word: String
        switch Section(rawValue: indexPath.section) {
        case .words where indexPath.row < state.learnedWords.count:
            word = state.learnedWords[indexPath.row].word
        case .notYetSwipeable:
            word = state.notYetSwipeable[indexPath.row].word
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

    func destructiveAction(at indexPath: IndexPath) -> Action? {
        switch Section(rawValue: indexPath.section) {
        case .words where state.hasLearnedData && indexPath.row == max(state.learnedWords.count, 1):
            .deleteAllLearned
        case .swipeLog where indexPath.row == 1 && state.swipeLogEntries > 0:
            .clearSwipeLog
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

public extension KeyboardPanelView {
    struct State: Equatable {
        public var privateMode: Bool
        /// Learning switched on in the Cursive app.
        public var learningEnabled: Bool
        /// Words that affect swiping.
        public var learnedWords: [LearnedWord]
        /// New words seen once, and typo-like words on trial.
        public var notYetSwipeable: [LearnedWord]
        public var swipeLogEnabled: Bool
        public var swipeLogEntries: Int

        public var hasLearnedData: Bool {
            !learnedWords.isEmpty || !notYetSwipeable.isEmpty
        }

        public init(
            privateMode: Bool, learningEnabled: Bool, learnedWords: [LearnedWord],
            notYetSwipeable: [LearnedWord] = [], swipeLogEnabled: Bool, swipeLogEntries: Int
        ) {
            self.privateMode = privateMode
            self.learningEnabled = learningEnabled
            self.learnedWords = learnedWords
            self.notYetSwipeable = notYetSwipeable
            self.swipeLogEnabled = swipeLogEnabled
            self.swipeLogEntries = swipeLogEntries
        }
    }

    struct LearnedWord: Equatable {
        public var word: String
        public var count: Int
        /// Added on purpose with the bar's Add button.
        public var added: Bool

        public init(word: String, count: Int, added: Bool = false) {
            self.word = word
            self.count = count
            self.added = added
        }
    }

    enum Action: Equatable {
        case close
        case setPrivateMode(Bool)
        case forget(String)
        case deleteAllLearned
        case setSwipeLog(Bool)
        case clearSwipeLog
    }
}
