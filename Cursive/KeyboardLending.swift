import CursiveKeyboardKit
import Foundation

// Moved out of `LayoutPractice.swift` for SwiftLint's size limits (2026-11-28).

/// Practice borrows the keyboard: the layout being practised while a level is open, the user's
/// own again when practice is left or the app goes to the background (user, 2026-11-25). Held by
/// the learning page so it outlives a practice page SwiftUI redraws: it can report that page gone
/// and back at once (play-testing, 2026-11-25: after a star, "Faster timer" opened with QWERTY),
/// so the practice page gives the keyboard back only if it's still gone a moment later.
///
/// The user's own layout is also kept on disk while it's lent (2026-11-25: an app closed for good
/// during practice never got to give it back), and `restoreLeftOver` puts it back at launch.
nonisolated final class KeyboardLending {
    static let key = "practiceLentFrom"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var ownLayout: LetterLayout? {
        get { defaults.string(forKey: Self.key).flatMap(LetterLayout.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: Self.key) }
    }

    /// Returns whether the layout had to change.
    @discardableResult
    func borrow(_ settings: inout KeyboardSettings, for layout: LetterLayout) -> Bool {
        guard settings.letterLayout != layout else { return false }
        if ownLayout == nil {
            ownLayout = settings.letterLayout
        }
        settings.letterLayout = layout
        return true
    }

    func giveBack(_ settings: inout KeyboardSettings) {
        guard let own = ownLayout else { return }
        settings.letterLayout = own
        ownLayout = nil
    }

    /// At launch: a layout still lent from a practice the app didn't get to finish goes back,
    /// and a practice hint left behind is removed.
    static func restoreLeftOver(_ settings: inout KeyboardSettings, defaults: UserDefaults = .standard) {
        KeyboardLending(defaults: defaults).giveBack(&settings)
        PracticeHint.write(nil)
    }
}
