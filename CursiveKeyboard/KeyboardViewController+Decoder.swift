import CursiveKeyboardKit
import UIKit

/// The swipe decoder, loaded once per keyboard process, and the debug readout that can
/// replace the suggestions bar (split from `KeyboardViewController+Suggestions.swift`).
extension KeyboardViewController {
    // MARK: - Swipe decoder

    static let readoutKey = "showDecoderReadout"

    /// What the readout shows; tapping it switches page. Memory only.
    enum ReadoutPage {
        /// Decoder timing and memory after a swipe, and what the text field reports.
        case decoder
        /// The swipe tuning's weights and test results (`SwipeTuner`).
        case tuning
        /// Touch calibration (`SwipePersonalizer`).
        case adaptation
    }

    static var readoutPage = ReadoutPage.decoder

    /// The decoder and models, loaded once per keyboard process (see `setUpDecoder`).
    static var sharedDecoder: (decoder: FUTOSwipeDecoder, readout: String)?

    /// The experimental n-gram context model (`en-US.ngram`, built by
    /// `scripts/build-context-ngrams.sh`), loaded once per process the first time the setting
    /// is on. Nil if the file is missing or was built against another dictionary.
    static var sharedNGramModel: NGramModel??

    /// Cursive's Core ML encoder (`CursiveEncoder.mlmodelc`, from
    /// `scripts/export-cursive-encoder.sh`), loaded once per process the first time the
    /// setting is on. Nil if the model isn't in the bundle or won't load.
    static var sharedCoreMLEncoder: CoreMLSwipeEncoder??
    static var isLoadingCoreMLEncoder = false

    /// Applies `KeyboardSettings.coreMLEncoderEnabled` to the decoder. The model loads in the
    /// background: after a reboot Core ML compiles it for the device, which took ~800 ms on the
    /// iPhone 14 Pro Max (2026-11-13) and froze the keyboard while it appeared. Until it's ready,
    /// swipes use FUTO's encoder.
    func updateEncoder(_ decoder: FUTOSwipeDecoder) {
        guard keyboardView.settings.coreMLEncoderEnabled else {
            if decoder.coreMLEncoder != nil {
                decoder.coreMLEncoder = nil
            }
            return
        }
        guard let loaded = Self.sharedCoreMLEncoder else {
            guard !Self.isLoadingCoreMLEncoder else { return }
            Self.isLoadingCoreMLEncoder = true
            let url = Bundle.main.url(forResource: "CursiveEncoder", withExtension: "mlmodelc")
            Task.detached(priority: .userInitiated) { [weak self] in
                let start = ProcessInfo.processInfo.systemUptime
                let encoder = url.flatMap { CoreMLSwipeEncoder(compiledModelURL: $0) }
                let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
                SwipeSignposts.event("CoreMLEncoderLoad", milliseconds: loadMs)
                await MainActor.run {
                    Self.sharedCoreMLEncoder = .some(encoder)
                    Self.isLoadingCoreMLEncoder = false
                    guard let self, let decoder = self.futoDecoder else { return }
                    self.updateEncoder(decoder)
                    if !self.spikeLabel.isHidden {
                        self.spikeLabel.text = String(
                            format: "Core ML encoder %@ in %.0f ms (background) · %.1f MB",
                            encoder == nil ? "missing" : "loaded", loadMs, MemoryFootprint.megabytes()
                        )
                    }
                }
            }
            return
        }
        if decoder.coreMLEncoder == nil, let encoder = loaded {
            decoder.coreMLEncoder = encoder
        }
    }

