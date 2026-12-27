import Foundation

/// Deterministic Devanagari ↔ Hinglish key mapping and rule-based Latin → Devanagari
/// transliteration fallback for Hindi (`hi`).
///
/// The canonical ASCII `[a-z]+` key produced by `devanagariToKey` matches what Phase 2's
/// offline pack builder will emit from `allenai/c4` `hi` Devanagari words so QWERTY phonetic
/// swipes decode with zero GPU retraining.
public nonisolated enum DevanagariTransliterator {
    /// Long-press nukta, conjunct, vowel, and danda variants for `.devanagariInScript`.
    public static let inScriptVariants: [String: [String]] = [
        "क": ["क़"], "ग": ["ग़"], "ज": ["ज़"], "ड": ["ड़"], "प": ["फ़"],
        "र": ["ऋ", "ृ"], "श": ["ष"], "स": ["ः"], "ं": ["ँ"], "अ": ["आ", "ऋ"], "।": ["॥"],
    ]

    private static let independentVowels: [UnicodeScalar: String] = [
        "अ": "a", "आ": "aa", "इ": "i", "ई": "i", "उ": "u", "ऊ": "u",
        "ऋ": "ri", "ए": "e", "ऐ": "ai", "ओ": "o", "औ": "au", "ऑ": "o", "ॲ": "a",
    ]

    private static let consonants: [UnicodeScalar: String] = [
        "क": "k", "ख": "kh", "ग": "g", "घ": "gh", "ङ": "ng",
        "च": "ch", "छ": "chh", "ज": "j", "झ": "jh", "ञ": "ny",
        "ट": "t", "ठ": "th", "ड": "d", "ढ": "dh", "ण": "n",
        "त": "t", "थ": "th", "द": "d", "ध": "dh", "न": "n", "ऩ": "n",
        "प": "p", "फ": "ph", "ब": "b", "भ": "bh", "म": "m",
        "य": "y", "र": "r", "ऱ": "r", "ल": "l", "ळ": "l", "व": "v",
        "श": "sh", "ष": "sh", "स": "s", "ह": "h",
        // Precomposed nukta consonants (U+0958–U+095F)
        "\u{0958}": "q", "\u{0959}": "kh", "\u{095A}": "g", "\u{095B}": "z",
        "\u{095C}": "d", "\u{095D}": "dh", "\u{095E}": "f", "\u{095F}": "y",
    ]

    private static let nuktaConsonants: [UnicodeScalar: String] = [
        "क": "q", "ख": "kh", "ग": "g", "ज": "z", "ड": "d", "ढ": "dh", "फ": "f", "य": "y",
    ]

    private static let matras: [UnicodeScalar: String] = [
        "\u{093E}": "a", // ा
        "\u{093F}": "i", // ि
        "\u{0940}": "i", // ी
        "\u{0941}": "u", // ु
        "\u{0942}": "u", // ू
        "\u{0943}": "ri", // ृ
        "\u{0947}": "e", // े
        "\u{0948}": "ai", // ै
        "\u{094B}": "o", // ो
        "\u{094C}": "au", // ौ
        "\u{0949}": "o", // ॉ
        "\u{0945}": "a", // ॅ
    ]

    private static let labialConsonants: Set<UnicodeScalar> = ["प", "फ", "ब", "भ", "म"]
    private static let halant: UnicodeScalar = "\u{094D}" // ्
    private static let nukta: UnicodeScalar = "\u{093C}" // ़
    private static let anusvara: UnicodeScalar = "\u{0902}" // ं
    private static let chandrabindu: UnicodeScalar = "\u{0901}" // ँ
    private static let visarga: UnicodeScalar = "\u{0903}" // ः

    /// Canonical lowercase ASCII `[a-z]+` phonetic key for a Devanagari word (matches Phase 2 pack keys).
    public static func devanagariToKey(_ word: String) -> String {
        let scalars = Array(word.unicodeScalars)
        let consonantCount = scalars.count { consonants[$0] != nil }
        let hasIndependentVowel = scalars.contains { independentVowels[$0] != nil }
        var seenConsonants = 0
        var out = ""
        var index = 0

        while index < scalars.count {
            let scalar = scalars[index]
            if let vowel = independentVowels[scalar] {
                out += vowel
                index += 1
                continue
            }
            if let base = consonants[scalar] {
                seenConsonants += 1
                let hasNukta = index + 1 < scalars.count && scalars[index + 1] == nukta
                out += (hasNukta ? nuktaConsonants[scalar] : nil) ?? base
                index += hasNukta ? 2 : 1
                if index < scalars.count {
                    if let matra = matras[scalars[index]] {
                        out += matra
                        index += 1
                        continue
                    }
                    if scalars[index] == halant {
                        index += 1
                        continue
                    }
                }
                let isLastConsonant = seenConsonants == consonantCount
                if !isLastConsonant || (consonantCount == 1 && !hasIndependentVowel) {
                    out += "a"
                }
                continue
            }
            if scalar == anusvara || scalar == chandrabindu {
                let nextIsLabial = index + 1 < scalars.count && labialConsonants.contains(scalars[index + 1])
                out += nextIsLabial ? "m" : "n"
            } else if scalar == visarga {
                out += "h"
            } else if let matra = matras[scalar] {
                out += matra
            }
            index += 1
        }
        return out
    }

    /// Ordered, deduplicated lookup keys for `latin`, covering common Hinglish spelling variants,
    /// colloquial clusters, and bounded Hindi medial schwa restorations (capped to 16 keys).
    public static func normalizedQueryKeys(for latin: String) -> [String] {
        let clean = latin.lowercased().filter { $0.isASCII && $0.isLetter }
        guard !clean.isEmpty else { return [] }
        var keys: [String] = []
        var seen = Set<String>()
        func appendUnique(_ key: String) {
            guard !key.isEmpty, keys.count < 16, seen.insert(key).inserted else { return }
            keys.append(key)
        }
        appendUnique(clean)
        let primary = clean
            .replacingOccurrences(of: "w", with: "v")
            .replacingOccurrences(of: "ee", with: "i")
            .replacingOccurrences(of: "oo", with: "u")
            .replacingOccurrences(of: "x", with: "ks")
        appendUnique(primary)
        let collapsedAA = collapseMedialAA(primary)
        appendUnique(collapsedAA)
        for base in [primary, collapsedAA] {
            appendHinglishVariants(for: base, append: appendUnique)
        }
        appendSchwaRestoredKeys(for: primary, append: appendUnique)
        return keys
    }

    private static func appendHinglishVariants(for base: String, append: (String) -> Void) {
        let clusters: [(String, String)] = [
            ("kyunki", "kyonki"), ("kyuki", "kyonki"), ("chahiye", "chahie"),
            ("accha", "achchha"), ("acha", "achchha"), ("jyada", "zyada"),
            ("mein", "men"), ("ei", "e"), ("ph", "f"), ("f", "ph"),
        ]
        for (src, dst) in clusters where base.contains(src) {
            append(base.replacingOccurrences(of: src, with: dst))
        }
        if base.hasSuffix("n"), base.count > 2 { append(String(base.dropLast())) }
        if !base.hasSuffix("n"), base.count >= 2, let last = base.last, "aeiou".contains(last) {
            append(base + "n")
        }
        if base.hasSuffix("a"), base.count > 3 { append(String(base.dropLast())) }
    }

    private static func appendSchwaRestoredKeys(for base: String, append: (String) -> Void) {
        let chars = Array(base)
        guard chars.count >= 4 else { return }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        let digraphs: Set<String> = ["kh", "gh", "ch", "jh", "th", "dh", "ph", "bh", "sh", "ng", "ny"]
        var sites: [Int] = []
        for idx in 1 ..< (chars.count - 2) {
            guard vowels.contains(chars[idx - 1]),
                  !vowels.contains(chars[idx]),
                  !vowels.contains(chars[idx + 1]),
                  vowels.contains(chars[idx + 2])
            else { continue }
            let pair = String([chars[idx], chars[idx + 1]])
            if digraphs.contains(pair) || chars[idx] == chars[idx + 1] { continue }
            sites.append(idx + 1)
        }
        for site in sites.prefix(3) {
            var copy = chars
            copy.insert("a", at: site)
            append(String(copy))
        }
        if sites.count >= 2 {
            var copy = chars
            for site in sites.prefix(2).reversed() {
                copy.insert("a", at: site)
            }
            append(String(copy))
        }
    }

    private static func collapseMedialAA(_ text: String) -> String {
        guard text.count > 2 else { return text }
        let prefix = text.hasPrefix("aa") ? "aa" : ""
        let rest = prefix.isEmpty ? text : String(text.dropFirst(2))
        return prefix + rest.replacingOccurrences(of: "aa", with: "a")
    }

    // MARK: - Rule-based Latin -> Devanagari fallback (OOV words & names)

    private static let latinConsonants: [(String, String)] = [
        ("chh", "छ"), ("ksh", "क्ष"), ("gya", "ज्ञ"),
        ("kh", "ख"), ("gh", "घ"), ("ch", "च"), ("jh", "झ"),
        ("th", "थ"), ("dh", "ध"), ("ph", "फ"), ("bh", "भ"),
        ("sh", "श"), ("ng", "ङ"), ("ny", "ञ"),
        ("k", "क"), ("q", "क़"), ("g", "ग"), ("c", "क"),
        ("j", "ज"), ("z", "ज़"), ("t", "त"), ("d", "द"),
        ("n", "न"), ("p", "प"), ("f", "फ़"), ("b", "ब"),
        ("m", "म"), ("y", "य"), ("r", "र"), ("l", "ल"),
        ("v", "व"), ("w", "व"), ("s", "स"), ("h", "ह"), ("x", "क्स"),
    ]

    private struct LatinVowel {
        let latin: String
        let indep: String
        let matra: String
    }

    private static let latinVowels: [LatinVowel] = [
        LatinVowel(latin: "aa", indep: "आ", matra: "ा"),
        LatinVowel(latin: "ai", indep: "ऐ", matra: "ै"),
        LatinVowel(latin: "au", indep: "औ", matra: "ौ"),
        LatinVowel(latin: "ee", indep: "ई", matra: "ी"),
        LatinVowel(latin: "oo", indep: "ऊ", matra: "ू"),
        LatinVowel(latin: "ou", indep: "औ", matra: "ौ"),
        LatinVowel(latin: "ri", indep: "ऋ", matra: "ृ"),
        LatinVowel(latin: "a", indep: "अ", matra: ""),
        LatinVowel(latin: "i", indep: "इ", matra: "ि"),
        LatinVowel(latin: "u", indep: "उ", matra: "ु"),
        LatinVowel(latin: "e", indep: "ए", matra: "े"),
        LatinVowel(latin: "o", indep: "ओ", matra: "ो"),
    ]

    /// Deterministic rule-based Latin → Devanagari transliteration for OOV words and names.
    public static func transliterate(_ raw: String) -> String {
        let chars = Array(raw.lowercased().filter { $0.isASCII && $0.isLetter })
        guard !chars.isEmpty else { return "" }
        var out = ""
        var index = 0
        var prevWasConsonant = false

        while index < chars.count {
            if let match = matchVowel(chars, at: index) {
                if match.latin == "a", prevWasConsonant {
                    out += match.matra
                } else {
                    out += prevWasConsonant ? match.matra : match.indep
                }
                index += match.latin.count
                prevWasConsonant = false
                continue
            }
            if let cons = matchConsonant(chars, at: index) {
                if prevWasConsonant {
                    out += "\u{094D}" // ् joining consonant cluster
                }
                out += cons.devanagari
                index += cons.latin.count
                prevWasConsonant = true
                continue
            }
            out.append(chars[index])
            index += 1
            prevWasConsonant = false
        }
        return out
    }

    private static func matchVowel(_ chars: [Character], at index: Int) -> LatinVowel? {
        for entry in latinVowels where matches(chars, at: index, token: entry.latin) {
            return entry
        }
        return nil
    }

    private static func matchConsonant(_ chars: [Character], at index: Int) -> (latin: String, devanagari: String)? {
        for (latin, devanagari) in latinConsonants where matches(chars, at: index, token: latin) {
            return (latin, devanagari)
        }
        return nil
    }

    private static func matches(_ chars: [Character], at index: Int, token: String) -> Bool {
        let len = token.count
        guard index + len <= chars.count else { return false }
        return String(chars[index ..< index + len]) == token
    }
}
