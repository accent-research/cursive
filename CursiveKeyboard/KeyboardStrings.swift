import CursiveKeyboardKit
import Foundation

nonisolated enum KeyboardStrings {
    static let baseBundle = Bundle(for: KeyboardViewController.self)
    static var bundle: Bundle { KeyboardKitStrings.localizedBundle(for: baseBundle) }
}