    /// Applies `KeyboardSettings.ngramContextEnabled` to the decoder.
    func updateContextModel(_ decoder: FUTOSwipeDecoder) {
        guard keyboardView.settings.ngramContextEnabled else {
            if decoder.ngramModel != nil {
                decoder.ngramModel = nil
            }
            return
        }
        if Self.sharedNGramModel == nil {
            let start = ProcessInfo.processInfo.systemUptime
            Self.sharedNGramModel = .some(Bundle.main.url(forResource: "en-US", withExtension: "ngram")
                .flatMap { NGramModel(contentsOf: $0, lexicon: decoder.lexicon) })
            SwipeSignposts.event("NGramModelLoad", milliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        if decoder.ngramModel == nil, let model = Self.sharedNGramModel ?? nil {
            decoder.ngramModel = model
        }
    }

    func setUpDecoder() {
        spikeLabel.isHidden = !UserDefaults.standard.bool(forKey: Self.readoutKey)
        suggestionBar.isHidden = !spikeLabel.isHidden
        spikeLabel.translatesAutoresizingMaskIntoConstraints = false
        spikeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spikeLabel.textColor = theme.barText
        spikeLabel.adjustsFontSizeToFitWidth = true
        spikeLabel.minimumScaleFactor = 0.6
        spikeLabel.accessibilityIdentifier = "futoSpikeLabel"
        spikeLabel.numberOfLines = 2
        spikeLabel.isUserInteractionEnabled = true
        addReadoutGestures()
        topBar.addSubview(spikeLabel)
        NSLayoutConstraint.activate([
            spikeLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            spikeLabel.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -4),
            spikeLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
        ])

        // iOS creates a new keyboard controller at many app and field switches while the
        // process (and the models it loaded) stays alive: reuse them, so the keys appear
        // at once instead of after ~30 ms or more of model loading (device, 2026-11-11).
        if let shared = Self.sharedDecoder {
            futoDecoder = shared.decoder
            keyboardView.swipeDecoder = shared.decoder
            spikeLabel.text = shared.readout + " · reused"
            return
        }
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
        SwipeSignposts.event("FUTOModelsLoad", milliseconds: loadMs)
        let after = MemoryFootprint.megabytes()
        if let futoDecoder {
            keyboardView.swipeDecoder = futoDecoder
            spikeLabel.text = String(
                format: "load %.0f ms%@ · %.1f→%.1f MB · avail %.0f MB",
                loadMs, contextModel == nil ? " (no LM)" : "", before, after, MemoryFootprint.availableMegabytes()
            )
            Self.sharedDecoder = (futoDecoder, spikeLabel.text ?? "")
        } else {
            spikeLabel.text = lexicon == nil ? "No lexicon (stub decoder)" : "FUTO encoder not loaded (stub decoder)"
        }
    }

    /// Debug readout of what the text field tells the keyboard (field types only, nothing
    /// typed): checks whether a missing `documentIdentifier` marks Safari private tabs.
    func showFieldReadout() {
        guard !spikeLabel.isHidden else { return }
        guard Self.readoutPage == .decoder else {
            showLearningReadout()
            return
        }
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
            "type " + ((proxy.textContentType ?? nil)?.rawValue ?? "none"),
            "autocorrect " + autocorrect,
            isPrivateModeOn ? "private" : "normal",
            "smart -\(Self.traitName(proxy.smartDashesType?.rawValue))"
                + " \"\(Self.traitName(proxy.smartQuotesType?.rawValue))",
            "look \(Self.styleName(traitCollection.userInterfaceStyle))"
                + "/\(Self.styleName(view.window?.traitCollection.userInterfaceStyle))"
                + "/\(Self.styleName(view.window?.windowScene?.screen.traitCollection.userInterfaceStyle))"
                + " field \(proxy.keyboardAppearance.map { "\($0.rawValue)" } ?? "-") → \(theme.name)",
        ].joined(separator: " · ")
    }

    /// A smart-punctuation trait: d(efault), n(o), y(es).
    private static func traitName(_ raw: Int?) -> String {
        switch raw {
        case 0: "d"
        case 1: "n"
        case 2: "y"
        default: "-"
        }
    }

