import Foundation

/// The binary dictionary ("lexicon") the swipe decoder searches: a letter trie over a–z
/// keys with the real spellings hanging off the nodes where words end.
///
/// Keys are what a swipe can spell: lowercase a–z only, so apostrophes, hyphens, periods and
/// accents don't need to be swiped ("dont" reaches "don't", "cafe" reaches "café"). One key can
/// carry several spellings ("its" → its, it's; "polish" → polish, Polish), each with its own
/// frequency.
///
/// Layout (little-endian, read in place from a memory-mapped file):
///
///     header   32 bytes  magic "CVLX", version, nodeCount, entryCount, poolSize, 12 reserved
///     nodes    12 bytes each, breadth-first, so each node's children are contiguous and in
///              letter order; node 0 is the root
///                firstChild u32 · firstEntry u32 · childCount u8 · letter u8 (0–25, root 255)
///                · entryCount u8 · bestFrequency u8 (highest entry frequency in the subtree)
///     entries  8 bytes each, a node's entries contiguous and most frequent first
///                poolOffset u32 · byteLength u8 · frequency u8 · flags u16 (reserved, 0)
///     pool     UTF-8 spellings
///
/// Frequencies are 0–255 on a log scale: 255 is the most frequent word in the build, 1 the
/// least (FUTO's lexicon uses the same idea, and its tuned scoring weights expect it).
///
/// Built by `LexiconBuilder` (at development time by `scripts/fetch-dictionary.sh`; later also
/// on device for dictionaries imported from Files), read by `Lexicon`.
nonisolated enum LexiconFormat {
    static let magic: UInt32 = 0x584C_5643 // "CVLX" little-endian
    static let version: UInt32 = 1
    static let versionV2: UInt32 = 2
    static let headerSize = 32
    static let nodeSize = 12
    static let entrySize = 8
    static let rootLetter: UInt8 = 255
    static let alphabetSize = 26
    static let maxAlphabetSize = 64

    /// The swipeable key for a spelling: letters folded to the script's canonical key indices
    /// (accents and case dropped, ligatures expanded), with apostrophes, hyphens and periods
    /// removed. Nil if anything else is left (digits, spaces, unsupported script) or nothing is.
    static func key(for word: String, script: ScriptAlphabet? = nil) -> [UInt8]? {
        if let script, script != .latin {
            return script.key(for: word)
        }
        var result: [UInt8] = []
        result.reserveCapacity(word.utf8.count)
        // Fast path for ordinary ASCII words: skips NSString/CFStringFold bridging.
        for byte in word.utf8 {
            if byte >= 0x80 {
                if script == nil, let detected = ScriptAlphabet.detect(for: word), detected != .latin {
                    return detected.key(for: word)
                }
                return foldedKey(for: word)
            }
            if byte >= 97, byte <= 122 {
                result.append(byte - 97)
            } else if byte >= 65, byte <= 90 {
                result.append(byte - 65)
            } else if byte == 39 || byte == 45 || byte == 46 { // ', -, .
                continue
            } else {
                return nil
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func foldedKey(for word: String) -> [UInt8]? {
        var result: [UInt8] = []
        result.reserveCapacity(word.utf8.count)
        let folded = word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        for scalar in folded.unicodeScalars {
            switch scalar {
            case "a" ... "z":
                result.append(UInt8(scalar.value - 97))
            case "'", "’", "-", ".", "ʻ", "ʼ":
                continue
            case "ß":
                result.append(contentsOf: [18, 18]) // ss
            case "æ":
                result.append(contentsOf: [0, 4]) // ae
            case "œ":
                result.append(contentsOf: [14, 4]) // oe
            case "ø":
                result.append(14) // o
            case "ł":
                result.append(11) // l (Polish)
            case "đ", "ð":
                result.append(3) // d (Vietnamese, Croatian; Icelandic)
            case "ı":
                result.append(8) // i (Turkish dotless i)
            case "ĳ":
                result.append(contentsOf: [8, 9]) // ij (Dutch ligature)
            case "þ":
                result.append(contentsOf: [19, 7]) // th (Icelandic)
            case "ə":
                result.append(4) // e (Azerbaijani)
            case "ħ":
                result.append(7) // h (Maltese)
            default:
                return nil
            }
        }
        return result.isEmpty ? nil : result
    }

    /// 0–255 log-scale frequencies for raw counts: 255 for the largest count, 1 for the
    /// smallest (0 is never used, so every word stays reachable).
    static func frequencies(for counts: [Double]) -> [UInt8] {
        let logs = counts.map { log10(max($0, 1)) }
        guard let low = logs.min(), let high = logs.max(), high > low else {
            return counts.map { _ in 255 }
        }
        return logs.map { UInt8((1 + 254 * ($0 - low) / (high - low)).rounded()) }
    }
}
