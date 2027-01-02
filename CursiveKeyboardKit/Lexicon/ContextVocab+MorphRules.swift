import Foundation

/// Self-describing morphological/casing/numeric `<unk-*>` rule parsing and evaluation for
/// `ContextVocab` (`CVOC` v1). Keeps `en-US/GB/CA/AU` 9-special vocabularies on the exact
/// legacy English fast path while supporting ordered language-family suffix rules on
/// agglutinative packs (`tr`, `az`, `uz`, `kk`, `ky`, `fi`, `et`, `hu`, `ko`, `eu`, `ka`, `mn`)
/// without changing the `CVOC` binary header.
extension ContextVocab {
    static let maxSpecialTokens = 32
    static let englishLegacySpecials = [
        "<pad>", "<s>", "<unk>",
        "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>",
    ]

    enum MorphMode: Sendable {
        case none
        case englishLegacy
        case rules([MorphRule])
    }

    enum MorphRule: Sendable {
        case number(Int32)
        case capitalized(Int32)
        case suffix(id: Int32, turkic: Bool, minScalars: Int, suffixesUTF8: [[UInt8]])
    }

    static func isMorphSpecialToken(_ token: String) -> Bool {
        token.hasPrefix("<unk-") && token.hasSuffix(">")
    }

    static func countSpecialTokens(in words: [String]) -> Int {
        guard words.count >= 3 else { return min(words.count, 3) }
        var end = 3
        let limit = min(words.count, maxSpecialTokens)
        while end < limit, isMorphSpecialToken(words[end]) {
            end += 1
        }
        return end
    }

    static func parseMorphHeader(wordAt: (Int) -> String, count: Int) -> (firstWordIndex: Int, mode: MorphMode) {
        guard count >= 3 else { return (min(count, 3), .none) }
        var tokens: [String] = []
        let limit = min(count, maxSpecialTokens)
        var index = 3
        while index < limit {
            let token = wordAt(index)
            guard isMorphSpecialToken(token) else { break }
            tokens.append(token)
            index += 1
        }
        guard !tokens.isEmpty else { return (3, .none) }
        if index == 9, tokens == Array(englishLegacySpecials.dropFirst(3)) {
            return (9, .englishLegacy)
        }
        var compiled: [MorphRule] = []
        compiled.reserveCapacity(tokens.count)
        for (offset, token) in tokens.enumerated() {
            if let rule = parseMorphRule(token: token, id: Int32(3 + offset)) {
                compiled.append(rule)
            }
        }
        return (index, compiled.isEmpty ? .none : .rules(compiled))
    }

    static func parseMorphRule(token: String, id: Int32) -> MorphRule? {
        if token == "<unk-num>" {
            return .number(id)
        }
        if token == "<unk-cap>" {
            return .capitalized(id)
        }
        guard token.hasPrefix("<unk-"), token.hasSuffix(">") else { return nil }
        let body = String(token.dropFirst().dropLast())
        let parts = body.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let minScalars = Int(parts[1]), minScalars >= 1 else { return nil }
        let turkic: Bool
        if parts[0] == "unk-suf-tr" {
            turkic = true
        } else if parts[0] == "unk-suf" {
            turkic = false
        } else {
            return nil
        }
        let suffixes = parts[2]
            .split(separator: "|", omittingEmptySubsequences: true)
            .map { Array(String($0).precomposedStringWithCanonicalMapping.utf8) }
        guard !suffixes.isEmpty else { return nil }
        return .suffix(id: id, turkic: turkic, minScalars: minScalars, suffixesUTF8: suffixes)
    }

    static func classifyMorphRules(_ rawWord: String, rules: [MorphRule], isSentenceStart: Bool = false) -> Int32 {
        let norm = rawWord
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .precomposedStringWithCanonicalMapping
        var lowerFolded: (bytes: [UInt8], scalarCount: Int)?
        var turkicFolded: (bytes: [UInt8], scalarCount: Int)?

        for rule in rules {
            switch rule {
            case let .number(id):
                if norm.unicodeScalars.contains(where: { isUnicodeNumber($0) }) {
                    return id
                }
            case let .capitalized(id):
                if isCapitalizedToken(norm, isSentenceStart: isSentenceStart) {
                    return id
                }
            case let .suffix(id, turkic, minScalars, suffixesUTF8):
                let folded: (bytes: [UInt8], scalarCount: Int)
                if turkic {
                    if let cached = turkicFolded {
                        folded = cached
                    } else {
                        let string = foldTurkic(norm)
                        let built = (Array(string.utf8), string.unicodeScalars.count)
                        turkicFolded = built
                        folded = built
                    }
                } else {
                    if let cached = lowerFolded {
                        folded = cached
                    } else {
                        let string = norm.lowercased().precomposedStringWithCanonicalMapping
                        let built = (Array(string.utf8), string.unicodeScalars.count)
                        lowerFolded = built
                        folded = built
                    }
                }
                guard folded.scalarCount >= minScalars else { continue }
                if suffixesUTF8.contains(where: { endsWith(folded.bytes, suffix: $0) }) {
                    return id
                }
            }
        }
        return unknownID
    }

    /// Maps an out-of-vocabulary word to its legacy English morphological/casing bucket, matching `lm_data.py`.
    public static func classifyMorphologicalUnknown(_ rawWord: String, isSentenceStart: Bool = false) -> Int32 {
        let normalized = rawWord
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        let low = normalized.lowercased()
        if low.contains(where: \.isNumber) {
            return unkNumID
        }
        if low.count >= 5, low.hasSuffix("ing") {
            return unkIngID
        }
        if low.count >= 4, low.hasSuffix("ed") {
            return unkEdID
        }
        if low.count >= 4, low.hasSuffix("ly") {
            return unkLyID
        }
        let midSentenceCap = !isSentenceStart && (normalized.first?.isUppercase == true) && !low.hasSuffix("'s")
        let allCapsAlpha = normalized.count >= 2 && normalized.allSatisfy { $0.isLetter && $0.isUppercase }
        if midSentenceCap || allCapsAlpha {
            return unkCapID
        }
        let possessiveS = low.count >= 4 && low.hasSuffix("'s")
        let pluralS = low.count >= 4 && low.hasSuffix("s")
            && !low.hasSuffix("ss") && !low.hasSuffix("us") && !low.hasSuffix("is")
        if possessiveS || pluralS {
            return unkSID
        }
        return unknownID
    }

    private static func isUnicodeNumber(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    private static func isCapitalizedToken(_ norm: String, isSentenceStart: Bool) -> Bool {
        let scalars = norm.unicodeScalars
        guard let first = scalars.first else { return false }
        let firstCat = first.properties.generalCategory
        if !isSentenceStart, firstCat == .uppercaseLetter || firstCat == .titlecaseLetter {
            return true
        }
        var count = 0
        for scalar in scalars {
            guard scalar.properties.generalCategory == .uppercaseLetter else { return false }
            count += 1
        }
        return count >= 2
    }

    private static func foldTurkic(_ norm: String) -> String {
        norm.replacingOccurrences(of: "İ", with: "i")
            .replacingOccurrences(of: "I", with: "ı")
            .lowercased()
            .precomposedStringWithCanonicalMapping
    }

    private static func endsWith(_ bytes: [UInt8], suffix: [UInt8]) -> Bool {
        guard bytes.count >= suffix.count else { return false }
        let start = bytes.count - suffix.count
        for index in 0 ..< suffix.count where bytes[start + index] != suffix[index] {
            return false
        }
        return true
    }
}
