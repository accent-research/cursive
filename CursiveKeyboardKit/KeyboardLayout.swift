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
    /// The emoji picker (user, 2026-11-19), where Apple's keyboard has its emoji key; holding
    /// it opens the math layer.
    case emoji
    /// The iPad's full-width keyboard (`KeyboardLayout.rows(pad:)`): tab, caps lock, and a
    /// key that hides the keyboard.
    case tab
    case capsLock
    case dismissKeyboard
}

/// Letters; numbers and punctuation; the system keyboard's #+= symbols; math and science
/// (Greek letters and operators). #+= was removed on 2026-11-13 and is back since 2026-11-19
/// (user: without it, muscle memory from the system keyboard broke). Math opens by holding the
/// emoji key.
public enum KeyboardLayer: Equatable, Sendable {
    case letters
    case numbers
    case symbols
    case math
    /// A number pad for fields that ask for one (number, digits-only and decimal pads; user,
    /// 2026-11-26): iOS hands those fields to Cursive, which showed its letters there. Shown
    /// only by the field's type, never switched to by a key.
    case digits
}

/// The bottom row a field asks for by its keyboard type (user, 2026-11-28), like Apple's keyboard:
/// web addresses get `.` `/` `.com` in place of the space bar; email addresses `@` and `.` beside a
/// narrower space bar; web search (Safari's address bar) `.` beside the space bar. Keys sized and
/// placed as on Apple's keyboard, emoji key included (measured 2026-11-29; user: "It should just
/// look and feel like the first party keyboard"). Letters layer only, phone
/// rows (and the iPad's Compact and Split keys); the iPad's full-width keyboard keeps its own.
public enum FieldKeys: Equatable, Sendable {
    case standard
    case url
    case email
    case webSearch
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
        string.unicodeScalars.map { KeySpec(.character(String($0)), isFlexible: flexible) }
    }
}

