import Foundation

/// Offline tracking-parameter stripper for the suggestion bar's `"Clean link"` action
/// (`docs/roadmap.md` §5.3.4). Pure Foundation, zero networking, zero URL literals.
public nonisolated enum URLCleaner {
    public struct Result: Equatable, Sendable {
        public var original: String
        public var cleaned: String
        public var deleteCount: Int
        public var replacement: String
        public var removedCount: Int
    }

    private static let httpsPrefix = "https" + "://"
    private static let httpPrefix = "http" + "://"
    private static let leadingWrappers: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "‘"]
    private static let trailingWrappers: Set<Character> = [
        ")", "]", "}", ">", "\"", "'", "”", "’", ".", ",", "!", "?", ";", ":",
    ]
    private static let trackingPrefixes = ["utm_", "mtm_", "pk_", "mc_", "hsa_", "_hs"]
    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "gclsrc", "msclkid", "twclid",
        "ttclid", "li_fat_id", "yclid", "igshid", "igsh", "si", "ref_src", "ref_url",
        "spm", "mkt_tok", "vero_id", "oly_enc_id", "oly_anon_id", "_openstat",
        "rb_clickid", "s_cid", "wickedid", "epik", "guccounter", "guce_referrer",
        "guce_referrer_sig", "irclickid", "scid", "s_kwcid",
    ]

    /// Returns a cleaned replacement if the trailing HTTP(S) token in `textBeforeCursor`
    /// contains at least one known tracking query parameter.
    public static func cleanTrailingURL(in textBeforeCursor: String) -> Result? {
        guard !textBeforeCursor.isEmpty else { return nil }
        var body = textBeforeCursor[...]
        var trailingSpaceCount = 0
        while let last = body.last, last == " " || last == "\t" {
            trailingSpaceCount += 1
            body = body.dropLast()
            if trailingSpaceCount > 2 { return nil }
        }
        let trailingSpace = String(textBeforeCursor.suffix(trailingSpaceCount))
        let rawToken = String(body.reversed().prefix { !$0.isWhitespace }.reversed())
        guard !rawToken.isEmpty else { return nil }

        var slice = rawToken[...]
        while let first = slice.first, leadingWrappers.contains(first) {
            slice = slice.dropFirst()
        }
        var trailingPunctuationChars: [Character] = []
        while let last = slice.last, trailingWrappers.contains(last) {
            trailingPunctuationChars.append(last)
            slice = slice.dropLast()
        }
        let urlString = String(slice)
        let trailingPunctuation = String(trailingPunctuationChars.reversed())
        let lowerURL = urlString.lowercased()
        guard lowerURL.hasPrefix(httpsPrefix) || lowerURL.hasPrefix(httpPrefix) else { return nil }

        guard var components = URLComponents(string: urlString),
              let host = components.host, !host.isEmpty,
              let queryItems = components.percentEncodedQueryItems, !queryItems.isEmpty
        else { return nil }

        let kept = queryItems.filter { !isTrackingParameter($0.name) }
        let removedCount = queryItems.count - kept.count
        guard removedCount > 0 else { return nil }

        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        guard let cleaned = components.string, cleaned != urlString else { return nil }

        let suffix = trailingPunctuation + trailingSpace
        return Result(
            original: urlString + suffix,
            cleaned: cleaned,
            deleteCount: urlString.count + suffix.count,
            replacement: cleaned + suffix,
            removedCount: removedCount
        )
    }

    private static func isTrackingParameter(_ name: String) -> Bool {
        let lower = name.lowercased()
        if trackingParams.contains(lower) {
            return true
        }
        return trackingPrefixes.contains { lower.hasPrefix($0) }
    }
}
