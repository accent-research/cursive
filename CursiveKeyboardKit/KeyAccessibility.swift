import AudioToolbox
import UIKit

/// VoiceOver labels, Voice Control input names, high-contrast theme adaptation, and custom
/// key actions shared across keyboard views (`docs/roadmap.md` §5.2).
public nonisolated enum KeyAccessibility {
    private static let symbolNames: [String: String] = [
        ".": "period", ",": "comma", "?": "question mark", "!": "exclamation mark",
        "'": "apostrophe", "’": "apostrophe", "‘": "left single quote", "`": "backtick",
        "\"": "quotation mark", "“": "left quotation mark", "”": "right quotation mark",
        "„": "double low quotation mark", "«": "left guillemet", "»": "right guillemet",
        "-": "hyphen", "–": "en dash", "—": "em dash", "/": "slash", ":": "colon",
        ";": "semicolon", "(": "left parenthesis", ")": "right parenthesis",
        "$": "dollar sign", "&": "ampersand", "@": "at sign",
        ".com": "dot com", ".org": "dot org", ".net": "dot net", ".edu": "dot edu", ".us": "dot us",
        "[": "left bracket", "]": "right bracket", "{": "left brace", "}": "right brace",
        "⟨": "left angle bracket", "⟩": "right angle bracket",
        "#": "number sign", "№": "numero sign", "%": "percent", "‰": "per mille",
        "^": "caret", "*": "asterisk", "+": "plus", "=": "equals", "_": "underscore",
        "\\": "backslash", "|": "vertical bar", "~": "tilde",
        "<": "less than", ">": "greater than", "€": "euro sign", "£": "pound sign",
        "¥": "yen sign", "¢": "cent sign", "₩": "won sign", "§": "section sign",
        "•": "bullet", "…": "ellipsis", "°": "degree",
        "¿": "inverted question mark", "¡": "inverted exclamation mark",
        "π": "pi", "∫": "integral", "∬": "double integral", "∭": "triple integral",
        "∮": "contour integral", "∂": "partial derivative", "∆": "delta", "∇": "nabla",
        "√": "square root", "∛": "cube root", "∜": "fourth root",
        "∑": "summation", "∏": "product", "∞": "infinity", "∅": "empty set",
        "±": "plus minus", "∓": "minus plus", "≈": "approximately equal",
        "≠": "not equal", "≤": "less than or equal", "≥": "greater than or equal",
        "×": "multiply", "÷": "divide", "·": "middle dot",
        "→": "right arrow", "←": "left arrow", "↔": "left right arrow", "⇒": "implies",
    ]

    private static let characterInputLabels: [String: [String]] = [
        ".": ["Period", "Dot", "."],
        ",": ["Comma", ","],
        "?": ["Question mark", "?"],
        "!": ["Exclamation mark", "Exclamation point", "!"],
        "'": ["Apostrophe", "Single quote", "'"],
        "\"": ["Quotation mark", "Quote", "Double quote", "\""],
        "-": ["Hyphen", "Dash", "Minus", "-"],
        "/": ["Slash", "Forward slash", "/"],
        ":": ["Colon", ":"],
        ";": ["Semicolon", ";"],
        "(": ["Left parenthesis", "Open parenthesis", "("],
        ")": ["Right parenthesis", "Close parenthesis", ")"],
        "$": ["Dollar sign", "Dollar", "$"],
        "&": ["Ampersand", "And sign", "&"],
        "@": ["At sign", "At", "@"],
        ".com": ["Dot com", ".com"],
    ]

    static func characterSpokenName(_ char: String) -> String {
        symbolNames[char] ?? char
    }

    static func spokenName(for action: KeyAction, shift: ShiftState = .off) -> String {
        switch action {
        case let .character(char):
            (char.count == 1 && char.first?.isLetter == true)
                ? (shift == .off ? char : char.uppercased())
                : characterSpokenName(char)
        case .shift: "Shift"
        case .backspace: "Delete"
        case .space: "Space"
        case .returnKey: "Return"
        case .switchLayer(.letters): "Letters"
        case .switchLayer(.numbers): "Numbers"
        case .switchLayer(.symbols): "Symbols"
        case .switchLayer(.math): "Math symbols"
        case .switchLayer(.digits): "Number pad"
        case .nextKeyboard: "Next keyboard"
        case .tab: "Tab"
        case .capsLock: "Caps lock"
        case .dismissKeyboard: "Hide keyboard"
        case .emoji: "Emoji"
        }
    }

    static func userInputLabels(for action: KeyAction, shift: ShiftState = .off) -> [String] {
        switch action {
        case let .character(char):
            return characterInputLabels[char] ?? [spokenName(for: action, shift: shift)]
        case .backspace: return ["Delete", "Backspace"]
        case .returnKey: return ["Return", "Enter"]
        case .space: return ["Space", "Space bar"]
        case .shift: return ["Shift"]
        case .capsLock: return ["Caps lock"]
        case .switchLayer(.letters): return ["Letters", "ABC"]
        case .switchLayer(.numbers): return ["Numbers", "123"]
        case .switchLayer(.symbols): return ["Symbols", "More symbols"]
        case .switchLayer(.math): return ["Math symbols", "Math"]
        case .switchLayer(.digits): return ["Number pad", "123"]
        case .nextKeyboard: return ["Next keyboard", "Globe"]
        case .dismissKeyboard: return ["Hide keyboard", "Dismiss keyboard"]
        case .emoji: return ["Emoji"]
        case .tab: return ["Tab"]
        }
    }

    static func shiftTraits(for action: KeyAction, shift: ShiftState) -> UIAccessibilityTraits {
        switch action {
        case .shift: shift == .off ? .keyboardKey : [.keyboardKey, .selected]
        case .capsLock: shift == .locked ? [.keyboardKey, .selected] : .keyboardKey
        default: .keyboardKey
        }
    }

    static func shiftValue(for action: KeyAction, shift: ShiftState) -> String? {
        switch action {
        case .shift:
            switch shift {
            case .off: nil
            case .once: "Shifted"
            case .locked: "Caps lock on"
            }
        case .capsLock:
            shift == .locked ? "On" : "Off"
        default:
            nil
        }
    }
}

