import CursiveKeyboardKit
import UIKit

/// The swipe decoder, loaded once per keyboard process, and the debug readout that can
/// replace the suggestions bar (split from `KeyboardViewController+Suggestions.swift`).
extension KeyboardViewController {
    // MARK: - Swipe decoder

    static let readoutKey = "showDecoderReadout"

    /// The decoder and models, loaded once per keyboard process (see `setUpDecoder`).
    static var sharedDecoder: (decoder: FUTOSwipeDecoder, readout: String)?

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
