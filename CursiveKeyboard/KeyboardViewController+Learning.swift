import CursiveKeyboardKit
import UIKit

/// Learning and the keyboard's settings panel (split from `KeyboardViewController.swift`).
/// What's learned and where it's kept is described in `docs/privacy.md`.
extension KeyboardViewController {
    /// Learning and personalisation apply: on in the app, not in private mode, and not in a
    /// sensitive field.
    var isLearningActive: Bool {
        keyboardView.settings.learningEnabled && !isPrivateMode && !isSensitiveField
    }

    private static let handledWipeKey = "handledLearnedDataWipe"
    private static let recordsPerSave = 20

    /// Applies the app's learning settings: a pending wipe request, the backup opt-in, and
    /// whether the decoder may use what's been learned.
    func applyLearningSettings() {
        let settings = keyboardView.settings
        let handled = UserDefaults.standard.double(forKey: Self.handledWipeKey)
        if let request = KeyboardSettings.learnedDataWipeRequest(),
           request.timeIntervalSince1970 > handled
        {
            learnedWords.wipe()
            // The decoder's learned-word lexicon is built from the store: rebuild it too.
            futoDecoder?.refreshLearnedWords()
            UserDefaults.standard.set(request.timeIntervalSince1970, forKey: Self.handledWipeKey)
        }
        learnedWords.includedInBackups = settings.learnedDataInBackups
        updatePersonalization()
    }

    /// The decoder uses learned words only while learning is active.
    func updatePersonalization() {
        let words = isLearningActive ? learnedWords : nil
        if futoDecoder?.learnedWords !== words {
            futoDecoder?.learnedWords = words
        }
        updateSettingsButton()
    }

    /// Learns the word just before the cursor, as the user finishes it.
    func learnFinishedWord() {
        guard isLearningActive,
              let finished = FinishedWord(textBeforeCursor: textDocumentProxy.documentContextBeforeInput ?? "")
        else { return }
        learn(finished.word, capitalizedByShift: finished.atSentenceStart, weight: 1)
    }

    /// Picking a suggestion is a strong signal.
    func learnPickedSuggestion(_ word: String, casing: SwipeSuggestions.Casing) {
        guard isLearningActive else { return }
        learn(word, capitalizedByShift: casing != .asIs, weight: 2)
    }

    private func learn(_ word: String, capitalizedByShift: Bool, weight: Int) {
        let spelling = learnedWords.spellingToLearn(
            word, capitalizedByShift: capitalizedByShift, lexicon: futoDecoder?.lexicon
        )
        let before = learnedWords.count(of: spelling)
        learnedWords.record(spelling, weight: weight)
        let after = learnedWords.count(of: spelling)
        // A new word just became swipeable.
        if before < LearnedWords.newWordThreshold, after >= LearnedWords.newWordThreshold {
            futoDecoder?.refreshLearnedWords()
        }
        recordsSinceSave += 1
        if recordsSinceSave >= Self.recordsPerSave {
            learnedWords.save()
            recordsSinceSave = 0
        }
    }

    // MARK: - Panel

    func setUpPanel(in container: UIView) {
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.isHidden = true
        panel.onAction = { [weak self] action in self?.handlePanel(action) }
        container.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: container.topAnchor),
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    func showPanel() {
        clearSuggestions()
        refreshPanel()
        panel.isHidden = false
    }

    private func refreshPanel() {
        panel.show(KeyboardPanelView.State(
            privateMode: isPrivateMode,
            learningEnabled: keyboardView.settings.learningEnabled,
            learnedWords: learnedWords.wordsByUse.map { KeyboardPanelView.LearnedWord(word: $0.word, count: $0.count) },
            swipeLogEnabled: swipeLog.isEnabled,
            swipeLogEntries: swipeLog.entries().count
        ))
    }

    private func handlePanel(_ action: KeyboardPanelView.Action) {
        switch action {
        case .close:
            panel.isHidden = true
            return
        case let .setPrivateMode(isOn):
            isPrivateMode = isOn
            updatePersonalization()
        case let .forget(word):
            learnedWords.forget(word)
            futoDecoder?.refreshLearnedWords()
        case .deleteAllLearned:
            learnedWords.wipe()
            futoDecoder?.refreshLearnedWords()
        case let .setSwipeLog(isOn):
            swipeLog.isEnabled = isOn
            updateSettingsButton()
        case .clearSwipeLog:
            swipeLog.clear()
        }
        refreshPanel()
    }
}