public nonisolated extension KeyboardTheme {
    private static let aaaMinimumContrast = 7.0
    private static let accentMinimumContrast = 3.0

    /// Returns a theme adjusted for iOS Increase Contrast (`>= 7.0:1` WCAG AAA text contrast)
    /// and/or Reduce Transparency (solid surfaces instead of Liquid Glass).
    func adaptedForAccessibility(highContrast: Bool, reduceTransparency: Bool = false) -> KeyboardTheme {
        guard highContrast || reduceTransparency else { return self }
        var adapted = self
        adapted.liquidGlass = false
        guard highContrast else { return adapted }

        let dark = isDark
        let target = ThemeColor(hex: dark ? 0xFFFFFF : 0x000000)
        let fillAnchor = ThemeColor(hex: dark ? 0x000000 : 0xFFFFFF)

        var barColor = adapted[.barText]
        barColor.alpha = 1
        adapted[.barText] = barColor

        if dark {
            if adapted[.background].luminance > 0.05 {
                adapted[.background] = Self.mix(adapted[.background], toward: fillAnchor, amount: 0.25)
            }
            for role in [Role.keyFill, .specialKeyFill] {
                adapted[role] = Self.clampLuminance(adapted[role], maxLuminance: 0.09, toward: fillAnchor)
            }
        } else {
            adapted[.background] = Self.clampLuminance(adapted[.background], minLuminance: 0.35, toward: fillAnchor)
            for role in [Role.keyFill, .specialKeyFill] {
                adapted[role] = Self.clampLuminance(adapted[role], minLuminance: 0.32, toward: fillAnchor)
            }
        }

        adapted[.keyText] = Self.nudgeForContrast(
            adapted[.keyText], target: target,
            against: [adapted[.keyFill], adapted[.specialKeyFill]], minimum: Self.aaaMinimumContrast
        )
        adapted[.barText] = Self.nudgeForContrast(
            adapted[.barText], target: target,
            against: [adapted[.background]], minimum: Self.aaaMinimumContrast
        )
        adapted[.accent] = Self.nudgeForContrast(
            adapted[.accent], target: target,
            against: [adapted[.background]], minimum: Self.accentMinimumContrast
        )
        return adapted
    }

    private static func mix(_ base: ThemeColor, toward target: ThemeColor, amount: Double) -> ThemeColor {
        ThemeColor(
            red: base.red + (target.red - base.red) * amount,
            green: base.green + (target.green - base.green) * amount,
            blue: base.blue + (target.blue - base.blue) * amount,
            alpha: base.alpha
        )
    }

    private static func clampLuminance(_ color: ThemeColor, maxLuminance: Double, toward anchor: ThemeColor)
        -> ThemeColor
    {
        guard color.luminance > maxLuminance else { return color }
        for step in 1 ... 50 {
            let candidate = mix(color, toward: anchor, amount: Double(step) / 50)
            if candidate.luminance <= maxLuminance { return candidate }
        }
        return anchor
    }

    private static func clampLuminance(_ color: ThemeColor, minLuminance: Double, toward anchor: ThemeColor)
        -> ThemeColor
    {
        guard color.luminance < minLuminance else { return color }
        for step in 1 ... 50 {
            let candidate = mix(color, toward: anchor, amount: Double(step) / 50)
            if candidate.luminance >= minLuminance { return candidate }
        }
        return anchor
    }

    private static func nudgeForContrast(
        _ color: ThemeColor, target: ThemeColor, against backgrounds: [ThemeColor], minimum: Double
    ) -> ThemeColor {
        for step in 0 ... 50 {
            let candidate = mix(color, toward: target, amount: Double(step) / 50)
            if backgrounds.allSatisfy({ ThemeColor.contrast(candidate, $0) >= minimum }) {
                return candidate
            }
        }
        return target
    }
}

