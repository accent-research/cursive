import CoreML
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
    static var sharedDecoder: (decoder: SwipeDecoderEngine, readout: String)?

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
        // at once instead of after model loading (device, 2026-11-11).
        if let shared = Self.sharedDecoder {
            decoderEngine = shared.decoder
            keyboardView.swipeDecoder = shared.decoder
            spikeLabel.text = shared.readout + " · reused"
            return
        }
        // First keyboard in this process: load in the background (Core ML compiles the encoder
        // after a reboot, ~800 ms), with `PendingSwipeDecoder` holding any swipe meanwhile.
        NotificationCenter.default.addObserver(
            forName: Self.decoderReadyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.adoptSharedDecoder() }
        }
        keyboardView.swipeDecoder = Self.pendingDecoder
        spikeLabel.text = "loading models…"
        guard !Self.isLoadingDecoder else { return }
        Self.isLoadingDecoder = true
        let pending = Self.pendingDecoder
        Task.detached(priority: .userInitiated) {
            let before = MemoryFootprint.megabytes()
            let start = ProcessInfo.processInfo.systemUptime
            let bundle = Bundle.main
            let lexicon = bundle.url(forResource: "en-US", withExtension: "lexicon").flatMap { Lexicon(contentsOf: $0) }
            let contextModel = lexicon.flatMap { lexicon in
                bundle.url(forResource: "en-US", withExtension: "ngram").flatMap { NGramModel(contentsOf: $0, lexicon: lexicon) }
            }
            let encoder = bundle.url(forResource: "CursiveEncoder", withExtension: "mlmodelc")
                .flatMap { CoreMLSwipeEncoder(compiledModelURL: $0) }
            let engine = lexicon.flatMap { lexicon in
                encoder.map { SwipeDecoderEngine(encoder: $0, lexicon: lexicon, contextModel: contextModel) }
            }
            let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
            SwipeSignposts.event("ModelsLoad", milliseconds: loadMs)
            pending.finish(with: engine)
            let readout = engine == nil
                ? (lexicon == nil ? "No lexicon (stub decoder)" : "Swipe model not loaded (stub decoder)")
                : String(
                    format: "load %.0f ms%@ · %.1f→%.1f MB · avail %.0f MB", loadMs,
                    contextModel == nil ? " (no context model)" : "", before, MemoryFootprint.megabytes(),
                    MemoryFootprint.availableMegabytes()
                )
            await MainActor.run {
                if let engine {
                    Self.sharedDecoder = (engine, readout)
                }
                Self.isLoadingDecoder = false
                Self.loadReadout = readout
                NotificationCenter.default.post(name: Self.decoderReadyNotification, object: nil)
            }
        }
    }

    static var isReloadingEncoder = false

    /// Applies `KeyboardSettings.neuralEngineEnabled`: reloads the same model for the other
    /// compute units in the background and swaps it in; swipes meanwhile use the current one.
    func updateComputeUnits(_ engine: SwipeDecoderEngine) {
        let wanted: MLComputeUnits = keyboardView.settings.neuralEngineEnabled ? .all : .cpuOnly
        guard engine.encoderComputeUnits != wanted, !Self.isReloadingEncoder,
              let url = Bundle.main.url(forResource: "CursiveEncoder", withExtension: "mlmodelc")
        else { return }
        Self.isReloadingEncoder = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            let encoder = CoreMLSwipeEncoder(compiledModelURL: url, computeUnits: wanted)
            SwipeSignposts.event("EncoderReload", milliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000)
            if let encoder {
                engine.replaceEncoder(encoder)
            }
            await MainActor.run {
                Self.isReloadingEncoder = false
                // The setting may have flipped back meanwhile.
                self?.updateComputeUnits(engine)
            }
        }
    }

    static let decoderReadyNotification = Notification.Name("CursiveDecoderReady")
    static let pendingDecoder = PendingSwipeDecoder()
    static var isLoadingDecoder = false
    static var loadReadout = ""

    /// Takes over the decoder the background load produced (every keyboard controller of the
    /// process that was waiting for it).
    func adoptSharedDecoder() {
        guard decoderEngine == nil else { return }
        if let shared = Self.sharedDecoder {
            decoderEngine = shared.decoder
            keyboardView.swipeDecoder = shared.decoder
            applyLearningSettings()
            reloadPersonalDictionaryIfChanged()
        }
        if !spikeLabel.isHidden {
            spikeLabel.text = Self.loadReadout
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
        guard let timing = decoderEngine?.lastTiming else { return }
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
            : decoderEngine?.touchCalibration != nil ? "in use" : "not applied"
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
        let applied = decoderEngine?.personalWeights != nil
        let result = outcome.weights == nil ? "kept FUTO" : (applied ? "in use" : "not applied")
        let test = "test \(outcome.heldOutCorrectAfter)/\(outcome.heldOutCount)"
            + " (FUTO \(outcome.heldOutCorrectBefore))"
        return "\(name): " + parts.joined(separator: " ") + " · \(test) · \(result)"
    }
}
