import Foundation

/// What a key does when tapped.
public enum KeyAction: Equatable, Sendable {
    case character(String)
    case shift
    case backspace
    case space
    case returnKey
    case switchLayer(KeyboardLayer)
    case nextKeyboard
}

/// Letters, and one layer of numbers and punctuation. The #+= layer was removed
/// (2026-11-13, design-notes item 14): its symbols are holds on the 123 keys.
public enum KeyboardLayer: Equatable, Sendable {
    case letters
    case numbers
}

struct KeySpec: Equatable {
    let action: KeyAction
    /// Width relative to a standard letter key (1.0).
    let width: CGFloat
    /// Flexible keys share whatever width their row needs to line up with the letters
    /// layer's shift row (see `KeyboardView.layoutSubviews`); `width` is then ignored.
    let isFlexible: Bool

    init(_ action: KeyAction, width: CGFloat = 1, isFlexible: Bool = false) {
        self.action = action
        self.width = width
        self.isFlexible = isFlexible
    }

    static func chars(_ string: String, flexible: Bool = false) -> [KeySpec] {
        string.map { KeySpec(.character(String($0)), isFlexible: flexible) }
    }
}

/// Pure description of the key rows for each layer. Geometry lives in `KeyboardView`;
/// keeping layout data separate makes key centers easy to reuse for swipe decoding later.
enum KeyboardLayout {
    /// Long-press pop-up characters, keyed by the base character (lowercase for letters;
    /// shift is applied when shown and inserted).
    static let variants: [String: [String]] = [
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["ß", "ś", "š"],
        "u": ["û", "ü", "ù", "ú", "ū"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
        "0": ["°"],
        "-": ["–", "—", "•"],
        "$": ["€", "£", "¥", "¢", "₩"],
        "&": ["§"],
        "\"": ["“", "”", "„", "«", "»"],
        "'": ["’", "‘", "`"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
    ]

    /// A symbol on each letter (user, 2026-11-12), laid out like the 123 layer so they're
    /// where you'd look: digits on top, its second row in the middle, its punctuation below. Holding the letter offers
    /// it first
    /// in the pop-up, and
    /// the key shows it small in a corner (`KeyboardSettings.symbolHintsShown`).
    static let letterSymbols: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5", "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        // Middle row: the 123 layer's second row, each letter half a key right of the key it
        // borrows from; its last key (") goes to x below (user, 2026-11-12).
        "a": "-", "s": "/", "d": ":", "f": ";", "g": "(", "h": ")", "j": "$", "k": "&", "l": "@",
        // Bottom row: . , ? ! ' where the 123 layer has them, and in the gaps " (with the
        // other punctuation) and * (emphasis, next to !).
        "z": ".", "x": "\"", "c": ",", "v": "?", "b": "!", "n": "*", "m": "'",
    ]

    /// On the 123 layer, the symbol each key's hold types (user, 2026-11-12): what used to be
    /// its counterpart on the #+= layer, by position.
    static let numberSymbols: [String: String] = [
        "1": "[", "2": "]", "3": "{", "4": "}", "5": "#", "6": "%", "7": "^", "8": "*", "9": "+", "0": "=",
        "-": "_", "/": "\\", ":": "|", ";": "~", "(": "<", ")": ">", "$": "€", "&": "£", "@": "¥", "\"": "•",
    ]

    /// A related character for some of those symbols (user, 2026-11-12: "% with a secondary
    /// ‰"), offered further along the 123 key's pop-up: holding 6 offers %, then ‰.
    static let symbolSecondaries: [String: String] = [
        "[": "⟨", "]": "⟩", "{": "«", "}": "»", "#": "№", "%": "‰", "^": "°", "*": "×", "+": "±", "=": "≠",
        "\\": "÷", "~": "≈", "<": "≤", ">": "≥", "•": "·",
    ]

    /// What letting go of a held key types on `layer`, if it has one: the key's symbol.
    static func secondary(for character: String, layer: KeyboardLayer) -> String? {
        switch layer {
        case .letters: letterSymbols[character]
        case .numbers: numberSymbols[character]
        }
    }

    /// What holding `character` offers: its secondary (typed by letting go on the key), then
    /// its accents or other variants, then on the 123 layer what goes with the secondary
    /// (its related character and variants: 6 → %, ‰). Nil if nothing.
    static func popupCharacters(for character: String, layer: KeyboardLayer) -> [String]? {
        var characters: [String] = []
        let secondary = secondary(for: character, layer: layer)
        if let secondary {
            characters.append(secondary)
        }
        var more = variants[character] ?? []
        if layer == .numbers, let secondary {
            more += [symbolSecondaries[secondary]].compactMap(\.self) + (variants[secondary] ?? [])
        }
        for candidate in more where !characters.contains(candidate) && candidate != character {
            characters.append(candidate)
        }
        return characters.isEmpty ? nil : characters
    }

    /// `mirrored` (left hand) reverses the bottom row, putting return under the left thumb;
    /// the letter rows stay as they are.
    /// Empty room at the start of a row, in key widths. The 123 third row keeps the space
    /// where its #+= key was (user, 2026-11-13: the punctuation keys looked out of place
    /// stretched across it), so its keys keep their size and place.
    static func leadingSpace(row: Int, layer: KeyboardLayer) -> CGFloat {
        layer == .numbers && row == 2 ? 1.4 : 0
    }

    static func rows(for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool = false) -> [[KeySpec]] {
        var bottom: [KeySpec] = []
        switch layer {
        case .letters:
            bottom.append(KeySpec(.switchLayer(.numbers), width: 1.25))
        case .numbers:
            bottom.append(KeySpec(.switchLayer(.letters), width: 1.25))
        }
        if showGlobe {
            bottom.append(KeySpec(.nextKeyboard, width: 1.25))
        }
        bottom.append(KeySpec(.space, width: showGlobe ? 5 : 6.25))
        bottom.append(KeySpec(.returnKey, width: 2.5))
        if mirrored {
            bottom.reverse()
        }

        switch layer {
        case .letters:
            return [
                KeySpec.chars("qwertyuiop"),
                KeySpec.chars("asdfghjkl"),
                [KeySpec(.shift, width: 1.4)] + KeySpec.chars("zxcvbnm") + [KeySpec(.backspace, width: 1.4)],
                bottom,
            ]
        case .numbers:
            return [
                KeySpec.chars("1234567890"),
                KeySpec.chars("-/:;()$&@\""),
                // Backspace lines up with the letters layer's; the five punctuation keys widen
                // to fill the rest, after an empty space where shift is (`leadingSpace`).
                KeySpec.chars(".,?!'", flexible: true) + [KeySpec(.backspace, width: 1.4)],
                bottom,
            ]
        }
    }
}
