import Foundation

/// Script families supported by Cursive's `CVLX` v2 variable-alphabet lexicon format and
/// 64-slot spectral swipe encoder. Kept free of UIKit and `KeyboardLanguage` so standalone
/// dictionary build scripts compile it directly with `swiftc`.
public nonisolated enum ScriptAlphabet: UInt32, CaseIterable, Codable, Sendable {
    case latin = 0
    case cyrillic = 1
    case greek = 2
    case armenian = 3
    case georgian = 4
    case hebrew = 5
    case arabic = 6
    case hangul = 7
    case thai = 8

    public var alphabetSize: Int {
        switch self {
        case .latin: 26
        case .cyrillic: 42
        case .greek: 24
        case .armenian: 38
        case .georgian: 33
        case .hebrew: 27
        case .arabic: 37
        case .hangul: 26
        case .thai: 62
        }
    }

    public var isRTL: Bool {
        self == .hebrew || self == .arabic
    }

    public var hasCase: Bool {
        switch self {
        case .latin, .cyrillic, .greek, .armenian: true
        case .georgian, .hebrew, .arabic, .hangul, .thai: false
        }
    }

    public var primaryScalars: [UnicodeScalar] {
        Self.tables(for: self).primaryScalars
    }

    /// Canonical key index (`0 ..< alphabetSize`) for a single primary scalar, without allocating.
    public func primaryKeyIndex(for scalar: UnicodeScalar) -> UInt8? {
        let normalized = self == .georgian ? Self.normalizeGeorgian(scalar) : scalar
        return Self.tables(for: self).primaryIndex[normalized]
    }

    /// Canonical key index (`0 ..< alphabetSize`) if `label` is a single primary letter for this
    /// script (lowercased for cased scripts), else `nil`.
    public func primaryKeyIndex(for label: String) -> UInt8? {
        let lower = hasCase ? label.lowercased() : label
        guard lower.unicodeScalars.count == 1, let scalar = lower.unicodeScalars.first else {
            return nil
        }
        return primaryKeyIndex(for: scalar)
    }

    /// Detects the script of the first non-ignored letter scalar in `word`.
    public static func detect(for word: String) -> ScriptAlphabet? {
        for scalar in word.unicodeScalars {
            if isCommonIgnored(scalar) || isCombiningMark(scalar) {
                continue
            }
            if let detected = script(for: scalar) {
                return detected
            }
            return nil
        }
        return nil
    }

    private static func script(for scalar: UnicodeScalar) -> ScriptAlphabet? {
        let value = scalar.value
        if (0x0041 ... 0x024F).contains(value) || (0x1E00 ... 0x1EFF).contains(value) {
            return .latin
        }
        if (0x0370 ... 0x03FF).contains(value) || (0x1F00 ... 0x1FFF).contains(value) {
            return .greek
        }
        if (0x0400 ... 0x052F).contains(value) || (0x2DE0 ... 0x2DFF).contains(value) {
            return .cyrillic
        }
        if (0x0530 ... 0x058F).contains(value) {
            return .armenian
        }
        if (0x0590 ... 0x05FF).contains(value) {
            return .hebrew
        }
        if (0x0600 ... 0x06FF).contains(value) || (0x0750 ... 0x077F).contains(value)
            || (0x08A0 ... 0x08FF).contains(value)
        {
            return .arabic
        }
        if (0x10A0 ... 0x10FF).contains(value) || (0x1C90 ... 0x1CBF).contains(value) {
            return .georgian
        }
        if (0x1100 ... 0x11FF).contains(value) || (0x3130 ... 0x318F).contains(value)
            || (0xAC00 ... 0xD7A3).contains(value)
        {
            return .hangul
        }
        if (0x0E00 ... 0x0E7F).contains(value) {
            return .thai
        }
        return nil
    }

    /// Maps `word` to a sequence of key indices (`0 ..< alphabetSize`) for this script, or `nil`
    /// if the word is empty or contains disallowed characters.
    public func key(for word: String) -> [UInt8]? {
        if self == .latin {
            return LexiconFormat.key(for: word, script: .latin)
        }
        let table = Self.tables(for: self)
        let source = hasCase ? String(word).lowercased() : word
        var result: [UInt8] = []
        result.reserveCapacity(source.unicodeScalars.count)
        for raw in source.unicodeScalars {
            if Self.isIgnored(raw, for: self) {
                continue
            }
            if self == .hangul, (0xAC00 ... 0xD7A3).contains(raw.value) {
                guard let decomposed = Self.decomposeHangulSyllable(raw.value) else { return nil }
                result.append(contentsOf: decomposed)
                continue
            }
            if let mapped = lookupScalar(raw, in: table) {
                result.append(contentsOf: mapped)
                continue
            }
            return nil
        }
        return result.isEmpty ? nil : result
    }

    private func lookupScalar(_ raw: UnicodeScalar, in table: ScriptTable) -> [UInt8]? {
        let scalar = self == .georgian ? Self.normalizeGeorgian(raw) : raw
        if let index = table.primaryIndex[scalar] {
            return [index]
        }
        if let folded = table.foldMap[scalar] {
            return folded
        }
        if self == .greek {
            let stripped = String(scalar).folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: nil
            )
            var out: [UInt8] = []
            for base in stripped.unicodeScalars where !Self.isCombiningMark(base) {
                if let index = table.primaryIndex[base] {
                    out.append(index)
                } else if let folded = table.foldMap[base] {
                    out.append(contentsOf: folded)
                } else {
                    return nil
                }
            }
            return out.isEmpty ? nil : out
        }
        return nil
    }

    static func normalizeGeorgian(_ scalar: UnicodeScalar) -> UnicodeScalar {
        if (0x1C90 ... 0x1CB0).contains(scalar.value),
           let mkhedruli = UnicodeScalar(scalar.value - 0x1C90 + 0x10D0)
        {
            return mkhedruli
        }
        return scalar
    }

    static func isCommonIgnored(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x0027, 0x2019, 0x002D, 0x002E, 0x02BB, 0x02BC, 0x200C: // ', ’, -, ., ʻ, ʼ, ZWNJ
            true
        default:
            false
        }
    }

    static func isCombiningMark(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    static func isIgnored(_ scalar: UnicodeScalar, for script: ScriptAlphabet) -> Bool {
        if isCommonIgnored(scalar) {
            return true
        }
        switch script {
        case .hebrew:
            return (0x0591 ... 0x05C7).contains(scalar.value)
                || scalar.value == 0x05F3 || scalar.value == 0x05F4
                || scalar.value == 0x05BE || scalar.value == 0x0022
        case .arabic:
            return (0x064B ... 0x065F).contains(scalar.value)
                || scalar.value == 0x0670 || scalar.value == 0x0640
                || (0x06D6 ... 0x06ED).contains(scalar.value)
        case .greek:
            return isCombiningMark(scalar)
        case .thai:
            return (0x0E46 ... 0x0E4E).contains(scalar.value)
                || scalar.value == 0x0E3A || scalar.value == 0x0E2F
        default:
            return false
        }
    }
}
