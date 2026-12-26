import CursiveKeyboardKit
import UIKit

/// The emoji picker (user, 2026-11-19). iOS gives a keyboard no way to open Apple's emoji
/// keyboard, so Cursive has its own, behind the emoji key where Apple's keyboard has it
/// (holding that key opens math). It covers the keys and the bar until ABC; its search
/// works like the panel's: the keyboard grows taller, the search sits above the letter
/// keys, and they type into it. Recents and skin-tone choices are kept in the keyboard's own
/// storage only while learning is on and private mode off (`docs/privacy.md`).
extension KeyboardViewController {
    /// Loaded once per keyboard process, the first time the picker opens.
    nonisolated(unsafe) static var sharedEmojiCatalog: EmojiCatalog?

    var emojiCatalog: EmojiCatalog? {
        if Self.sharedEmojiCatalog == nil {
            let bundle = Bundle(for: KeyboardViewController.self)
            Self.sharedEmojiCatalog = bundle.url(forResource: "Emoji", withExtension: "tsv")
                .flatMap { EmojiCatalog(contentsOf: $0) }
        }
        return Self.sharedEmojiCatalog
    }

    var isEmojiPickerShown: Bool {
        emojiPicker?.isHidden == false
    }

    func showEmojiPicker() {
        commitActiveCompositionBeforeOverlay()
        guard let catalog = emojiCatalog, let inputView else { return }
        endPanelSearch()
        panelIfLoaded?.isHidden = true
        clearSuggestions()
        if emojiPicker == nil {
            let picker = EmojiPickerView(theme: theme, catalog: catalog, history: emojiHistory)
            picker.translatesAutoresizingMaskIntoConstraints = false
            picker.onSelect = { [weak self] typed, base in self?.typeEmoji(typed, base: base) }
            picker.onBackspaceDown = { [weak self] in self?.keyboardView.holdBackspace() }
            picker.onBackspaceUp = { [weak self] in self?.keyboardView.releaseBackspace() }
            picker.onLetters = { [weak self] in self?.hideEmojiPicker() }
            picker.onSearch = { [weak self] in self?.beginEmojiSearch() }
            picker.onVisibilityChange = { [weak self] in self?.updateCoveredViews() }
            picker.settingsButton.addAction(UIAction { [weak self] _ in self?.showPanel() }, for: .touchUpInside)
            if let panelIfLoaded {
                inputView.insertSubview(picker, belowSubview: panelIfLoaded)
            } else {
                inputView.addSubview(picker)
            }
            NSLayoutConstraint.activate([
                picker.topAnchor.constraint(equalTo: topBar.topAnchor),
                picker.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
                picker.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
                picker.bottomAnchor.constraint(equalTo: inputView.bottomAnchor),
            ])
            emojiPicker = picker
        }
        emojiPicker?.theme = theme
        emojiPicker?.usesHistory = isLearningActive
        emojiPicker?.reload()
        emojiPicker?.isHidden = false
        isOneShotNumbers = false
        updateSettingsButton()
        updateCoveredViews()
    }

    /// ABC, or the keyboard closing: back to the letters.
    func hideEmojiPicker() {
        endEmojiSearch(backToPicker: false)
        guard emojiPicker != nil else { return }
        keyboardView.releaseBackspace()
        // Let the picker go: every emoji it drew is a full-size bitmap in memory, ~30 MB once
        // a few pages have been seen (phone, 2026-11-19). It's quick to make again.
        emojiPicker?.removeFromSuperview()
        emojiPicker = nil
        updateCoveredViews()
        emojiSearchView?.removeFromSuperview()
        emojiSearchView = nil
        isOneShotNumbers = false
        keyboardView.setLayer(.letters)
        updateAutoShift()
        updatePredictions()
    }

    /// Types `typed` into the app, as a tapped key would (so a word before it is finished
    /// and learned as usual), and remembers it among the recents.
    func typeEmoji(_ typed: String, base: String) {
        let searching = isEmojiSearching
        isEmojiSearching = false
        keyboardView(keyboardView, didTrigger: .character(typed))
        isEmojiSearching = searching
        // Shift may have been set for a sentence start; an emoji doesn't use it up.
        if isLearningActive {
            emojiHistory.record(typed, base: base)
        }
    }

    // MARK: Search

    func beginEmojiSearch() {
        guard let catalog = emojiCatalog, let inputView, !isEmojiSearching else { return }
        if emojiSearchView == nil {
            let search = EmojiSearchView(theme: theme, catalog: catalog, history: emojiHistory)
            search.translatesAutoresizingMaskIntoConstraints = false
            search.onSelect = { [weak self] typed, base in self?.typeEmoji(typed, base: base) }
            search.onCancel = { [weak self] in self?.endEmojiSearch(backToPicker: true) }
            search.settingsButton.addAction(UIAction { [weak self] _ in self?.showPanel() }, for: .touchUpInside)
            inputView.addSubview(search)
            NSLayoutConstraint.activate([
                search.topAnchor.constraint(equalTo: inputView.topAnchor),
                search.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
                search.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
                // Over the bar's row: its settings button moves into the results row.
                search.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            ])
            emojiSearchView = search
        }
        isEmojiSearching = true
        emojiSearchView?.theme = theme
        emojiSearchView?.usesHistory = isLearningActive
        emojiSearchView?.setQuery("")
        emojiSearchView?.isHidden = false
        updateSettingsButton()
        emojiPicker?.isHidden = true
        isOneShotNumbers = false
        keyboardView.setLayer(.letters)
        keyboardView.shiftState = .off
        showNothingInBar()
        updateCoveredViews()
        view.setNeedsLayout()
    }

    /// Return, the field's clear button: back to the picker. ABC elsewhere, or closing:
    /// back to the letters.
    func endEmojiSearch(backToPicker: Bool) {
        guard isEmojiSearching else { return }
        isEmojiSearching = false
        emojiSearchView?.isHidden = true
        updateCoveredViews()
        view.setNeedsLayout()
        if backToPicker {
            emojiPicker?.reload()
            emojiPicker?.isHidden = false
        }
    }

    /// A key while searching: letters and symbols add to the search, backspace takes one
    /// away, return goes back to the picker. Nothing reaches the app, and nothing is learned.
    func typeIntoEmojiSearch(_ action: KeyAction, in view: KeyboardView) {
        guard let search = emojiSearchView else { return }
        let query = search.query
        switch action {
        case let .character(char):
            search.setQuery(query + char)
            consumeOneShotNumbersIfNeeded(in: view)
        case .space:
            search.setQuery(query + " ")
            if view.currentLayer == .numbers || view.currentLayer == .symbols {
                isOneShotNumbers = false
                view.setLayer(.letters)
            }
        case .backspace:
            search.deleteBackward()
        case .returnKey:
            endEmojiSearch(backToPicker: true)
        case let .switchLayer(layer):
            switchKeyboardLayer(to: layer, in: view)
        case .dismissKeyboard:
            hideEmojiPicker()
        case .emoji:
            endEmojiSearch(backToPicker: true)
        case .shift, .capsLock, .tab, .nextKeyboard:
            break
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
    }

    /// The word row under emoji search (a swipe's other readings, completions) in portrait
    /// only: in landscape the keyboard has no room for it (user, 2026-11-20).
    static func showsEmojiSearchWords(isLandscape: Bool) -> Bool {
        !isLandscape
    }
}
