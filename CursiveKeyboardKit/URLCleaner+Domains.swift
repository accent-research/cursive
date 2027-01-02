import Foundation

/// Host classification, Amazon path canonicalization, and two-tier tracking-parameter rules
/// for `URLCleaner`. Pure Foundation, zero networking, zero URL literals.
extension URLCleaner {
    private static let universalPrefixes = ["utm_", "mtm_", "pk_", "mc_", "hsa_", "_hs", "vero_"]
    private static let universalParams: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "gclsrc", "msclkid", "twclid",
        "ttclid", "li_fat_id", "yclid", "igshid", "igsh", "si", "ref_src", "ref_url",
        "spm", "mkt_tok", "vero_id", "oly_enc_id", "oly_anon_id", "_openstat",
        "rb_clickid", "s_cid", "wickedid", "epik", "guccounter", "guce_referrer",
        "guce_referrer_sig", "irclickid", "scid", "s_kwcid", "_branch_match_id",
        "_branch_referrer", "_gl", "_ga",
    ]

    private static let amazonTLDs: Set<String> = [
        "com", "ca", "co.uk", "de", "fr", "es", "it", "nl", "pl", "se", "com.be",
        "co.jp", "in", "com.au", "com.br", "com.mx", "sg", "ae", "sa", "com.tr",
        "eg", "ie", "co.za", "cn", "com.cn", "co.in",
    ]
    private static let ebayTLDs: Set<String> = [
        "com", "co.uk", "ca", "de", "fr", "es", "it", "nl", "pl", "com.au",
        "at", "ch", "be", "ie", "com.sg", "com.my", "ph", "com.hk", "co.jp",
    ]
    private static let amazonSubdomainPrefixes = ["www.", "m.", "smile."]
    private static let amazonPrefixes = ["pd_rd_", "pf_rd_"]
    private static let amazonParams: Set<String> = [
        "qid", "sr", "crid", "keywords", "sprefix", "dib", "dib_tag", "ref", "ref_",
        "psc", "th", "tag", "linkcode", "linkid", "ascsubtag", "asc_campaign",
        "asc_refurl", "asc_source", "camp", "creative", "creativeasin", "_encoding",
        "ie", "content-id", "smid",
    ]

    private static let youtubeParams: Set<String> = [
        "si", "pp", "ab_channel", "embeds_referring_euri",
        "embeds_referring_origin", "source_ve_path",
    ]
    private static let youtubeShareFeatures: Set<String> = [
        "", "shared", "share", "youtu.be", "emb_logo", "emb_title",
    ]
    private static let xParams: Set<String> = ["s", "t", "ref_src", "ref_url", "cn", "cxt"]
    private static let instagramParams: Set<String> = ["igsh", "igshid"]
    private static let tiktokParams: Set<String> = [
        "_t", "_r", "_d", "checksum", "sec_user_id", "share_app_id", "share_author_id",
        "share_item_id", "share_link_id", "social_share_type", "u_code", "ug_btm",
        "user_id", "timestamp", "preview_pb",
    ]
    private static let redditParams: Set<String> = [
        "share_id", "rdt", "ref", "ref_source", "$deep_link", "$3p",
    ]
    private static let spotifyParams: Set<String> = ["si", "nd", "context"]
    private static let linkedinParams: Set<String> = ["trk", "trkinfo", "lipi", "licu", "rcm"]
    private static let ebayParams: Set<String> = [
        "mkcid", "mkrid", "campid", "toolid", "mkevt", "customid",
        "amdata", "hash", "_trkparms", "_trksid",
    ]
    private static let articleParams: Set<String> = ["smid", "smtyp", "taid"]

    static func normalizedHost(_ rawHost: String) -> String {
        var host = rawHost.lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    static func hostMatches(_ lowerHost: String, domain: String) -> Bool {
        lowerHost == domain || lowerHost.hasSuffix("." + domain)
    }

    static func isAmazonRetailHost(_ lowerHost: String) -> Bool {
        let bare = stripRetailSubdomain(lowerHost)
        guard bare.hasPrefix("amazon.") else { return false }
        let tld = bare.dropFirst("amazon.".count)
        return amazonTLDs.contains(String(tld))
    }

    private static func isEbayHost(_ lowerHost: String) -> Bool {
        let bare = stripRetailSubdomain(lowerHost)
        guard bare.hasPrefix("ebay.") else { return false }
        let tld = bare.dropFirst("ebay.".count)
        return ebayTLDs.contains(String(tld))
    }

    private static func stripRetailSubdomain(_ lowerHost: String) -> String {
        for prefix in amazonSubdomainPrefixes where lowerHost.hasPrefix(prefix) {
            return String(lowerHost.dropFirst(prefix.count))
        }
        return lowerHost
    }

    private static func isASIN(_ segment: Substring) -> Bool {
        let bytes = segment.utf8
        guard bytes.count == 10 else { return false }
        return bytes.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
        }
    }

    /// Canonicalizes Amazon retail product paths to `/dp/<ASIN>` and trims trailing `/ref=...`
    /// segments on non-product Amazon pages. Returns `1` if the path changed, `0` otherwise.
    static func cleanPathIfNeeded(lowerHost: String, components: inout URLComponents) -> Int {
        guard isAmazonRetailHost(lowerHost) else { return 0 }
        let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        if let asin = amazonASIN(in: segments) {
            let canonical = "/dp/\(asin)"
            guard components.percentEncodedPath != canonical else { return 0 }
            components.percentEncodedPath = canonical
            return 1
        }
        var kept = segments
        var removed = false
        while let last = kept.last {
            let lower = last.lowercased()
            if lower == "ref" || lower.hasPrefix("ref=") {
                kept.removeLast()
                removed = true
            } else {
                break
            }
        }
        guard removed else { return 0 }
        components.percentEncodedPath = kept.isEmpty ? "" : "/" + kept.joined(separator: "/")
        return 1
    }

    private static func amazonASIN(in segments: [Substring]) -> String? {
        for index in segments.indices where segments[index].lowercased() == "dp" {
            let next = index + 1
            if next < segments.count, isASIN(segments[next]) {
                return segments[next].uppercased()
            }
        }
        if segments.count >= 3,
           segments[0].lowercased() == "gp",
           segments[1].lowercased() == "product",
           isASIN(segments[2])
        {
            return segments[2].uppercased()
        }
        if segments.count >= 4,
           segments[0].lowercased() == "gp",
           segments[1].lowercased() == "aw",
           segments[2].lowercased() == "d",
           isASIN(segments[3])
        {
            return segments[3].uppercased()
        }
        return nil
    }

    static func shouldRemoveQueryItem(name: String, value: String?, lowerHost: String) -> Bool {
        let lower = name.lowercased()
        if universalParams.contains(lower) || universalPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        return shouldRemoveDomainParam(lower: lower, value: value, lowerHost: lowerHost)
    }

    private static let domainParamSets: [(domain: String, params: Set<String>)] = [
        ("x.com", xParams),
        ("twitter.com", xParams),
        ("instagram.com", instagramParams),
        ("tiktok.com", tiktokParams),
        ("reddit.com", redditParams),
        ("spotify.com", spotifyParams),
        ("linkedin.com", linkedinParams),
        ("nytimes.com", articleParams),
        ("substack.com", articleParams),
    ]

    private static func shouldRemoveDomainParam(lower: String, value: String?, lowerHost: String) -> Bool {
        if hostMatches(lowerHost, domain: "youtube.com")
            || hostMatches(lowerHost, domain: "youtu.be")
            || hostMatches(lowerHost, domain: "youtube-nocookie.com")
        {
            if youtubeParams.contains(lower) { return true }
            if lower == "feature" {
                let decoded = (value?.removingPercentEncoding ?? value ?? "").lowercased()
                return youtubeShareFeatures.contains(decoded)
            }
            return false
        }
        if isAmazonRetailHost(lowerHost) {
            return amazonParams.contains(lower) || amazonPrefixes.contains(where: { lower.hasPrefix($0) })
        }
        if isEbayHost(lowerHost) {
            return ebayParams.contains(lower)
        }
        return domainParamSets.contains { hostMatches(lowerHost, domain: $0.domain) && $0.params.contains(lower) }
    }

    static func appendCleanedChunk(_ chunk: String, into state: inout ScanAccumulator) {
        let tokenStart = embeddedURLTokenStart(in: chunk) ?? chunk.startIndex
        if tokenStart > chunk.startIndex {
            state.output.append(contentsOf: chunk[..<tokenStart])
        }
        let parts = unwrapToken(String(chunk[tokenStart...]))
        if isValidHTTPURL(parts.core) {
            if let cleaned = cleanURL(parts.core) {
                state.foundURLs.append(cleaned.cleaned)
                state.cleanedLinkCount += 1
                state.removedCount += cleaned.removedCount
                state.output.append(parts.leading + cleaned.cleaned + parts.trailing)
            } else {
                state.foundURLs.append(parts.core)
                state.output.append(parts.leading + parts.core + parts.trailing)
            }
        } else {
            state.output.append(contentsOf: chunk[tokenStart...])
        }
    }

    /// Locates the start of an HTTP(S) URL (including immediately preceding wrapper characters)
    /// when glued to CJK or prose text without spaces, e.g. `看看（https://...）`.
    private static func embeddedURLTokenStart(in chunk: String) -> String.Index? {
        let lower = chunk.lowercased()
        let httpsRange = lower.range(of: httpsPrefix)
        let httpRange = lower.range(of: httpPrefix)
        let schemeLower: String.Index
        if let rhs = httpsRange?.lowerBound, let lhs = httpRange?.lowerBound {
            schemeLower = min(lhs, rhs)
        } else if let found = httpsRange?.lowerBound ?? httpRange?.lowerBound {
            schemeLower = found
        } else {
            return nil
        }
        let offset = lower.distance(from: lower.startIndex, to: schemeLower)
        var start = chunk.index(chunk.startIndex, offsetBy: offset)
        while start > chunk.startIndex {
            let prev = chunk.index(before: start)
            if leadingWrappers.contains(chunk[prev]) {
                start = prev
            } else {
                break
            }
        }
        return start
    }
}
