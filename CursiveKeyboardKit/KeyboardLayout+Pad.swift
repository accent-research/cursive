import Foundation

public extension LetterLayout {
    /// Layouts whose narrow key grid stays in a centered phone-sized block on iPad and wide
    /// landscape screens rather than stretching across full-width iPad rows (`KASROZ`,
    /// `ClearFlow`, and 12-key Japanese Kana).
    var usesCompactBlockOnWideScreens: Bool {
        isGrid || self == .japaneseKana
    }
}

/// The iPad's full-width rows. Moved out of `KeyboardLayout.swift` for SwiftLint's size limits
/// (2026-11-28).
extension KeyboardLayout {
    /// Every iPad row is this many letter widths wide, so the rows' ends line up.
    nonisolated static let padRowUnits: CGFloat = 13

    /// Left-key share of the spare width on the iPad's three or four letter rows.
    nonisolated static let padLetterLeftShares: [CGFloat] = [0.5, 0.45, 0.5]
    nonisolated static let padFourRowLeftShares: [CGFloat] = [0.5, 0.5, 0.45, 0.5]

    /// Comma and period added after the bottom letters on the iPad, unless the layout already has them
    /// (Dvorak's top row).
    nonisolated static func padExtraPunctuation(for letters: LetterLayout) -> [String] {
        let all = letters.rowStrings.joined()
        return [",", "."].filter { !all.contains($0) }
    }

    /// Pitch-normalized 2D centres for the layout's script on the iPad's full-width keyboard
    /// (`1.5`-unit Tab, `1.8`-unit Caps Lock, `2.0`-unit Shift on QWERTY), using the same row
    /// framing as `padUpperRows`.
    nonisolated static func padKeyCentres(for letters: LetterLayout) -> [TapPoint] {
        guard !letters.usesCompactBlockOnWideScreens else { return letters.keyCentres }
        let rows = letters.rowStrings.map(Array.init)
        let extraCount = padExtraPunctuation(for: letters).count
        let shares = rows.count == 4 ? padFourRowLeftShares : padLetterLeftShares
        let units = padUnits(for: letters)
        let alpha = letters.script
        let sentinel = alpha == .latin ? TapPoint(x: 0, y: 0) : TapPoint(x: .nan, y: .nan)
        var centres = [TapPoint](repeating: sentinel, count: alpha.alphabetSize)
        for (rowIndex, row) in rows.enumerated() {
            let keyCount = CGFloat(row.count + (rowIndex == rows.count - 1 ? extraCount : 0))
            let leftWidth = (units - keyCount) * shares[rowIndex]
            let startX = Float(leftWidth + 0.5)
            for (i, char) in row.enumerated() {
                if let idx = alpha.primaryKeyIndex(for: String(char)) {
                    centres[Int(idx)] = TapPoint(x: startX + Float(i), y: Float(rowIndex))
                }
            }
        }
        return centres
    }

    /// The iPad's full-width keyboard, like the system one (user, 2026-11-13): tab and
    /// backspace beside the top row, caps lock and return beside the middle one, a shift at
    /// each end of the bottom letter row with comma and period, and 123 on both sides of the
    /// space bar with a key that hides the keyboard. The grid layouts keep their own rows
    /// (their block stays narrow on the iPad).
    static func padRows(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool, letters: LetterLayout,
        language: KeyboardLanguage = .enUS
    ) -> [[KeySpec]] {
        let units = padUnits(for: letters)
        return padUpperRows(for: layer, letters: letters, language: language, units: units) + [padBottomRow(
            for: layer,
            showGlobe: showGlobe,
            mirrored: mirrored,
            units: units
        )]
    }

