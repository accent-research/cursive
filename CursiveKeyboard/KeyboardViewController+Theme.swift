import CursiveKeyboardKit
import UIKit

/// The keyboard's colors: the app's Light or Dark Mode theme (see `ThemeLibrary`).
extension KeyboardViewController {
    /// Picks the Light or Dark Mode theme from the keyboard's traits. Not from the field's
    /// `keyboardAppearance`: on the iPhone it reported light (2) in Dark Mode while the
    /// traits said dark (device, 2026-11-11), so it can't be trusted.
    func updateTheme() {
        let base = themeLibrary.theme(isDark: traitCollection.userInterfaceStyle == .dark)
        let highContrast = isHighContrastEnabled
        theme = base.adaptedForAccessibility(
            highContrast: highContrast, reduceTransparency: isReduceTransparencyEnabled
        )
        if isViewLoaded {
            keyboardView.showsHighContrastBorders = highContrast
        }
    }

    func applyTheme() {
        guard isViewLoaded else { return }
        // Apple's colour follows the iPhone's appearance, not the theme's (the root's traits).
        backgroundView.backgroundColor = theme.rootBackground.resolvedColor(with: traitCollection)
        inputView?.backgroundColor = nil
        view.setNeedsLayout() // the corners follow the background (`+Layout.swift`)
        keyboardView.theme = theme
        keyboardView.showsHighContrastBorders = isHighContrastEnabled
        suggestionBar.theme = theme
        panelIfLoaded?.theme = theme
        emojiPicker?.theme = theme
        emojiSearchView?.theme = theme
        spikeLabel.textColor = theme.barText
        // Not before the keyboard is on screen: the button asks the field whether it's
        // sensitive (calls into the app), and `reloadSettings` sets it as the keyboard appears.
        if viewIfLoaded?.window != nil {
            updateSettingsButton()
        }
        updateOneHandedButton()
        // System parts (scroll bars, swipe-action text, switches) match the theme, not the
        // iPhone. Set on the subviews: the controller's own traits must keep reporting the
        // iPhone's appearance for `updateTheme`.
        let style: UIUserInterfaceStyle = theme.isDark ? .dark : .light
        for view in [topBar, keyboardView] + (panelIfLoaded.map { [$0] } ?? []) {
            view.overrideUserInterfaceStyle = style
        }
        StartupSignposts.mark("theme applied")
    }

    /// Hides what the settings panel or the emoji picker covers: with the system background
    /// they have no opaque fill, so the keys would show through. The panel covers the bar
    /// (and the keys, unless its list is being searched); the picker covers both.
    func updateCoveredViews() {
        let panelShown = panelIfLoaded?.isHidden == false
        keyboardView.isHidden = (panelShown && !isPanelSearching) || isEmojiPickerShown
        // Emoji search takes the bar's row (its settings button moves into the results row).
        topBar.isHidden = panelShown || isEmojiPickerShown || isEmojiSearching
    }
}
