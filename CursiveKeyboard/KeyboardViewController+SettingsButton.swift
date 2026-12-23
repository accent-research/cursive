import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    // MARK: - Settings button

    /// Opens the keyboard's own settings panel (private mode, learned words, swipe learning).
    func setUpSettingsButton() {
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.accessibilityIdentifier = "keyboardSettings"
        settingsButton.accessibilityLabel = String(localized: "Keyboard settings", bundle: KeyboardStrings.bundle)
        #if DEBUG
            settingsButton.accessibilityHint = "Long-press to show the decoder's timing readout."
        #endif
        settingsButton.addAction(UIAction { [weak self] _ in self?.showPanel() }, for: .touchUpInside)
        topBar.addSubview(settingsButton)
        NSLayoutConstraint.activate([
            settingsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            // Wider with private mode's eye beside the icon; the suggestions give way.
            settingsButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            settingsButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        settingsButton.setContentHuggingPriority(.required, for: .horizontal)
        settingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        #if DEBUG
            // Long press: show or hide the decoder's debug readout instead of the suggestions.
            settingsButton.addGestureRecognizer(UILongPressGestureRecognizer(
                target: self, action: #selector(decoderReadoutLongPressed(_:))
            ))
        #endif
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
        keyboardDefaults.set(show, forKey: Self.readoutKey)
        spikeLabel.isHidden = !show
        suggestionBar.isHidden = show
        showFieldReadout()
    }

    /// Puts the keyboard away (the hide button in the settings panel).
    func hideKeyboard() {
        panelIfLoaded?.isHidden = true
        #if DEBUG
            if let testEnvironment {
                testEnvironment.keyboardHidden = true
                return
            }
        #endif
        dismissKeyboard()
    }

    /// The button's icon also shows private mode: a crossed-out eye beside the sliders, on the
    /// bar's side (user, 2026-11-20: the eye used to replace the sliders, so the menu looked
    /// gone).
    func updateSettingsButton() {
        let mirrored = keyboardView.isMirrored
        // The emoji search's copy, at the end of its results row (it takes the bar's place),
        // and the picker's, at the end of its search row: both on the right.
        let buttons = [(settingsButton, !mirrored), (emojiSearchView?.settingsButton, true),
                       (emojiPicker?.settingsButton, true)]
        for case let (button?, eyeFirst) in buttons {
            button.setImage(Self.settingsImage(privateMode: isPrivateModeOn, eyeFirst: eyeFirst), for: .normal)
            button.tintColor = theme.barText
            let settingsLabel = String(localized: "Keyboard settings", bundle: KeyboardStrings.bundle)
            let shortLabel = String(localized: "Settings", bundle: KeyboardStrings.bundle)
            button.accessibilityLabel = settingsLabel
            button.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([
                settingsLabel, shortLabel, "Keyboard settings", "Settings",
            ])
            button.accessibilityValue = isPrivateModeOn
                ? String(localized: "Private mode on", bundle: KeyboardStrings.bundle)
                : nil
            button.superview?.setNeedsLayout()
        }
        syncSettingsButtonShapes()
    }

    /// The sliders, with private mode's crossed-out eye beside them (`eyeFirst`: on the left).
    static func settingsImage(privateMode: Bool, eyeFirst: Bool = true) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        guard let sliders = UIImage(systemName: "slider.horizontal.3", withConfiguration: config) else { return nil }
        guard privateMode, let eye = UIImage(systemName: "eye.slash", withConfiguration: config) else { return sliders }
        let gap: CGFloat = 8
        let size = CGSize(
            width: eye.size.width + gap + sliders.size.width, height: max(eye.size.height, sliders.size.height)
        )
        let parts = eyeFirst ? [eye, sliders] : [sliders, eye]
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            var x: CGFloat = 0
            for part in parts {
                part.draw(at: CGPoint(x: x, y: (size.height - part.size.height) / 2))
                x += part.size.width + gap
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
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
            .newPassword, .emailAddress, .URL,
        ]
        // `UITextContentType!` behind an optional protocol member: flatten it, or a field that
        // reports no type at all traps (found by the unit tests' fake field, 2026-11-11).
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        return contentType.map { sensitiveTypes.contains($0) } ?? false
    }
}
