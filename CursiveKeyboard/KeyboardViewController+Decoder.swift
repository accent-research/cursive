import CoreML
import CursiveKeyboardKit
import UIKit

/// The swipe decoder, loaded once per keyboard process, and the debug readout that can
/// replace the suggestions bar (split from `KeyboardViewController+Suggestions.swift`).
extension KeyboardViewController {
    // MARK: - Swipe decoder

    static let readoutKey = "showDecoderReadout"

    struct SharedDecoder {
        var decoder: SwipeDecoderEngine
        var readout: String
        var language: KeyboardLanguage
    }

    /// The decoder and models, loaded once per keyboard process (see `setUpDecoder`).
    static var sharedDecoder: SharedDecoder?
    /// Single-resident neural context model cache; evicts the previous language before loading
    /// another so active dirty memory stays flat across language switches.
    nonisolated final class NeuralModelCache: @unchecked Sendable {
        private let lock = NSLock()
        private var resident: (key: String, model: NeuralContextModel)?

        var residentKey: String? {
            lock.lock()
            defer { lock.unlock() }
            return resident?.key
        }

        func model(for key: String, modelURL: URL, vocabularyURL: URL) -> NeuralContextModel? {
            lock.lock()
            defer { lock.unlock() }
            if let resident, resident.key == key {
                return resident.model
            }
            // Release prior language's model BEFORE loading the replacement to stay single-resident.
            resident = nil
            guard let loaded = NeuralContextModel(compiledModelURL: modelURL, vocabularyURL: vocabularyURL) else {
                return nil
            }
            resident = (key, loaded)
            return loaded
        }

        func evict() {
            lock.lock()
            resident = nil
            lock.unlock()
        }
    }

    nonisolated static let sharedNeuralModelCache = NeuralModelCache()

