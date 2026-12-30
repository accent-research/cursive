import CursiveKeyboardKit
import UIKit

/// Debug decoder readout helpers (split from `KeyboardViewController+Decoder.swift`).
extension KeyboardViewController {
    /// The debug readout in the top bar, in place of the suggestions when it's on.
    /// Development builds only: in Release the label stays hidden and out of the view.
    func setUpReadout() {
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

    private static func traitName(_ raw: Int?) -> String {
        switch raw {
        case 0: "d"
        case 1: "n"
        case 2: "y"
        default: "-"
        }
    }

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
