import CursiveKeyboardKit
import UIKit

/// The keyboard's own settings panel, extracted from `KeyboardViewController+Learning.swift`.
extension KeyboardViewController {
    // MARK: - Panel

    func makePanelIfNeeded() -> KeyboardPanelView {
        if let panelIfLoaded { return panelIfLoaded }
        let made = KeyboardPanelView(theme: theme)
        made.isHidden = true
        made.showsButtonShapes = isButtonShapesEnabled
        made.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        made.onAction = { [weak self] action in self?.handlePanel(action) }
        made.onVisibilityChange = { [weak self] in self?.updateCoveredViews() }
        panelIfLoaded = made
        return made
    }

    /// The panel, made and wired on first access (cold start never touches it).
    var panel: KeyboardPanelView {
        let made = makePanelIfNeeded()
        if let inputView {
            setUpPanel(in: inputView)
        }
        return made
    }

    func setUpPanel(in container: UIView) {
        let panel = makePanelIfNeeded()
        guard panelBottomFull == nil else { return }
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.isHidden = true
        panel.theme = theme
        panel.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        // In the panel next to its hide button; tapping it closes the panel so the change shows.
        panel.oneHandedButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if isSplitSlot {
                toggleSplit()
            } else {
                setOneHanded(keyboardView.oneHandedSide == nil)
            }
            panel.isHidden = true
        }, for: .touchUpInside)
        panel.showsHideKeyboardButton = !(traitCollection.userInterfaceIdiom == .pad
            && traitCollection.horizontalSizeClass == .regular)
        panel.oneHandedButton.isHidden = !isSplitSlot
            && (traitCollection.verticalSizeClass == .compact || isWideLandscape)
        panel.isMirrored = keyboardView.settings.hand == .left
        container.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: container.topAnchor),
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        let full = panel.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        panelBottomFull = full
        panelBottomSearch = panel.bottomAnchor.constraint(equalTo: topBar.bottomAnchor)
        full.isActive = true
    }

    /// The panel's sort choice, kept in the keyboard's own defaults.
    static let sortByUseKey = "panelSortsByUse"

    func showPanel() {
        // The panel has its own search and covers the keys: close the emoji picker and its
        // search first, back to the letters (user report, 2026-11-19: opening and closing
        // the panel from emoji search left things in a muddle).
        hideEmojiPicker()
        if let inputView {
            setUpPanel(in: inputView)
        }
        panel.sortsByUse = keyboardDefaults.bool(forKey: Self.sortByUseKey)
        clearSuggestions()
        panel.showMainPage()
        refreshPanel()
        panel.isHidden = false
        updateOneHandedButton()
    }

    func refreshPanel() {
        let words = learnedWords.wordsByStatus(lexicon: lexicon)
        let state = KeyboardPanelView.State(
            privateMode: isPrivateModeOn,
            privateModeIsAutomatic: isSensitiveField,
            learningEnabled: keyboardView.settings.learningEnabled,
            learnedWords: words.learned.map {
                KeyboardPanelView.LearnedWord(
                    word: $0.word,
                    count: $0.count,
                    added: learnedWords.added.contains($0.word)
                )
            },
            notYetSwipeable: words.notYetSwipeable
                .map { KeyboardPanelView.LearnedWord(word: $0.word, count: $0.count) },
            addedNotInPersonalDictionary: isSensitiveField ? [] : learnedWords.addedNotInPersonalDictionary,
            demotedWords: learnedWords.rankedLower().sorted(),
            activeLanguage: activeLanguage,
            availableLanguages: availableLanguages
        )
        var shown = state
        shown.hasEmojiHistory = !emojiHistory.recents.isEmpty || !emojiHistory.tones.isEmpty
        panel.show(shown)
    }

    /// Private mode from the panel. Turning it on also clears what the bar shows about a word
    /// being typed (see `hidesTypedText`); a swiped word's alternatives stay.
    func setPrivateMode(_ isOn: Bool) {
        isPrivateMode = isOn
        if isOn { clearUndoChipsForPrivateMode() }
        updatePersonalization()
        if suggestions == nil {
            updatePredictions()
            flushBarWork() // private mode hides the typed word at once
        }
    }

    func handlePanel(_ action: KeyboardPanelView.Action) {
        switch action {
        case .close:
            endPanelSearch()
            panel.isHidden = true
            return
        case let .setSortByUse(byUse):
            keyboardDefaults.set(byUse, forKey: Self.sortByUseKey)
            return
        case .beginSearch:
            beginPanelSearch()
            return
        case .endSearch:
            endPanelSearch()
            return
        case .hideKeyboard:
            endPanelSearch()
            hideKeyboard()
            return
        case let .selectLanguage(language):
            selectActiveLanguage(language)
        case let .setPrivateMode(isOn):
            setPrivateMode(isOn)
        case let .forget(word):
            learnedWords.forget(word)
            learnedPhrases.forget(word)
            forgetInSession(word)
            updatePersonalization()
            decoderEngine?.refreshLearnedWords()
        case .deleteAllLearned:
            pendingWord = nil
            wipeAllLearningStores()
            updatePersonalization()
        case let .restore(word):
            learnedWords.restore(word)
            updatePersonalization()
        case let .addNow(word):
            learnedWords.addDeliberately(word)
            decoderEngine?.refreshLearnedWords()
        case let .typeAddedWords(words):
            // Into the field, for the app's personal dictionary to pick up (the keyboard
            // can't write the App Group). Never into a sensitive field.
            guard !isSensitiveField else { return }
            panel.isHidden = true
            textDocumentProxy.insertText(words.joined(separator: "\n"))
            noteOwnEdit()
            return
        }
        refreshPanel()
    }
}