/// Pure description of the key rows for each layer. Geometry lives in `KeyboardView`;
/// keeping layout data separate makes key centers easy to reuse for swipe decoding later.
enum KeyboardLayout {
    /// Long-press pop-up characters, keyed by the base character (lowercase for letters;
    /// shift is applied when shown and inserted).
    static let variants: [String: [String]] = [
        // Math layer (user, 2026-11-13, "like the Wolfram Alpha keyboard"): Greek variant
        // forms, then each operator's family.
        "ε": ["ϵ"], "θ": ["ϑ"], "π": ["ϖ"], "σ": ["ς"], "φ": ["ϕ"], "ρ": ["ϱ"], "κ": ["ϰ"],
        "∫": ["∬", "∭"],
        "∂": ["∆", "′", "″"],
        "√": ["∜", "²", "³", "ⁿ", "⁻¹"],
        "∑": ["∐", "∈", "∉", "⊂", "⊆", "∪", "∩"],
        "∞": ["∝", "ℵ", "ℏ", "∀", "∃", "¬", "∧", "∨"],
        "±": ["×", "÷", "·", "°"],
        "≈": ["≡", "≅", "∼", "≤", "≥", "≪", "≫"],
        "→": ["←", "↔", "⇔", "↦", "↑", "↓"],
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā", "ą", "ă"],
        "c": ["ç", "ć", "č"],
        "d": ["ď", "đ"],
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę", "ě"],
        "g": ["ğ"],
        "i": ["î", "ï", "í", "ī", "į", "ì", "ı"],
        "l": ["ł", "ľ", "ĺ"],
        "n": ["ñ", "ń", "ň"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ", "ő", "ơ"],
        "r": ["ř"],
        "s": ["ß", "ś", "š", "ş", "ș", "§"],
        "t": ["ť", "ț", "ţ"],
        "u": ["û", "ü", "ù", "ú", "ū", "ů", "ű", "ư"],
        "y": ["ÿ", "ý"],
        "z": ["ž", "ź", "ż"],
        "0": ["°"],
        "-": ["–", "—", "•"],
        "$": ["€", "£", "¥", "¢", "₩", "₺", "₫"],
        "€": ["$", "£", "¥", "¢", "₩", "₺", "₫"],
        "£": ["€", "$", "¥", "¢", "₩", "₺", "₫"],
        "₺": ["$", "€", "£", "¥"], "₫": ["$", "€", "£", "¥"],
        "₽": ["$", "€", "£", "¥"], "₸": ["$", "€", "£", "¥"],
        "₴": ["$", "€", "£", "¥"], "₮": ["$", "€", "£", "¥"],
        "֏": ["$", "€", "£", "¥"], "₾": ["$", "€", "£", "¥"],
        "₼": ["$", "€", "£", "¥"], "₪": ["$", "€", "£", "¥"],
        "﷼": ["$", "€", "£", "¥"], "₨": ["$", "€", "£", "¥"],
        "₩": ["$", "€", "£", "¥"], "₱": ["$", "€", "£", "¥"], "₹": ["$", "€", "£", "¥"],
        "฿": ["$", "€", "£", "¥"],
        "&": ["§"],
        "#": ["§"],
        "\"": ["“", "”", "„", "«", "»"],
        "'": ["’", "‘", "`"],
        ".": ["…"],
        // The web-address key's endings, as on Apple's keyboard.
        ".com": [".org", ".net", ".edu", ".us"],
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

    /// On the 123 layer, the symbol each key's hold types (user, 2026-11-12): its counterpart
    /// on the #+= layer, by position.
    static let numberSymbols: [String: String] = [
        "1": "[", "2": "]", "3": "{", "4": "}", "5": "#", "6": "%", "7": "^", "8": "*", "9": "+", "0": "=",
        "-": "_", "/": "\\", ":": "|", ";": "~", "(": "<", ")": ">", "$": "€", "€": "$", "£": "€",
        "₽": "$", "₸": "$", "₴": "$", "₮": "$", "֏": "$", "₾": "$", "₼": "$",
        "₪": "$", "﷼": "$", "₨": "$", "₩": "$", "₱": "$", "₹": "$", "฿": "$",
        "&": "£", "@": "¥", "\"": "•",
    ]

    /// A related character for some of those symbols (user, 2026-11-12: "% with a secondary
    /// ‰"): what holding the #+= key types, and offered further along the 123 key's pop-up
    /// (holding 6 offers %, then ‰).
    static let symbolSecondaries: [String: String] = [
        "[": "⟨", "]": "⟩", "{": "«", "}": "»", "#": "№", "%": "‰", "^": "°", "*": "×", "+": "±", "=": "≠",
        "\\": "÷", "~": "≈", "<": "≤", ">": "≥", "•": "·",
    ]

    /// On the math layer, what letting go of a held key types: a Greek letter's capital (only
    /// those that differ from Latin ones), an operator's closest relative.
    static let mathSecondaries: [String: String] = [
        "γ": "Γ", "δ": "Δ", "θ": "Θ", "λ": "Λ", "π": "Π", "σ": "Σ", "φ": "Φ", "ψ": "Ψ", "ω": "Ω", "ξ": "Ξ",
        "∫": "∮", "∂": "∇", "√": "∛", "∑": "∏", "∞": "∅", "±": "∓", "≈": "≠", "→": "⇒",
    ]

    /// What letting go of a held key types on `layer`, if it has one: the key's symbol.
    /// On QWERTY-shaped layouts the symbol goes by position: a key holds what the QWERTY key
    /// in its place holds, so the top row is 1–0 on every layout (user, 2026-11-13). The grid
    /// has no QWERTY positions: its letters keep their own symbols.
    static func secondary(for character: String, layer: KeyboardLayer, letters: LetterLayout = .qwerty) -> String? {
        switch layer {
        case .letters: letters.qwertyCounterpart(of: character).flatMap { letterSymbols[$0] }
        case .numbers: numberSymbols[character]
        case .symbols: symbolSecondaries[character]
        case .math: mathSecondaries[character]
        case .digits: nil
        }
    }

    /// What holding `character` offers: its secondary (typed by letting go on the key), then
    /// its accents or other variants, then on the 123 layer what goes with the secondary
    /// (its related character and variants: 6 → %, ‰). Nil if nothing.
    static func popupCharacters(
        for character: String,
        layer: KeyboardLayer,
        letters: LetterLayout = .qwerty,
        language: KeyboardLanguage = .enUS
    ) -> [String]? {
        if character == ".com" { return language.preferredTLDs }
        if layer == .letters, let special = specialVariants(character, letters: letters) { return special }
        var characters: [String] = []
        let secondary = secondary(for: character, layer: layer, letters: letters)
        if let secondary {
            characters.append(secondary)
        }
        var more: [String] = []
        if layer == .letters {
            more += language.preferredAccents[character] ?? []
            if [.es, .ca, .eu, .gl].contains(language), let secondary, secondary == "?" || secondary == "!" {
                more += variants[secondary] ?? []
            }
        }
        more += variants[character] ?? []
        if layer == .letters, letters.script == .latin, variants[character] == nil, character.count == 1,
           character.first?.isLetter == true, character.first?.isASCII == false,
           let folded = LexiconFormat.key(for: character, script: .latin), folded.count == 1
        {
            let base = String(UnicodeScalar(folded[0] + 97))
            more.append(base)
            more += language.preferredAccents[base] ?? []
            more += variants[base] ?? []
        }
        if layer == .numbers, let secondary {
            more += [symbolSecondaries[secondary]].compactMap(\.self) + (variants[secondary] ?? [])
        }
        for candidate in more where !characters.contains(candidate) && candidate != character {
            characters.append(candidate)
        }
        return characters.isEmpty ? nil : characters
    }

    static func numbersMiddleRow(for language: KeyboardLanguage) -> String {
        "-/:;()\(language.currencySymbol)&@\""
    }

    /// `mirrored` (left hand) reverses the bottom row, putting return under the left thumb;
    /// the letter rows stay as they are. `pad`: the iPad's full-width keyboard (`padRows`).
    static func rows(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool = false, letters: LetterLayout = .qwerty,
        pad: Bool = false, dismissKey: Bool = false, decimal: String? = nil, fieldKeys: FieldKeys = .standard,
        language: KeyboardLanguage = .enUS
    ) -> [[KeySpec]] {
        if layer == .digits {
            return digitRows(showGlobe: showGlobe, mirrored: mirrored, decimal: decimal)
        }
        if pad, !(layer == .letters && letters.usesCompactBlockOnWideScreens) {
            return padRows(
                for: layer, showGlobe: showGlobe, mirrored: mirrored, letters: letters, language: language
            )
        }
        let bottom = layer == .letters && fieldKeys != .standard
            ? fieldBottomRow(fieldKeys, showGlobe: showGlobe, mirrored: mirrored, dismissKey: dismissKey)
            : bottomRow(for: layer, showGlobe: showGlobe, mirrored: mirrored, dismissKey: dismissKey)
        return upperRows(for: layer, letters: letters, language: language) + [bottom]
    }

    /// The number pad: digits in a 3×3 grid with 0 below, as on Apple's number pad, and a
    /// column of backspace, space, ABC (the letters, for a field that asks for the wrong pad)
    /// and return beside them (on the left for the left hand). Below the grid, the globe where
    /// one is needed and the field's decimal separator (decimal pads).
    static func digitRows(showGlobe: Bool, mirrored: Bool, decimal: String?) -> [[KeySpec]] {
        let side: [KeySpec] = [
            KeySpec(.backspace, width: 2.5), KeySpec(.space, width: 2.5),
            KeySpec(.switchLayer(.letters), width: 2.5), KeySpec(.returnKey, width: 2.5),
        ]
        var bottom: [KeySpec] = []
        if showGlobe {
            bottom.append(KeySpec(.nextKeyboard, width: 2.5))
        }
        if let decimal {
            bottom.append(KeySpec(.character(decimal), width: 2.5))
        }
        bottom.append(KeySpec(.character("0"), width: 7.5 - bottom.reduce(0) { $0 + $1.width }))
        let grid = ["123", "456", "789"].map { $0.map { KeySpec(.character(String($0)), width: 2.5) } } + [bottom]
        return zip(grid, side).map { keys, extra in mirrored ? [extra] + keys : keys + [extra] }
    }

    /// The phone's bottom row: layer switch, globe, emoji, space, return.
    private static func bottomRow(
        for layer: KeyboardLayer, showGlobe: Bool, mirrored: Bool, dismissKey: Bool
    ) -> [KeySpec] {
        var bottom: [KeySpec] = []
        switch layer {
        case .letters:
            bottom.append(KeySpec(.switchLayer(.numbers), width: 1.25))
        case .numbers, .symbols, .math, .digits:
            bottom.append(KeySpec(.switchLayer(.letters), width: 1.25))
        }
        if showGlobe {
            bottom.append(KeySpec(.nextKeyboard, width: 1.25))
        }
        // The emoji key, where the system keyboard has it (user, 2026-11-19); holding it opens
        // the math layer.
        bottom.append(KeySpec(.emoji, width: 1.25))
        let others = bottom.reduce(0) { $0 + $1.width } + 2.5 + (dismissKey ? 1.25 : 0)
        bottom.append(KeySpec(.space, width: 10 - others))
        bottom.append(KeySpec(.returnKey, width: 2.5))
        // The iPad's Compact and Split keys put the keyboard away too, as Full width does
        // (user, 2026-11-14: the panel's hide button is then redundant on the iPad).
        if dismissKey {
            bottom.append(KeySpec(.dismissKeyboard, width: 1.25))
        }
        if mirrored {
            bottom.reverse()
        }
        return bottom
    }

    /// The letters layer's bottom row in web-address, email and web-search fields (`FieldKeys`),
    /// sized like Apple's keyboard (measured 2026-11-29, letter-key widths): 123, the globe and the
    /// emoji key, then the field's keys, return (and the iPad's hide key) at the end. Web address:
    /// `.` `/` `.com` sharing the room equally (1.67 each); email: space, `@` 1.25, `.` 1.25; web
    /// search (Safari's address bar): space, `.` 1.0, and a 1.75 Go key. Where the globe and the hide
    /// key leave the field's keys less than 1.25 each, the emoji key gives way.
    private static func fieldBottomRow(
        _ fieldKeys: FieldKeys, showGlobe: Bool, mirrored: Bool, dismissKey: Bool
    ) -> [KeySpec] {
        var lead = [KeySpec(.switchLayer(.numbers), width: 1.25)]
        if showGlobe {
            lead.append(KeySpec(.nextKeyboard, width: 1.25))
        }
        let returnWidth: CGFloat = fieldKeys == .webSearch ? 1.75 : 2.5
        let ends: [KeySpec] = [KeySpec(.returnKey, width: returnWidth)]
            + (dismissKey ? [KeySpec(.dismissKeyboard, width: 1.25)] : [])
        // The field's keys: those of fixed width, and the flexible ones that share the rest.
        func middle(room: CGFloat) -> (keys: [KeySpec], flexibleWidth: CGFloat) {
            switch fieldKeys {
            case .url:
                let width = room / 3
                return ([".", "/", ".com"].map { KeySpec(.character($0), width: width) }, width)
            case .email:
                let width = room - 2.5
                return ([KeySpec(.space, width: width), KeySpec(.character("@"), width: 1.25),
                         KeySpec(.character("."), width: 1.25)], width)
            case .webSearch:
                let width = room - 1
                return ([KeySpec(.space, width: width), KeySpec(.character("."), width: 1)], width)
            case .standard:
                return ([], .infinity)
            }
        }
        let fixed = (lead + ends).reduce(0) { $0 + $1.width }
        var bottom = lead + [KeySpec(.emoji, width: 1.25)]
        var fill = middle(room: 10 - fixed - 1.25)
        if fill.flexibleWidth < 1.25 {
            bottom = lead
            fill = middle(room: 10 - fixed)
        }
        bottom += fill.keys + ends
        if mirrored {
            bottom.reverse()
        }
        return bottom
    }
}

extension KeyboardLayout {
    /// The phone's rows above the bottom one.
    private static func upperRows(
        for layer: KeyboardLayer, letters: LetterLayout, language: KeyboardLanguage
    ) -> [[KeySpec]] {
        switch layer {
        case .letters where letters.isGrid:
            // FUTO's grid, 8 key widths wide: the 4-key rows leave two widths each side, for
            // shift and an apostrophe above, a comma and backspace below.
            let rows = letters.rowStrings
            return [
                [KeySpec(.shift, width: 2)] + KeySpec.chars(rows[0]) + [KeySpec(.character("'"), width: 2)],
                KeySpec.chars(rows[1]),
                KeySpec.chars(rows[2]),
                KeySpec.chars(rows[3]),
                [KeySpec(.character(","), width: 2)] + KeySpec.chars(rows[4]) + [KeySpec(.backspace, width: 2)],
            ]
        case .letters:
            let rows = letters.rowStrings
            let lastRow = rows[rows.count - 1]
            let side: CGFloat = lastRow.count >= 9 ? 1.0 : lastRow.count == 8 ? 1.3 : lastRow.count == 6 ? 1.5 : 1.4
            let leadAction: KeyAction = letters.hasShiftKey ? .shift : .switchLayer(.symbols)
            return rows.dropLast().map { KeySpec.chars($0) } + [
                [KeySpec(leadAction, width: side)] + KeySpec.chars(lastRow) + [KeySpec(.backspace, width: side)],
            ]
        case .numbers:
            return [
                KeySpec.chars("1234567890"),
                KeySpec.chars(numbersMiddleRow(for: language)),
                // Like the system keyboard: #+= and backspace line up with shift and backspace
                // on the letters layer; the five punctuation keys widen to fill.
                [KeySpec(.switchLayer(.symbols), width: 1.4)]
                    + KeySpec.chars(language.numbersPunctuationRow, flexible: true)
                    + [KeySpec(.backspace, width: 1.4)],
            ]
        case .symbols:
            return [
                KeySpec.chars("[]{}#%^*+="),
                KeySpec.chars("_\\|~<>€£¥•"),
                [KeySpec(.switchLayer(.numbers), width: 1.4)]
                    + KeySpec.chars(language.numbersPunctuationRow, flexible: true)
                    + [KeySpec(.backspace, width: 1.4)],
            ]
        case .math:
            return [
                KeySpec.chars("αβγδεθλμπσ"),
                KeySpec.chars("τφχψωηρκνξ"),
                [KeySpec(.switchLayer(.symbols), width: 1.4)] + KeySpec.chars("∫∂√∑∞±≈→", flexible: true)
                    + [KeySpec(.backspace, width: 1.4)],
            ]
        case .digits:
            return Array(digitRows(showGlobe: false, mirrored: false, decimal: nil).dropLast())
        }
    }
}
