import CursiveKeyboardKit
import UIKit

/// The suggestions bar and the swipe decoder (split from `KeyboardViewController.swift`).
extension KeyboardViewController {
    // MARK: - Suggestions bar

    func setUpSuggestionBar() {
        suggestionBar.translatesAutoresizingMaskIntoConstraints = false
        suggestionBar.onSelect = { [weak self] word in self?.replaceSwipedWord(with: word) }
        topBar.addSubview(suggestionBar)
        NSLayoutConstraint.activate([
            suggestionBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor),
            suggestionBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            suggestionBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
        ])
    }

    func showSuggestions(_ new: SwipeSuggestions?) {
        suggestions = new
        suggestionBar.show(new)
    }

    func clearSuggestions() {
        guard suggestions != nil else { return }
        showSuggestions(nil)
    }

    /// Swaps the swiped word for the tapped alternative.
    func replaceSwipedWord(with word: String) {
        guard var current = suggestions else { return }
        let proxy = textDocumentProxy
        guard let change = current.replacement(with: word, textBeforeCursor: proxy.documentContextBeforeInput ?? "")
        else {
            if word != current.current {
                clearSuggestions()
            }
            return
        }
        for _ in 0 ..< change.deleteCount {
            proxy.deleteBackward()
        }
        proxy.insertText(change.insert)
        learnPickedSuggestion(change.insert, casing: current.casing)
        current.didReplace(with: change.insert)
        showSuggestions(current)
        updateAutoShift()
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

    func updateSpikeLabel(word: String?) {
        guard let timing = futoDecoder?.lastTiming else { return }
        spikeLabel.text = String(
            format: "%@ · %.1f ms (nn %.1f, search %.1f, lm %.1f) · %.1f MB · avail %.0f",
            word ?? "–", timing.total, timing.inference, timing.search, timing.context,
            MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()
        )
    }
}