    func setUpDecoder() {
        setUpReadout()
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMemoryWarning() }
        }
        // iOS creates a new keyboard controller at many app and field switches while the
        // process (and the models it loaded) stays alive: reuse them, so the keys appear
        // at once instead of after model loading (device, 2026-11-11).
        if !isTesting, let shared = Self.sharedDecoder {
            decoderEngine = shared.decoder
            decoderLanguage = shared.language
            keyboardView.swipeDecoder = shared.decoder
            keyboardView.decodesInBackground = true
            spikeLabel.text = shared.readout + " · reused"
            return
        }
        // First keyboard in this process: hold any immediate swipe in `PendingSwipeDecoder`
        // until `startDecoderLoad()` runs after the keys appear.
        decoderObserver = NotificationCenter.default.addObserver(
            forName: Self.decoderReadyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.adoptSharedDecoder() }
        }
        keyboardView.swipeDecoder = Self.pendingDecoder
        keyboardView.decodesInBackground = true
        spikeLabel.text = "loading models…"
    }

    /// Starts loading the bundled models off the main thread once the first frame has appeared
    /// (roadmap 3.1: avoids Core ML warm-up and vocabulary allocation contending with layout).
    func startDecoderLoad() {
        #if DEBUG
            if testEnvironment != nil {
                return
            }
        #endif
        guard Self.sharedDecoder == nil, !Self.isLoadingDecoder else { return }
        Self.isLoadingDecoder = true
        let pending = Self.pendingDecoder
        let initialLanguage = activeLanguage
        let bundle = resourceBundle
        let container = languagePacksContainerURL
        Task.detached(priority: .userInitiated) {
            StartupSignposts.mark("models loading")
            let (engine, readout) = Self.loadModels(for: initialLanguage, bundle: bundle, container: container)
            StartupSignposts.mark("models loaded")
            pending.finish(with: engine)
            await MainActor.run {
                if let engine {
                    let personal = Array(Self.sharedBackgroundIO.learnedWords.personalWords)
                    if !personal.isEmpty {
                        engine.setPersonalWords(personal)
                    }
                    let packs = Self.sharedBackgroundIO.dictionaryPackLexicons
                    if !packs.isEmpty {
                        engine.setDictionaryPackLexicons(packs)
                    }
                    let supplementary = Self.sharedBackgroundIO.supplementaryLexicon.words
                    if !supplementary.isEmpty {
                        engine.setSupplementaryWords(supplementary)
                    }
                    Self.sharedDecoder = SharedDecoder(decoder: engine, readout: readout, language: initialLanguage)
                }
                Self.isLoadingDecoder = false
                Self.loadReadout = readout
                NotificationCenter.default.post(name: Self.decoderReadyNotification, object: nil)
            }
            // The keyboard works with the n-gram table from here; the neural model joins when
            // it has loaded (~0.2 s on the phone; 2026-11-25).
            if let engine, let note = Self.addNeuralModel(
                to: engine, language: initialLanguage, bundle: bundle, container: container
            ) {
                StartupSignposts.mark("neural model loaded")
                await MainActor.run {
                    let full = readout + note
                    if let shared = Self.sharedDecoder, shared.decoder === engine {
                        Self.sharedDecoder = SharedDecoder(decoder: engine, readout: full, language: shared.language)
                    }
                    Self.loadReadout = full
                }
            }
        }
    }

    /// Drops transient caches under memory pressure so iOS is less likely to jetsam the
    /// keyboard process (roadmap 3.1).
    func handleMemoryWarning() {
        decoderEngine?.contextModel?.clearCache()
        decoderEngine?.lexicon.clearTransientCaches()
        Self.sharedDecoder?.decoder.contextModel?.clearCache()
        Self.sharedDecoder?.decoder.lexicon.clearTransientCaches()
        suggestedLessCache = SuggestedLessCache()
        if !isEmojiPickerShown, !isEmojiSearching {
            Self.sharedEmojiCatalog = nil
        }
        Self.sharedOffensiveWords = nil
        Self.sharedOffensiveWordsByScope.removeAll()
    }

    /// The neural context model's share of the blend, fitted on the evaluations (2026-11-24,
    /// `docs/decisions.md`: the 128-wide model, best for swipes and autocorrect together at 0.5;
    /// 2026-11-25, on trial: the 256-wide 4-layer model, best at 0.7).
    nonisolated static let neuralContextWeight: Float = 0.7

    /// Loads the dictionary, the context model and the encoder for `language` (off the main
    /// thread), with the readout's line about it.
    nonisolated static func loadModels(
        for language: KeyboardLanguage = .enUS,
        bundle: Bundle = .main,
        container: URL? = LanguagePackStore.defaultContainerURL()
    ) -> (SwipeDecoderEngine?, String) {
        let before = MemoryFootprint.megabytes()
        let start = ProcessInfo.processInfo.systemUptime
        let resources = LanguagePackStore.resolveResources(for: language, bundle: bundle, container: container)
        let lexicon = resources.flatMap { Lexicon(contentsOf: $0.lexiconURL) }
        let ngram = lexicon.flatMap { lexicon in
            resources?.ngramURL.flatMap { NGramModel(contentsOf: $0, lexicon: lexicon) }
        }
        // The neural context model joins later (`addNeuralModel`).
        let contextModel: (any ContextModel)? = ngram
        let encoder = bundle.url(forResource: "CursiveEncoder", withExtension: "mlmodelc")
            .flatMap { CoreMLSwipeEncoder(compiledModelURL: $0) }
        let engine = lexicon.flatMap { lexicon in
            encoder.map { SwipeDecoderEngine(encoder: $0, lexicon: lexicon, contextModel: contextModel) }
        }
        if let engine, let lexicon, let connURL = resources?.connectionURL {
            engine.japaneseConnectionMatrix = JapaneseConnectionMatrix(
                contentsOf: connURL, expectedEntries: lexicon.entryCount
            )
        }
        if let engine, let pairURL = resources?.transliteratorURL {
            engine.devanagariTransliterator = DevanagariPairTransliterator(contentsOf: pairURL)
        }
        let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        SwipeSignposts.event("ModelsLoad", milliseconds: loadMs)
        let readout = engine == nil
            ? (lexicon == nil ? "No lexicon (stub decoder)" : "Swipe model not loaded (stub decoder)")
            : String(
                format: "load %.0f ms%@ · %.1f→%.1f MB · avail %.0f MB", loadMs,
                contextModel == nil ? " (no context model)" : "", before,
                MemoryFootprint.megabytes(),
                MemoryFootprint.availableMegabytes()
            )
        return (engine, readout)
    }

    /// Loads the active language's neural context model (bundled English or per-pack `.mlmodelc`
    /// + `.cvoc`) and blends it into `engine`'s n-gram table, evicting any prior language first.
    nonisolated static func resolveNeuralModel(
        for resources: LanguagePackStore.Resources,
        bundle: Bundle = .main
    ) -> NeuralContextModel? {
        if resources.usesEnglishNeuralLM {
            guard let model = bundle.url(forResource: "CursiveContext", withExtension: "mlmodelc"),
                  let vocabulary = bundle.url(forResource: "CursiveContext-vocab", withExtension: "txt")
            else {
                sharedNeuralModelCache.evict()
                return nil
            }
            return sharedNeuralModelCache.model(for: "en", modelURL: model, vocabularyURL: vocabulary)
        }
        guard let model = resources.neuralModelURL, let vocabulary = resources.neuralVocabURL else {
            sharedNeuralModelCache.evict()
            return nil
        }
        return sharedNeuralModelCache.model(
            for: resources.language.rawValue, modelURL: model, vocabularyURL: vocabulary
        )
    }

    nonisolated static func addNeuralModel(
        to engine: SwipeDecoderEngine,
        language: KeyboardLanguage = .enUS,
        bundle: Bundle = .main,
        container: URL? = LanguagePackStore.defaultContainerURL()
    ) -> String? {
        let start = ProcessInfo.processInfo.systemUptime
        guard let ngram = engine.contextModel as? NGramModel,
              let resources = LanguagePackStore.resolveResources(for: language, bundle: bundle, container: container),
              let neural = resolveNeuralModel(for: resources, bundle: bundle)
        else { return nil }
        engine.contextModel = BlendedContextModel(ngram: ngram, neural: neural, weight: Self.neuralContextWeight)
        return String(format: " · neural +%.0f ms", (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    /// The debug readout in the top bar, in place of the suggestions when it's on.
    /// Development builds only (user, 2026-11-21: "not have it in release builds for
    /// tidiness"): in Release the label stays hidden and out of the view, and nothing updates it.
    private func setUpReadout() {
        #if DEBUG
            setUpDebugReadout()
        #else
            spikeLabel.isHidden = true
        #endif
    }

    #if DEBUG
    private func setUpDebugReadout() {
        spikeLabel.isHidden = !keyboardDefaults.bool(forKey: Self.readoutKey)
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
            spikeLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
        ])
    }
    #endif

    static let decoderReadyNotification = Notification.Name("CursiveDecoderReady")
    static let pendingDecoder = PendingSwipeDecoder()
    static var isLoadingDecoder = false
    static var loadReadout = ""

    /// Takes over the decoder the background load produced (every keyboard controller of the
    /// process that was waiting for it).
    func adoptSharedDecoder() {
        guard decoderEngine == nil else { return }
        if !isTesting, let shared = Self.sharedDecoder {
            decoderEngine = shared.decoder
            decoderLanguage = shared.language
            keyboardView.swipeDecoder = shared.decoder
            keyboardView.decodesInBackground = true
            swapDecoderIfNeeded(for: activeLanguage)
            let personal = Array(backgroundIO.learnedWords.personalWords)
            if !personal.isEmpty {
                shared.decoder.setPersonalWords(personal)
            }
            let supplementary = backgroundIO.supplementaryLexicon.words
            if !supplementary.isEmpty {
                shared.decoder.setSupplementaryWords(supplementary)
            }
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
        // What auto-capitalisation goes by (user report, 2026-11-19: no capital after a period in
        // Slack): the field's setting, and the last characters the keyboard sees before the
        // cursor (on screen only; spaces as ␣, a line break as ⏎, nothing reported as ∅).
        let caps = switch proxy.autocapitalizationType ?? .sentences {
        case .none: "none"
        case .words: "words"
        case .sentences: "sentences"
        case .allCharacters: "all"
        @unknown default: "?"
        }
        let tail = proxy.documentContextBeforeInput.map {
            String($0.suffix(4)).replacingOccurrences(of: " ", with: "␣").replacingOccurrences(of: "\n", with: "⏎")
        } ?? "∅"
        // The last decode and memory lead, since this replaces the swipe's own line as soon as
        // the word goes in (user, 2026-11-24: "Memory readout doesn't seem to be in the debug
        // readout anymore").
        let decode = decoderEngine?.lastTiming.map { String(format: "%.1f ms", $0.total) } ?? "–"
        spikeLabel.text = [
            String(format: "%.1f MB · avail %.0f", MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()),
            "decode " + decode,
            "caps " + caps + " sees \"" + tail + "\"",
            "id " + (currentDocumentIdentifier == nil ? "NONE" : "yes"),
            "kb " + keyboard,
            "type " + ((proxy.textContentType ?? nil)?.rawValue ?? "none"),
            "autocorrect " + autocorrect,
            isPrivateModeOn ? "private" : isFieldBlind ? "blind" : "normal",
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

    /// Long press: back to the suggestions bar (as on the settings button).
    private func addReadoutGestures() {
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(decoderReadoutLongPressed(_:)))
        spikeLabel.addGestureRecognizer(longPress)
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
        guard !spikeLabel.isHidden, let timing = decoderEngine?.lastTiming else { return }
        spikeLabel.text = String(
            format: "%@ · %.1f ms (nn %.1f, search %.1f, lm %.1f) · %.1f MB · avail %.0f",
            word ?? "–", timing.total, timing.inference, timing.search, timing.context,
            MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()
        )
    }
}
