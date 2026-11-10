import UIKit

/// Colors for the keyboard. The editable theme system comes later; for now this holds the
/// default preset (dark background, yellow text) from `docs/requirements.md`.
public struct KeyboardTheme: Sendable {
    public let background: UIColor
    public let keyFill: UIColor
    public let specialKeyFill: UIColor
    public let pressedFill: UIColor
    public let keyText: UIColor
    public let barText: UIColor
    /// The swipe trail; amber, like the app icon's C.
    public let swipeTrail: UIColor

    public static let darkYellow = KeyboardTheme(
        background: UIColor(white: 0.07, alpha: 1),
        keyFill: UIColor(white: 0.18, alpha: 1),
        specialKeyFill: UIColor(white: 0.12, alpha: 1),
        pressedFill: UIColor(white: 0.32, alpha: 1),
        keyText: UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1),
        barText: UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 0.7),
        swipeTrail: UIColor(red: 1.0, green: 0.7, blue: 0.2, alpha: 1) // #FFB333
    )
}
