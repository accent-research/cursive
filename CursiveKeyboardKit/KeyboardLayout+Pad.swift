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
    /// Every default iPad row is `12.5` letter pitches wide (`1.25` Tab + `10` letters + `1.25`
    /// Delete), matching Apple's first-party 10.9"/11" iPad keyboard.
    nonisolated static let padRowUnits: CGFloat = 12.5

    /// Left-key share of the spare width on the iPad's three or four letter rows (`1.25` Tab,
    /// `1.55` Caps Lock, `2.0` Left Shift / `1.5` Right Shift on QWERTY).
    nonisolated static let padLetterLeftShares: [CGFloat] = [0.5, 31.0 / 70.0, 4.0 / 7.0]
    nonisolated static let padFourRowLeftShares: [CGFloat] = [0.5, 0.5, 31.0 / 70.0, 4.0 / 7.0]

    /// Comma and period added after the bottom letters on the iPad, unless the layout already has them
    /// (Dvorak's top row).
    nonisolated static func padExtraPunctuation(for letters: LetterLayout) -> [String] {
        let all = letters.rowStrings.joined()
        return [",", "."].filter { !all.contains($0) }
    }

    /// Pitch-normalized 2D centres for the layout's script on the iPad's full-width keyboard
    /// (`1.25`-unit Tab, `1.55`-unit Caps Lock, `2.0`-unit Left Shift / `1.5`-unit Right Shift
    /// on QWERTY), using the same row framing as `padUpperRows`.
    nonisolated static func padKeyCentres(for letters: LetterLayout) -> [TapPoint] {
        guard !letters.usesCompactBlockOnWideScreens else { return letters.keyCentres }
        let rows = letters.rowStrings.map { $0.unicodeScalars.map(String.init) }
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
                if let idx = alpha.primaryKeyIndex(for: char) {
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
        let rows = letters.rowStrings.map(\.unicodeScalars.count)
        let extra = padExtraPunctuation(for: letters).count
        let maxUpper = rows.dropLast().max() ?? 10
        let lastRowKeys = (rows.last ?? 0) + extra
        return max(padRowUnits, CGFloat(max(maxUpper, lastRowKeys)) + 2.5)
    }

    private static func padBottomRow(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool, units: CGFloat
    ) -> [KeySpec] {
        let layerAction: KeyAction = .switchLayer(layer == .letters ? .numbers : .letters)
        var left: [KeySpec] = []
        if showGlobe {
            left.append(KeySpec(.nextKeyboard, width: 1))
        }
        left += [KeySpec(layerAction, width: 1), KeySpec(.emoji, width: 1)]
        let right = [KeySpec(layerAction, width: 1.45), KeySpec(.dismissKeyboard, width: 1.45)]
        let used = (left + right).reduce(0) { $0 + $1.width }
        var bottom = left + [KeySpec(.space, width: units - used)] + right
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
                    + [KeySpec(.switchLayer(.symbols), width: 1.5)],
            ]
        case .symbols:
            return [
                framed(.tab, KeySpec.chars("[]{}#%^*+="), .backspace, units: units),
                KeySpec.chars("_\\|~<>€£¥•") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.numbers), width: 2)]
                    + KeySpec.chars(language.numbersPunctuationRow, flexible: true)
                    + [KeySpec(.switchLayer(.numbers), width: 1.5)],
            ]
        case .math:
            return [
                framed(.tab, KeySpec.chars("αβγδεθλμπσ"), .backspace, units: units),
                KeySpec.chars("τφχψωηρκνξ") + [KeySpec(.returnKey, width: units - 10)],
                [KeySpec(.switchLayer(.symbols), width: 2)] + KeySpec.chars("∫∂√∑∞±≈→", flexible: true)
                    + [KeySpec(.switchLayer(.symbols), width: 1.5)],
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