    nonisolated static func padUnits(for letters: LetterLayout) -> CGFloat {
        guard !letters.usesCompactBlockOnWideScreens else { return padRowUnits }
        let rows = letters.rowStrings
        let extra = padExtraPunctuation(for: letters).count
        let maxUpper = rows.dropLast().map(\.count).max() ?? 10
        let lastRowKeys = (rows.last?.count ?? 0) + extra
        return max(padRowUnits, CGFloat(max(maxUpper, lastRowKeys) + 2))
    }

    private static func padBottomRow(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool, units: CGFloat
    ) -> [KeySpec] {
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
        _ left: KeyAction, _ keys: [KeySpec], _ right: KeyAction, leftShare: CGFloat = 0.5,
        units: CGFloat = padRowUnits
    ) -> [KeySpec] {
        let rest = units - keys.reduce(0) { $0 + $1.width }
        return [KeySpec(left, width: rest * leftShare)] + keys + [KeySpec(right, width: rest * (1 - leftShare))]
    }

    private static func padUpperRows(
        for layer: KeyboardLayer, letters: LetterLayout, language: KeyboardLanguage, units: CGFloat
    ) -> [[KeySpec]] {
        switch layer {
        case .letters:
            return padLetterRows(letters: letters, units: units)
        case .numbers:
            return [
                framed(.tab, KeySpec.chars("1234567890"), .backspace, units: units),
                KeySpec.chars(numbersMiddleRow(for: language)) + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.symbols), width: 2)]
                    + KeySpec.chars(language.numbersPunctuationRow, flexible: true)
                    + [KeySpec(.switchLayer(.symbols), width: 2)],
            ]
        case .symbols:
            return [
                framed(.tab, KeySpec.chars("[]{}#%^*+="), .backspace, units: units),
                KeySpec.chars("_\\|~<>€£¥•") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.numbers), width: 2)]
                    + KeySpec.chars(language.numbersPunctuationRow, flexible: true)
                    + [KeySpec(.switchLayer(.numbers), width: 2)],
            ]
        case .math:
            return [
                framed(.tab, KeySpec.chars("αβγδεθλμπσ"), .backspace, units: units),
                KeySpec.chars("τφχψωηρκνξ") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.symbols), width: 2)] + KeySpec.chars("∫∂√∑∞±≈→", flexible: true)
                    + [KeySpec(.switchLayer(.symbols), width: 2)],
            ]
        case .digits:
            return Array(digitRows(showGlobe: false, mirrored: false, decimal: nil).dropLast())
        }
    }

    private static func padLetterRows(letters: LetterLayout, units: CGFloat) -> [[KeySpec]] {
        let rows = letters.rowStrings
        let punctuation = padExtraPunctuation(for: letters)
        let leadShift: KeyAction = letters.hasShiftKey ? .shift : .switchLayer(.symbols)
        let capsAction: KeyAction = letters.hasShiftKey ? .capsLock : .switchLayer(.numbers)
        let bottomKeys = KeySpec.chars(rows[rows.count - 1]) + punctuation.map { KeySpec(.character($0)) }
        if rows.count == 4 {
            return [
                framed(.tab, KeySpec.chars(rows[0]), .backspace, leftShare: padFourRowLeftShares[0], units: units),
                framed(
                    .switchLayer(.numbers), KeySpec.chars(rows[1]), .switchLayer(.symbols),
                    leftShare: padFourRowLeftShares[1], units: units
                ),
                framed(
                    capsAction, KeySpec.chars(rows[2]), .returnKey,
                    leftShare: padFourRowLeftShares[2], units: units
                ),
                framed(leadShift, bottomKeys, leadShift, leftShare: padFourRowLeftShares[3], units: units),
            ]
        }
        return [
            framed(.tab, KeySpec.chars(rows[0]), .backspace, leftShare: padLetterLeftShares[0], units: units),
            framed(capsAction, KeySpec.chars(rows[1]), .returnKey, leftShare: padLetterLeftShares[1], units: units),
            framed(leadShift, bottomKeys, leadShift, leftShare: padLetterLeftShares[2], units: units),
        ]
    }
}
