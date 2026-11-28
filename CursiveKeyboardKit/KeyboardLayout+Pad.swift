import Foundation

/// The iPad's full-width rows. Moved out of `KeyboardLayout.swift` for SwiftLint's size limits
/// (2026-11-28).
extension KeyboardLayout {
    /// Every iPad row is this many letter widths wide, so the rows' ends line up.
    static let padRowUnits: CGFloat = 13

    /// The iPad's full-width keyboard, like the system one (user, 2026-11-13): tab and
    /// backspace beside the top row, caps lock and return beside the middle one, a shift at
    /// each end of the bottom letter row with comma and period, and 123 on both sides of the
    /// space bar with a key that hides the keyboard. The grid layouts keep their own rows
    /// (their block stays narrow on the iPad).
    static func padRows(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool, letters: LetterLayout
    ) -> [[KeySpec]] {
        padUpperRows(for: layer, letters: letters) + [padBottomRow(
            for: layer,
            showGlobe: showGlobe,
            mirrored: mirrored
        )]
    }

    private static func padBottomRow(for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool) -> [KeySpec] {
        let units = padRowUnits
        let layerKey = KeySpec(.switchLayer(layer == .letters ? .numbers : .letters), width: 1.5)
        var bottom = [layerKey]
        if showGlobe {
            bottom.append(KeySpec(.nextKeyboard, width: 1.5))
        }
        bottom.append(KeySpec(.emoji, width: 1.5))
        bottom.append(KeySpec(.space, width: units - 3 - bottom.reduce(0) { $0 + $1.width }))
        bottom += [layerKey, KeySpec(.dismissKeyboard, width: 1.5)]
        if mirrored {
            bottom.reverse()
        }
        return bottom
    }

    /// `keys` with a key each side sharing what's left of the iPad row (`leftShare` of it left).
    private static func framed(
        _ left: KeyAction, _ keys: [KeySpec], _ right: KeyAction, leftShare: CGFloat = 0.5
    ) -> [KeySpec] {
        let rest = padRowUnits - keys.reduce(0) { $0 + $1.width }
        return [KeySpec(left, width: rest * leftShare)] + keys + [KeySpec(right, width: rest * (1 - leftShare))]
    }

    private static func padUpperRows(for layer: KeyboardLayer, letters: LetterLayout) -> [[KeySpec]] {
        let units = padRowUnits
        switch layer {
        case .letters:
            let rows = letters.rowStrings
            // Comma and period after the bottom letters, unless the layout has them already
            // (Dvorak's top row).
            let punctuation = [",", "."].filter { !rows.joined().contains($0) }
            return [
                framed(.tab, KeySpec.chars(rows[0]), .backspace),
                framed(.capsLock, KeySpec.chars(rows[1]), .returnKey, leftShare: 0.45),
                framed(.shift, KeySpec.chars(rows[2]) + punctuation.map { KeySpec(.character($0)) }, .shift),
            ]
        case .numbers:
            return [
                framed(.tab, KeySpec.chars("1234567890"), .backspace),
                KeySpec.chars("-/:;()$&@\"") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.symbols), width: 2)] + KeySpec.chars(".,?!'", flexible: true)
                    + [KeySpec(.switchLayer(.symbols), width: 2)],
            ]
        case .symbols:
            return [
                framed(.tab, KeySpec.chars("[]{}#%^*+="), .backspace),
                KeySpec.chars("_\\|~<>€£¥•") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.numbers), width: 2)] + KeySpec.chars(".,?!'", flexible: true)
                    + [KeySpec(.switchLayer(.numbers), width: 2)],
            ]
        case .math:
            return [
                framed(.tab, KeySpec.chars("αβγδεθλμπσ"), .backspace),
                KeySpec.chars("τφχψωηρκνξ") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.symbols), width: 2)] + KeySpec.chars("∫∂√∑∞±≈→", flexible: true)
                    + [KeySpec(.switchLayer(.symbols), width: 2)],
            ]
        case .digits:
            return Array(digitRows(showGlobe: false, mirrored: false, decimal: nil).dropLast())
        }
    }
}
