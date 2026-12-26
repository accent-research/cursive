import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    /// The settings button's inset from the keyboard's side: its icon then sits as far from the
    /// 20 pt rounded corner as from the top edge (iOS 26 concentricity; user, 2026-11-24: it
    /// looked too close to the corner at 6).
    static let settingsInset: CGFloat = 10.5

    // MARK: - Hand and one-handed keyboard

    func setUpHandedness() {
        // Right hand: [suggestions][settings]; left hand the mirror image.
        rightHandedTopBar = [
            settingsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -Self.settingsInset),
            suggestionBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor),
        ]
        leftHandedTopBar = [
            settingsButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: Self.settingsInset),
            suggestionBar.leadingAnchor.constraint(equalTo: settingsButton.trailingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
        ]
        // The debug readout takes the bar's place (development builds only).
        #if DEBUG
            rightHandedTopBar += [
                spikeLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
                spikeLabel.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -4),
            ]
            leftHandedTopBar += [
                spikeLabel.leadingAnchor.constraint(equalTo: settingsButton.trailingAnchor, constant: 4),
                spikeLabel.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -8),
            ]
        #endif
        NSLayoutConstraint.activate(rightHandedTopBar)
        let defaults = keyboardDefaults
        keyboardView.oneHandedSide = defaults.string(forKey: Self.oneHandedKey).flatMap(Hand.init)
        keyboardView.onOneHandedChange = { [weak self] side in
            defaults.set(side?.rawValue, forKey: Self.oneHandedKey)
            self?.updateOneHandedButton()
        }
        updateOneHandedButton()
    }

    /// The button shows the side the keys go to (or would go to), in the accent color while
    /// one-handed is on.
    func updateOneHandedButton() {
        guard let panel = panelIfLoaded else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        if isSplitSlot {
            let isSplit = keyboardView.padKeyWidth == .split
            panel.oneHandedButton.setImage(
                UIImage(
                    systemName: isSplit ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                    withConfiguration: config
                ),
                for: .normal
            )
            panel.oneHandedButton.tintColor = isSplit ? theme.swipeTrail : theme.keyText
            panel.oneHandedButton.accessibilityLabel = String(
                localized: "Split keyboard",
                bundle: KeyboardStrings.bundle
            )
            panel.oneHandedButton.accessibilityValue = isSplit
                ? String(localized: "On", bundle: KeyboardStrings.bundle)
                : String(localized: "Off", bundle: KeyboardStrings.bundle)
            return
        }
        let side = keyboardView.oneHandedSide ?? keyboardView.settings.hand
        panel.oneHandedButton.setImage(
            UIImage(systemName: "keyboard.onehanded.\(side.rawValue)", withConfiguration: config), for: .normal
        )
        let isOn = keyboardView.oneHandedSide != nil
        panel.oneHandedButton.tintColor = isOn ? theme.swipeTrail : theme.keyText
        panel.oneHandedButton.accessibilityLabel = String(
            localized: "One-handed keyboard",
            bundle: KeyboardStrings.bundle
        )
        panel.oneHandedButton.accessibilityValue = isOn
            ? String(localized: "On", bundle: KeyboardStrings.bundle)
            : String(localized: "Off", bundle: KeyboardStrings.bundle)
    }

    /// The app's hand: the settings button, the panel's buttons and return move to its side.
    func applyHand() {
        let isLeft = keyboardView.settings.hand == .left
        let panelNeedsUpdate = panelIfLoaded.map { $0.isMirrored != isLeft } ?? false
        guard keyboardView.isMirrored != isLeft || panelNeedsUpdate else { return }
        keyboardView.isMirrored = isLeft
        panelIfLoaded?.isMirrored = isLeft
        NSLayoutConstraint.deactivate(isLeft ? rightHandedTopBar : leftHandedTopBar)
        NSLayoutConstraint.activate(isLeft ? leftHandedTopBar : rightHandedTopBar)
        updateOneHandedButton()
        updateSettingsButton() // the eye goes on the bar's side
    }

    /// The app's letter layout for the active language: the keys, and the neighbours typo correction uses.
    func applyLetterLayout() {
        let layout = keyboardView.settings.layout(for: activeLanguage)
        let isPadFullWidth = keyboardView.padKeyWidth == .fullWidth && !layout.usesCompactBlockOnWideScreens
        let laidOutCentres = keyboardView.letterLayout == layout && keyboardView.padKeyWidth != .split
            ? keyboardView.laidOutKeyCentres() : nil
        TypingLayout.set(layout, isPadFullWidth: isPadFullWidth, keyCentres: laidOutCentres)
        Self.removeSwipeLearningData()
        view.setNeedsLayout() // the keyboard height setting may have changed
        guard keyboardView.letterLayout != layout else { return }
        keyboardView.letterLayout = layout
        view.setNeedsLayout()
    }

    /// The panel's split button (iPad, and the Duo's inner screen; user, 2026-11-14, portrait
    /// 2026-11-16): a shortcut for the app's setting, kept inside the keyboard (it can't change
    /// the app's settings). It holds until the app's setting changes, which then wins. The Duo
    /// in portrait keeps its choice under its own key, so each orientation keeps its own.
    static let splitOverrideKey = "splitOverride"
    static let portraitSplitOverrideKey = "splitOverridePortrait"

    /// Where the split button's choice made against `basis` is kept.
    static func splitOverrideKey(basis: String) -> String {
        basis.hasPrefix("wideportrait:") ? portraitSplitOverrideKey : splitOverrideKey
    }

    /// The split button's choice, if it was made against the app's current `basis` setting.
    func splitOverride(basis: String) -> Bool? {
        guard let stored = keyboardDefaults.dictionary(forKey: Self.splitOverrideKey(basis: basis)),
              stored["basis"] as? String == basis
        else { return nil }
        return stored["split"] as? Bool
    }

    /// The iPad's key width: the app's, or the split button's choice made against it (not
    /// split means the app's choice, or Full width when the app's is Split).
    func padKeyWidth(app: PadKeyWidth) -> PadKeyWidth {
        guard let split = splitOverride(basis: "pad:" + app.rawValue) else { return app }
        return split ? .split : (app == .split ? .fullWidth : app)
    }

    func toggleSplit() {
        let isPad = keyboardView.hasDismissKey
        let basis = isPad ? "pad:" + keyboardView.settings.padKeyWidth.rawValue : wideSplitBasis
        keyboardDefaults.set(
            ["split": keyboardView.padKeyWidth != .split, "basis": basis], forKey: Self.splitOverrideKey(basis: basis)
        )
        view.setNeedsLayout()
        view.layoutIfNeeded()
        updateOneHandedButton()
    }

    /// The top bar's button: narrow the keys toward the app's hand, or back to full width.
    func setOneHanded(_ isOn: Bool) {
        let side = isOn ? keyboardView.settings.hand : nil
        keyboardView.oneHandedSide = side
        keyboardDefaults.set(side?.rawValue, forKey: Self.oneHandedKey)
        updateOneHandedButton()
    }
}
