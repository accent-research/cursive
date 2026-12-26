import Foundation

public extension KeyboardLanguage {
    private static let nonVariantByPrimary: [String: KeyboardLanguage] = {
        var map: [String: KeyboardLanguage] = [:]
        for lang in allCases {
            switch lang {
            case .enUS, .enGB, .enCA, .enAU, .frFR, .frCA, .zhHans, .zhHant:
                continue
            default:
                map[lang.rawValue.lowercased()] = lang
            }
        }
        return map
    }()

    /// Maps an ordered list of BCP-47 preferred language identifiers (such as
    /// `Locale.preferredLanguages`) to the first supported `KeyboardLanguage`,
    /// falling back to `.enUS`.
    static func bestMatch(for preferredLanguages: [String] = Locale.preferredLanguages) -> KeyboardLanguage {
        for identifier in preferredLanguages {
            let subtags = identifier
                .lowercased()
                .split(whereSeparator: { $0 == "-" || $0 == "_" })
                .map(String.init)
            guard var primary = subtags.first, !primary.isEmpty else { continue }
            switch primary {
            case "iw": primary = "he"
            case "in": primary = "id"
            case "nb", "nn": primary = "no"
            case "tl": primary = "fil"
            default: break
            }
            let rest = Set(subtags.dropFirst())
            switch primary {
            case "en":
                if rest.contains("gb") || rest.contains("uk") { return .enGB }
                if rest.contains("ca") { return .enCA }
                if rest.contains("au") || rest.contains("nz") { return .enAU }
                return .enUS
            case "fr":
                return rest.contains("ca") ? .frCA : .frFR
            case "zh":
                let isTraditional = rest.contains("hant")
                    || rest.contains("tw")
                    || rest.contains("hk")
                    || rest.contains("mo")
                return isTraditional ? .zhHant : .zhHans
            default:
                if let matched = nonVariantByPrimary[primary] {
                    return matched
                }
            }
        }
        return .enUS
    }
}
