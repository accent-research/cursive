import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    // MARK: - Settings button

    /// Opens the keyboard's own settings panel (private mode, learned words, swipe learning).
    func setUpSettingsButton() {
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.accessibilityIdentifier = "keyboardSettings"
        settingsButton.accessibilityLabel = "Keyboard settings"
        settingsButton.accessibilityHint = "Long-press to show the decoder's timing readout."
        settingsButton.addAction(UIAction { [weak self] _ in self?.showPanel() }, for: .touchUpInside)
        topBar.addSubview(settingsButton)
        NSLayoutConstraint.activate([
            settingsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 40),
            settingsButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        // Long press: show or hide the decoder's debug readout instead of the suggestions.
        settingsButton.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(decoderReadoutLongPressed(_:))
        ))
        updateSettingsButton()
    }

    @objc func decoderReadoutLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        setDecoderReadoutShown(spikeLabel.isHidden)
    }

    /// The debug readout in place of the suggestions bar, or the bar back. Long-pressing the
    /// settings button or the readout itself switches (the readout's long press was missing,
    /// user report 2026-11-12).
    func setDecoderReadoutShown(_ show: Bool) {
        UserDefaults.standard.set(show, forKey: Self.readoutKey)
        spikeLabel.isHidden = !show
        suggestionBar.isHidden = show
        showFieldReadout()
    }

    /// Puts the keyboard away (the hide button in the settings panel).
    func hideKeyboard() {
        panel.isHidden = true
        #if DEBUG
            if let testEnvironment {
                testEnvironment.keyboardHidden = true
                return
            }
        #endif
        dismissKeyboard()
    }

    /// The button's icon also shows private mode (eye crossed out).
    func updateSettingsButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        let name = isPrivateModeOn ? "eye.slash" : "slider.horizontal.3"
        // The emoji search's copy, at the end of its results row (it takes the bar's place).
        for button in [settingsButton, emojiSearchView?.settingsButton, emojiPicker?.settingsButton]
            .compactMap(\.self)
        {
            button.setImage(UIImage(systemName: name, withConfiguration: config), for: .normal)
            button.tintColor = theme.barText
            button.accessibilityLabel = "Keyboard settings"
            button.accessibilityValue = isPrivateModeOn ? "Private mode on" : nil
        }
    }

    /// The bar shows nothing worked out from the text: no echo of the word being typed or its
    /// completions, no next-word predictions, no recalled swipes. In sensitive fields and in
    /// private mode switched on in the panel (user, 2026-11-12: words typed in manual private
    /// mode, e.g. a password in a remote-desktop app, were echoed in the bar).
    /// Also while the field doesn't show its text (what it reports isn't what was typed), and
    /// where the field turns autocorrection off, as the system keyboard does (user,
    /// 2026-11-17: in Termius, Ctrl then "w" showed "w" in the bar). A swipe's alternatives stay.
    var hidesTypedText: Bool {
        isPrivateModeOn || isFieldBlind || textDocumentProxy.autocorrectionType == .no
    }

    /// Fields where nothing may be learned or logged (private mode in `docs/requirements.md`).
    var isSensitiveField: Bool {
        let proxy = textDocumentProxy
        if proxy.isSecureTextEntry == true {
            return true
        }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .numbersAndPunctuation, .decimalPad,
             .namePhonePad, .asciiCapableNumberPad, .webSearch:
            return true
        default:
            break
        }
        let sensitiveTypes: Set<UITextContentType> = [
            .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .username, .password,
            .newPassword, .emailAddress,
        ]
        // `UITextContentType!` behind an optional protocol member: flatten it, or a field that
        // reports no type at all traps (found by the unit tests' fake field, 2026-11-11).
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        return contentType.map { sensitiveTypes.contains($0) } ?? false
    }
}
