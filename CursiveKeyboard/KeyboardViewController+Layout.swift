import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    override func viewWillLayoutSubviews() {
        keyboardView.showGlobe = needsInputModeSwitchKey
        let isLandscape = traitCollection.verticalSizeClass == .compact
        // The iPad's full-width keyboard; its floating keyboard is phone-sized (compact width)
        // and lays out like the iPhone's.
        let isPad = traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .regular
        // The iPhone Duo unfolded: an iPhone with a screen no iPhone otherwise has (every other
        // one is under 450 pt on its short side). It can have the split keyboard in either
        // orientation, each set on its own.
        let screen = view.window?.windowScene?.screen.bounds.size ?? .zero
        let isWideScreen = traitCollection.userInterfaceIdiom == .phone
            && min(screen.width, screen.height) >= Self.wideScreenMinimum
        isWideLandscape = isWideScreen && screen.width > screen.height
        keyboardView.isWideScreen = isWideScreen
        keyboardView.isDuoOuterScreen = KeyboardSettings.isDuoOuterScreen(
            isPhone: traitCollection.userInterfaceIdiom == .phone, screen: screen
        )
        let wideSetting = wideScreenKeys(isLandscape: isWideLandscape)
        let wideSplit = Self.usesWideSplit(
            isWideScreen: isWideScreen,
            isLandscape: isWideLandscape,
            setting: splitOverride(basis: wideSplitBasis).map { $0 ? .split : .fullWidth } ?? wideSetting,
            isPartlyFolded: keyboardView.foldGap != nil
        )
        // The iPad's floating keyboard: its frame has rounded top corners and the keys' square
        // ones showed past them (user's screenshots, iPad Air, 2026-11-14). The system's own
        // row (globe, dictation) sits below the keys, so only the top two are rounded.
        let isFloating = traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .compact
        if let inputView, inputView.layer.masksToBounds != isFloating {
            inputView.layer.cornerRadius = isFloating ? Self.floatingCornerRadius : 0
            inputView.layer.cornerCurve = .continuous
            inputView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            inputView.layer.masksToBounds = isFloating
        }
        keyboardView.hasDismissKey = isPad
        panel.showsHideKeyboardButton = !isPad
        isSplitSlot = isPad || isWideScreen
        keyboardView
            .padKeyWidth = isPad ? padKeyWidth(app: keyboardView.settings.padKeyWidth) : (wideSplit ? .split : nil)
        let extra = isPanelSearching ? Self.searchRoom(isLandscape: isLandscape)
            : isEmojiSearching ? EmojiSearchView.height : 0
        let height = KeyboardView.preferredHeight(
            isLandscape: isLandscape, layout: keyboardView.letterLayout,
            scale: keyboardView.settings.keyboardHeight, isPad: isPad,
            isSplit: (isPad && keyboardView.padKeyWidth == .split) || wideSplit
        ) + extra
        topBarTop?.constant = extra
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
        // One-handed doesn't apply in landscape, on the iPad, or on the Duo's inner screen; on
        // the iPad and the Duo's inner screen the same button splits the keys instead.
        panel.oneHandedButton.isHidden = !isSplitSlot && (isLandscape || isWideScreen)
        updateOneHandedButton()
        super.viewWillLayoutSubviews()
    }

    /// The floating keyboard's corner radius (estimated; not published by Apple).
    static let floatingCornerRadius: CGFloat = 20

    /// The Duo's inner screen: split as set in the app for the orientation; in landscape
    /// always split while partly folded, like Apple's keyboard (user, 2026-11-14, from a video
    /// of it). Portrait split is the user's choice (2026-11-16: 669 pt is too wide for one
    /// thumb); partly folded in portrait keeps its setting.
    static func usesWideSplit(
        isWideScreen: Bool, isLandscape: Bool, setting: WideScreenKeys, isPartlyFolded: Bool
    ) -> Bool {
        isWideScreen && (setting == .split || (isLandscape && isPartlyFolded))
    }

    /// Short side of the screen above which an iPhone counts as wide (the Duo's inner screen is
    /// 669 pt; other iPhones are at most 440).
    static let wideScreenMinimum: CGFloat = 600
}
