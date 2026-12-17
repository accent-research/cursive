import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    /// The keys a field asks for (user, 2026-11-26): a number pad for number, digits-only and
    /// decimal pads (with the locale's decimal separator on decimal pads), the 123 keys for
    /// numbers-and-punctuation fields, letters otherwise; web-address, email and web-search fields get
    /// their own bottom row (`FieldKeys`, user, 2026-11-28). iOS shows its own keyboard in phone
    /// fields. Chosen when the field's type changes, so ABC on the number pad (for a field that
    /// asks for the wrong pad) stays until the next field. The iPad's full-width keyboard opens
    /// the 123 keys instead of a pad, as Apple's does.
    func applyFieldLayer() {
        let type = textDocumentProxy.keyboardType ?? .default
        guard type != layerChosenFor else { return }
        layerChosenFor = type
        let view = keyboardView
        isOneShotNumbers = false
        view.fieldKeys = switch type {
        case .URL: .url
        case .emailAddress: .email
        case .webSearch: .webSearch
        default: .standard
        }
        let wide = view.padKeyWidth == .fullWidth
        switch type {
        case .numberPad, .asciiCapableNumberPad, .decimalPad:
            let decimal = type == .decimalPad ? Locale.current.decimalSeparator ?? "." : nil
            if wide { view.setLayer(.numbers) } else { view.showDigits(decimal: decimal) }
        case .numbersAndPunctuation:
            view.setLayer(.numbers)
        default:
            if view.currentLayer != .letters {
                view.setLayer(.letters)
            }
        }
    }
}
