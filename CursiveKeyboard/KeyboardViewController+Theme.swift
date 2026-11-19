import CursiveKeyboardKit
import UIKit

/// The keyboard's colors: the app's Light or Dark Mode theme (see `ThemeLibrary`).
extension KeyboardViewController {
    /// Picks the Light or Dark Mode theme from the keyboard's traits. Not from the field's
    /// `keyboardAppearance`: on the iPhone it reported light (2) in Dark Mode while the
    /// traits said dark (device, 2026-11-11), so it can't be trusted.
    func updateTheme() {
        theme = themeLibrary.theme(isDark: traitCollection.userInterfaceStyle == .dark)
    }

    func applyTheme() {
        guard isViewLoaded else { return }
        inputView?.backgroundColor = theme.background
        keyboardView.theme = theme
        suggestionBar.theme = theme
        panel.theme = theme
        emojiPicker?.theme = theme
        emojiSearchView?.theme = theme
        spikeLabel.textColor = theme.barText
        updateSettingsButton()
        updateOneHandedButton()
        // System parts (scroll bars, swipe-action text, switches) match the theme, not the
        // iPhone. Set on the subviews: the controller's own traits must keep reporting the
        // iPhone's appearance for `updateTheme`.
        let style: UIUserInterfaceStyle = theme.isDark ? .dark : .light
        for view in [topBar, keyboardView, panel] as [UIView] {
            view.overrideUserInterfaceStyle = style
        }
    }
}
