import CursiveKeyboardKit
import UIKit

/// The suggestions bar and the swipe decoder (split from `KeyboardViewController.swift`).
extension KeyboardViewController {
    // MARK: - Suggestions bar

    func setUpSuggestionBar() {
        suggestionBar.translatesAutoresizingMaskIntoConstraints = false
        suggestionBar.onSelect = { [weak self] word in
            guard let self else { return }
            if selectInCorrectionBar(word) {
                return
            } else if predictions.contains(word) {
                insertPrediction(word)
            } else if let typed = typedWord, suggestions == nil, typingSuggestions.contains(word) || word == typed {
                replaceTypedWord(typed, with: word)
            } else if suggestions != nil {
                replaceSwipedWord(with: word)
            }
        }
        suggestionBar.onLongPress = { [weak self] word in self?.offerWordActions(word) }
        topBar.addSubview(suggestionBar)
        NSLayoutConstraint.activate([
            suggestionBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor),
            suggestionBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            suggestionBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
        ])
    }

    func showSuggestions(_ new: SwipeSuggestions?) {
        if let old = suggestions, old.candidates != new?.candidates {
            rememberSwipe(old)
        }
        if new?.candidates != suggestions?.candidates {
            isRecalled = false
            recalledAfterCount = 0
        }
        suggestions = new
        predictions = []
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        suggestionBar.show(new)
    }

    // MARK: - Recalling earlier swipes

    static let recentSwipeLimit = 30

    private func rememberSwipe(_ swipe: SwipeSuggestions) {
        guard !isSensitiveField, !swipe.alternatives.isEmpty else { return }
        recentSwipes.removeAll { $0.current == swipe.current }
        recentSwipes.append(swipe)
        if recentSwipes.count > Self.recentSwipeLimit {
            recentSwipes.removeFirst(recentSwipes.count - Self.recentSwipeLimit)
        }
    }

    /// If the cursor is in or right after a recently swiped word, shows its alternatives again.
    func recallSwipe(before: String, after: String) {
        guard !isSensitiveField, !recentSwipes.isEmpty else { return }
        let head = String(before.reversed().prefix { FinishedWord.isWordCharacter($0) }.reversed())
        let tail = String(after.prefix { FinishedWord.isWordCharacter($0) })
        let word = head + tail
        guard !word.isEmpty, let index = recentSwipes.lastIndex(where: { $0.current == word }) else { return }
        let recalled = recentSwipes.remove(at: index)
        showSuggestions(recalled)
        isRecalled = true
        recalledAfterCount = tail.count
    }

    /// Records the text around the cursor after one of our own edits (see `ownEditContext`).
    func noteOwnEdit() {
        ownEditContext = (textDocumentProxy.documentContextBeforeInput ?? "", textDocumentProxy.documentContextAfterInput ?? "")
    }

    // MARK: - Next-word predictions

    /// Fills the bar with the context model's likeliest next words: after a finished word and
    /// a space, or right after a swipe the decoder had no alternatives for (nothing to swap,
    /// so the next word is more useful). Not in sensitive fields, and not at a sentence start
    /// (the model has no sentence-start predictions).
    func updatePredictions() {
        guard !isConfirmingForget else { return }
        if suggestions == nil, let correction = currentCorrection {
            showCorrectionBar(correction)
            return
        }
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        let canPredict: Bool
        if let suggestions {
            guard suggestions.alternatives.isEmpty, suggestions.isStillCurrent(textBeforeCursor: text) else {
                return
            }
            canPredict = true
        } else {
            // Not with a word right after the cursor (it was put at the start of one).
            canPredict = text.last == " " && !WordAtCursor.startsWord(after)
        }
        var new: [String] = []
        if canPredict, keyboardView.settings.predictionsEnabled, !isSensitiveField,
           let model = futoDecoder?.contextModel
        {
            let demoted = learnedWords.demoted
            new = Array(model.predictions(
                after: SwipeContext.words(before: text), limit: SwipeSuggestions.slotCount + demoted.count
            ).filter { !demoted.contains($0) }.prefix(SwipeSuggestions.slotCount))
        }
        predictions = new
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        if new.isEmpty, let suggestions {
            suggestionBar.show(suggestions)
        } else if new.isEmpty, suggestions == nil, let typed = wordBeingTyped(before: text, after: after) {
            typedWord = typed.word
            typedWordTail = typed.tail.count
            let found = futoDecoder.map {
                TypingSuggestions.suggestions(for: typed.word, lexicons: $0.lexiconsForTyping, limit: 4)
            } ?? []
            // Words the user asked to see less of go last.
            let demoted = learnedWords.demoted
            let isDemoted = { (word: String) in demoted.contains(word) || demoted.contains(word.lowercased()) }
            typingSuggestions = Array((found.filter { !isDemoted($0) } + found.filter(isDemoted)).prefix(2))
            suggestionBar.showTyping(typed.word, suggestions: typingSuggestions)
        } else if new.isEmpty, suggestions == nil, !WordAtCursor.startsWord(after),
                  let word = addableWord(before: text)
        {
            // Nothing to predict after a word the dictionary doesn't know: offer to add it.
            suggestionBar.showActions([nil, .init(title: "Add “\(word)”") { [weak self] in self?.addWord(word) }, nil])
        } else {
            suggestionBar.showPredictions(new)
        }
    }

    // MARK: - Tap typing

    /// The word the cursor is in or touching (being typed, or an earlier word tapped into),
    /// while tap-typing suggestions apply.
    func wordBeingTyped(before text: String, after: String) -> WordAtCursor? {
        guard keyboardView.settings.typingSuggestionsEnabled, !isSensitiveField else { return nil }
        return WordAtCursor(before: text, after: after)
    }

    /// Replaces the word at the cursor with the tapped suggestion (or keeps it, if the word
    /// itself was tapped). At the end of the text a space follows, like the system keyboard;
    /// inside the text the cursor ends up after the word.
    func replaceTypedWord(_ typed: String, with word: String) {
        let proxy = textDocumentProxy
        let after = proxy.documentContextAfterInput ?? ""
        let tail = String(after.prefix(typedWordTail))
        guard ((proxy.documentContextBeforeInput ?? "") + tail).hasSuffix(typed) else { return }
        let rest = after.dropFirst(tail.count)
        if !tail.isEmpty {
            proxy.adjustTextPosition(byCharacterOffset: tail.count)
        }
        if word != typed {
            for _ in 0 ..< typed.count {
                proxy.deleteBackward()
            }
            proxy.insertText(word)
            learnPickedSuggestion(word, casing: .asIs)
        }
        if rest.isEmpty {
            learnFinishedWord()
            proxy.insertText(" ")
            noteAutomaticSpace()
        }
        typedWord = nil
        typedWordTail = 0
        typingSuggestions = []
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    // MARK: - Adding and forgetting words

    /// The word just finished (only spaces or punctuation after it), if it can't be swiped
    /// yet and learning is on. A capital from the start of a sentence is dropped, as in
    /// learning.
    func addableWord(before text: String) -> String? {
        guard isLearningActive, let last = text.last, !(last.isLetter || last.isNumber) else { return nil }
        let trimmed = String(text.reversed().drop { !($0.isLetter || $0.isNumber) }.reversed())
        guard let finished = FinishedWord(textBeforeCursor: trimmed), finished.word.count >= 2 else { return nil }
        let lexicon = futoDecoder?.lexicon
        let word = learnedWords.spellingToLearn(
            finished.word, capitalizedByShift: finished.atSentenceStart, lexicon: lexicon
        )
        guard !learnedWords.isSwipeable(word, lexicon: lexicon),
              !learnedWords.isSwipeable(finished.word, lexicon: lexicon)
        else { return nil }
        return word
    }

    func addWord(_ word: String) {
        guard isLearningActive else { return }
        learnedWords.addDeliberately(word)
        futoDecoder?.refreshLearnedWords()
        suggestionBar.showActions([nil, .init(title: "Added “\(word)”", style: .done) {}, nil])
    }

    /// Long-press on a word in the bar: forget it if the keyboard learned it, and for a
    /// dictionary word, suggest it less (or normally again).
    func offerWordActions(_ shown: String) {
        guard !isSensitiveField else { return }
        let spellings = [shown, shown.lowercased()]
        let learned = spellings.first { learnedWords.knows($0) }
        let demoted = spellings.first { learnedWords.demoted.contains($0) }
        let lexicon = futoDecoder?.lexicon
        let inDictionary = spellings.first { spelling in
            lexicon?.lookup(spelling).contains { $0.spelling == spelling } == true
                && !(futoDecoder?.personalWords.contains(spelling) ?? false)
        }
        var actions: [SuggestionBarView.Action] = []
        if let learned {
            actions.append(.init(title: "Forget “\(learned)”", style: .destructive) { [weak self] in
                guard let self else { return }
                learnedWords.forget(learned)
                futoDecoder?.refreshLearnedWords()
                restoreBar()
            })
        }
        if let demoted {
            actions.append(.init(title: "Suggest normally") { [weak self] in
                self?.learnedWords.restore(demoted)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        } else if let inDictionary {
            actions.append(.init(title: "Suggest “\(inDictionary)” less") { [weak self] in
                self?.learnedWords.demote(inDictionary)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        }
        guard !actions.isEmpty else { return }
        isConfirmingForget = true
        let cancel = SuggestionBarView.Action(title: "Cancel") { [weak self] in self?.restoreBar() }
        suggestionBar.showActions([cancel] + actions.map { $0 })
    }

    private func restoreBar() {
        isConfirmingForget = false
        if let suggestions {
            predictions = []
            suggestionBar.show(suggestions)
        }
        updatePredictions()
    }

    /// Inserts a tapped prediction with a trailing space, ready for the next word.
    func insertPrediction(_ word: String) {
        // The swiped word (if any) is finished: learn it like a typed space would.
        if let swiped = suggestions {
            learnFinishedWord()
            rememberSwipe(swiped)
        }
        suggestions = nil
        isRecalled = false
        recalledAfterCount = 0
        let proxy = textDocumentProxy
        if let previous = proxy.documentContextBeforeInput?.last, previous.isLetter || previous.isNumber {
            proxy.insertText(" ")
        }
        proxy.insertText(word + " ")
        noteAutomaticSpace()
        learnPickedSuggestion(word, casing: .asIs)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    func clearSuggestions() {
        guard suggestions != nil || !predictions.isEmpty else { return }
        showSuggestions(nil)
        isRecalled = false
        recalledAfterCount = 0
    }

    /// Swaps the swiped word for the tapped alternative.
    func replaceSwipedWord(with word: String) {
        guard var current = suggestions else { return }
        let proxy = textDocumentProxy
        // A recalled word may continue after the cursor: measure it whole, then move to its end.
        let wordAfterCursor = String((proxy.documentContextAfterInput ?? "").prefix(recalledAfterCount))
        let before = (proxy.documentContextBeforeInput ?? "") + wordAfterCursor
        guard let change = current.replacement(with: word, textBeforeCursor: before) else {
            if word != current.current {
                clearSuggestions()
            }
            return
        }
        if recalledAfterCount > 0 {
            proxy.adjustTextPosition(byCharacterOffset: recalledAfterCount)
            recalledAfterCount = 0
        }
        // A recalled word was already finished and learned: that use was a mistake.
        if isRecalled, isLearningActive {
            let old = current.current
            learnedWords.unlearn(learnedWords.knows(old) ? old : old.lowercased())
        }
        for _ in 0 ..< change.deleteCount {
            proxy.deleteBackward()
        }
        proxy.insertText(change.insert)
        learnPickedSuggestion(change.insert, casing: current.casing)
        current.didReplace(with: change.insert)
        let wasRecalled = isRecalled
        showSuggestions(current)
        isRecalled = wasRecalled
        updateAutoShift()
        noteOwnEdit()
    }

    // MARK: - Swipe decoder

    static let readoutKey = "showDecoderReadout"

    func setUpDecoder() {
        spikeLabel.isHidden = !UserDefaults.standard.bool(forKey: Self.readoutKey)
        suggestionBar.isHidden = !spikeLabel.isHidden
        spikeLabel.translatesAutoresizingMaskIntoConstraints = false
        spikeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spikeLabel.textColor = theme.barText
        spikeLabel.adjustsFontSizeToFitWidth = true
        spikeLabel.minimumScaleFactor = 0.6
        spikeLabel.accessibilityIdentifier = "futoSpikeLabel"
        topBar.addSubview(spikeLabel)
        NSLayoutConstraint.activate([
            spikeLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            spikeLabel.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -4),
            spikeLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
        ])

        let before = MemoryFootprint.megabytes()
        let start = ProcessInfo.processInfo.systemUptime
        let bundle = Bundle.main
        let lexicon = bundle.url(forResource: "en-US", withExtension: "lexicon").flatMap { Lexicon(contentsOf: $0) }
        let contextModel: ContextLanguageModel? = {
            guard let model = bundle.path(forResource: "chosen_planarian_context_lm", ofType: "pte"),
                  let vocabulary = bundle.path(forResource: "chosen_planarian_vocab", ofType: "txt")
            else { return nil }
            return ContextLanguageModel(modelPath: model, vocabularyPath: vocabulary)
        }()
        if let encoder = bundle.path(forResource: "honorable_sturgeon_fp32", ofType: "pte"), let lexicon {
            futoDecoder = FUTOSwipeDecoder(encoderPath: encoder, lexicon: lexicon, contextModel: contextModel)
        }
        let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let after = MemoryFootprint.megabytes()
        if let futoDecoder {
            keyboardView.swipeDecoder = futoDecoder
            spikeLabel.text = String(
                format: "load %.0f ms%@ · %.1f→%.1f MB · avail %.0f MB",
                loadMs, contextModel == nil ? " (no LM)" : "", before, after, MemoryFootprint.availableMegabytes()
            )
        } else {
            spikeLabel.text = lexicon == nil ? "No lexicon (stub decoder)" : "FUTO encoder not loaded (stub decoder)"
        }
    }

    /// Debug readout of what the text field tells the keyboard (field types only, nothing
    /// typed): checks whether a missing `documentIdentifier` marks Safari private tabs.
    func showFieldReadout() {
        guard !spikeLabel.isHidden else { return }
        let proxy = textDocumentProxy
        let keyboard = switch proxy.keyboardType ?? .default {
        case .default: "default"
        case .URL: "url"
        case .webSearch: "websearch"
        case .emailAddress: "email"
        case .twitter: "twitter"
        default: "\(proxy.keyboardType?.rawValue ?? -1)"
        }
        let autocorrect = switch proxy.autocorrectionType ?? .default {
        case .no: "no"
        case .yes: "yes"
        default: "default"
        }
        spikeLabel.text = [
            "id " + (currentDocumentIdentifier == nil ? "NONE" : "yes"),
            "kb " + keyboard,
            "type " + (proxy.textContentType?.rawValue ?? "none"),
            "autocorrect " + autocorrect,
            isPrivateModeOn ? "private" : "normal",
        ].joined(separator: " · ")
    }

    func updateSpikeLabel(word: String?) {
        guard let timing = futoDecoder?.lastTiming else { return }
        spikeLabel.text = String(
            format: "%@ · %.1f ms (nn %.1f, search %.1f, lm %.1f) · %.1f MB · avail %.0f",
            word ?? "–", timing.total, timing.inference, timing.search, timing.context,
            MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()
        )
    }
}