    /// Tap: next page. Long press: back to the suggestions bar (as on the settings button).
    private func addReadoutGestures() {
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(decoderReadoutLongPressed(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(switchReadoutPage))
        tap.require(toFail: longPress)
        spikeLabel.addGestureRecognizer(longPress)
        spikeLabel.addGestureRecognizer(tap)
    }

    private static func styleName(_ style: UIUserInterfaceStyle?) -> String {
        switch style {
        case .dark: "dark"
        case .light: "light"
        case .unspecified: "unspec"
        default: "-"
        }
    }

    func updateSpikeLabel(word: String?) {
        guard Self.readoutPage == .decoder else {
            showLearningReadout()
            return
        }
        guard let timing = futoDecoder?.lastTiming else { return }
        spikeLabel.text = String(
            format: "%@ · %.1f ms (nn %.1f, search %.1f, lm %.1f) · %.1f MB · avail %.0f",
            word ?? "–", timing.total, timing.inference, timing.search, timing.context,
            MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()
        )
    }

    @objc private func switchReadoutPage() {
        Self.readoutPage = switch Self.readoutPage {
        case .decoder: .tuning
        case .tuning: .adaptation
        case .adaptation: .decoder
        }
        showFieldReadout()
    }

    private func showLearningReadout() {
        if Self.readoutPage == .tuning {
            showTuningReadout()
        } else {
            showAdaptationReadout()
        }
    }

    /// Two lines: touch calibration (largest and mean offset in keys, → right ↓ down) and
    /// whether it's in use, then the held-out check.
    func showAdaptationReadout() {
        guard !spikeLabel.isHidden else { return }
        guard let outcome = Self.swipeAdaptation else {
            spikeLabel.text = "touch: none yet · \(Self.swipeSampleCount ?? 0) kept "
                + "(needs \(SwipePersonalizer.minimumSamples))"
            return
        }
        let state = outcome.calibration == nil ? "not kept"
            : futoDecoder?.touchCalibration != nil ? "in use" : "not applied"
        spikeLabel.text = String(
            format: "touch: max %.2f keys, mean →%.2f ↓%.2f · %@\n"
                + "test %d/%d right (plain %d) · %d new words · %d swipes, %d words",
            outcome.calibrationLargestOffset, outcome.calibrationMeanOffset[0], outcome.calibrationMeanOffset[1],
            state, outcome.heldOutCorrectCalibrated, outcome.heldOutCount, outcome.heldOutCorrectPlain,
            outcome.heldOutWords ?? 0, outcome.sampleCount, outcome.distinctWords ?? 0
        )
    }

    /// Two lines, mid-sentence then sentence starts: each weight as FUTO's value → the tuned
    /// one (one number if unchanged), then held-out swipes right with the tuned and standard
    /// weights. "in use" only while the decoder is actually applying them.
    func showTuningReadout() {
        guard !spikeLabel.isHidden else { return }
        let count = Self.swipeSampleCount ?? 0
        guard keyboardView.settings.swipeTuningEnabled else {
            spikeLabel.text = "tuning: Adapt to my swiping is off · \(count) kept"
            return
        }
        guard let tuning = Self.swipeTuning else {
            spikeLabel.text = "tuning: none yet · \(count) kept (needs \(SwipeTuner.minimumSamples) of a kind)"
            return
        }
        let next = max(Self.swipesPerRetune - Self.swipesSinceTuning, 0)
        spikeLabel.text = [
            tuningLine("mid", tuning.withContext, kindCount: tuning.withContextCount, defaults: .withContextModel),
            tuningLine("start", tuning.encoderOnly, kindCount: tuning.encoderOnlyCount, defaults: .encoderOnly)
                + " · tuned at \(tuning.sampleCount), now \(count), next in \(next)",
        ].joined(separator: "\n")
    }

    /// One kind's line of the tuning readout.
    private func tuningLine(
        _ name: String, _ outcome: SwipeTuner.Outcome?, kindCount: Int?, defaults: SwipeWeights
    ) -> String {
        guard let outcome else {
            let have = kindCount.map { "\($0)" } ?? "<"
            return "\(name): \(have)/\(SwipeTuner.minimumSamples) swipes to tune"
        }
        let tuned = outcome.weights ?? defaults
        func weight(_ symbol: String, _ keyPath: KeyPath<SwipeWeights, Double>, _ format: String) -> String {
            let before = String(format: format, defaults[keyPath: keyPath])
            let after = String(format: format, tuned[keyPath: keyPath])
            return before == after ? "\(symbol) \(after)" : "\(symbol) \(before)→\(after)"
        }
        var parts = [
            weight("γ", \.gamma, "%.2f"), weight("λ", \.lambda, "%.4f"), weight("β", \.beta, "%.2f"),
        ]
        if defaults == .withContextModel {
            parts.append(weight("α", \.alpha, "%.2f"))
        }
        let applied = futoDecoder?.personalWeights != nil
        let result = outcome.weights == nil ? "kept FUTO" : (applied ? "in use" : "not applied")
        let test = "test \(outcome.heldOutCorrectAfter)/\(outcome.heldOutCount)"
            + " (FUTO \(outcome.heldOutCorrectBefore))"
        return "\(name): " + parts.joined(separator: " ") + " · \(test) · \(result)"
    }
}