extension KeyboardView {
    func wireKeyAccessibility(_ view: KeyCapView) {
        view.showsHighContrastBorder = showsHighContrastBorders
        view.differentiatesWithoutColor = differentiatesWithoutColor
        view.showsUppercaseLetters = settings.uppercaseKeys && currentLayer == .letters
        view.onAccessibilityActivate = { [weak self, weak view] in
            guard let self, let view else { return false }
            return activateAccessibilityKey(view)
        }
        view.customActionsProvider = { [weak self, weak view] in
            guard let self, let view else { return nil }
            return accessibilityActions(for: view)
        }
    }

    func activateAccessibilityKey(_ key: KeyCapView) -> Bool {
        UIDevice.current.playInputClick()
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
        if key.spec.action == .nextKeyboard {
            delegate?.keyboardViewAdvanceToNextInputMode(self)
            return true
        }
        trigger(key.spec.action, at: key.center)
        return true
    }

    private func characterAccessibilityActions(for char: String) -> [UIAccessibilityCustomAction]? {
        guard let cells = KeyboardLayout.popupCharacters(
            for: char, layer: currentLayer, letters: letterLayout, language: language
        ),
              !cells.isEmpty
        else { return nil }
        let shifted = currentLayer == .letters && shiftState != .off
        return cells.map { cell in
            let variant = shifted && cell.count == 1 ? cell.uppercased() : cell
            let name = "Insert \(KeyAccessibility.characterSpokenName(variant))"
            return UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.trigger(.character(variant))
                return true
            }
        }
    }

    func accessibilityActions(for key: KeyCapView) -> [UIAccessibilityCustomAction]? {
        switch key.spec.action {
        case let .character(char):
            return characterAccessibilityActions(for: char)
        case .emoji:
            let target: KeyboardLayer = currentLayer == .math ? .numbers : .math
            let title = target == .math ? "Math symbols" : "Numbers"
            return [UIAccessibilityCustomAction(name: title) { [weak self] _ in
                self?.trigger(.switchLayer(target))
                return true
            }]
        case .space:
            return [
                UIAccessibilityCustomAction(name: "Move cursor left") { [weak self] _ in
                    guard let self else { return false }
                    self.delegate?.keyboardView(self, moveCursorBy: -1)
                    return true
                },
                UIAccessibilityCustomAction(name: "Move cursor right") { [weak self] _ in
                    guard let self else { return false }
                    self.delegate?.keyboardView(self, moveCursorBy: 1)
                    return true
                },
            ]
        case .shift:
            let name = shiftState == .locked ? "Turn off caps lock" : "Caps lock"
            return [UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.trigger(.capsLock)
                return true
            }]
        case .switchLayer(.numbers) where currentLayer == .letters && settings.stickyNumbers:
            return [UIAccessibilityCustomAction(name: "Lock numbers") { [weak self] _ in
                guard let self else { return false }
                self.send { [weak self] in
                    guard let view = self else { return }
                    view.delegate?.keyboardViewLockNumbers(view)
                }
                return true
            }]
        default:
            return nil
        }
    }
}
