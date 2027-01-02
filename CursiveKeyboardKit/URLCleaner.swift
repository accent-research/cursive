import Foundation

/// Offline tracking-parameter and Amazon-path stripper shared by the keyboard's `"Clean link"`
/// bar chip, the Share-sheet action extension, and Shortcuts intents (`docs/roadmap.md` §5.3.4).
/// Pure Foundation, zero networking, zero URL literals.
public nonisolated enum URLCleaner {
    public struct Result: Equatable, Sendable {
        public var original: String
        public var cleaned: String
        public var deleteCount: Int
        public var replacement: String
        public var removedCount: Int
    }

    public struct ShareResult: Equatable, Sendable {
        public var text: String
        public var singleURL: URL?
        public var cleanedLinkCount: Int
        public var removedCount: Int
    }

    public struct TextScanResult: Equatable, Sendable {
        public var text: String
        public var foundURLs: [String]
        public var cleanedLinkCount: Int
        public var removedCount: Int
    }

    static let httpsPrefix = "https" + "://"
    static let httpPrefix = "http" + "://"
    static let leadingWrappers: Set<Character> = [
        "(", "[", "{", "<", "\"", "'", "“", "‘",
        "（", "【", "「", "『", "《",
    ]
    private static let trailingWrappers: Set<Character> = [
        ")", "]", "}", ">", "\"", "'", "”", "’", ".", ",", "!", "?", ";", ":",
        "）", "】", "」", "』", "》", "。", "、", "，", "！", "？", "；", "：",
    ]
    private static let closingToOpening: [Character: Character] = [
        ")": "(", "]": "[", "}": "{", ">": "<",
        "）": "（", "】": "【", "」": "「", "』": "『", "》": "《",
    ]

    /// Cleans a single HTTP(S) URL string. Returns `nil` when invalid, non-HTTP(S), or already clean.
    /// Guaranteed idempotent: calling `cleanURL` on a returned `cleaned` string returns `nil`.
    public static func cleanURL(_ urlString: String) -> (cleaned: String, removedCount: Int)? {
        let lowerURL = urlString.lowercased()
        guard lowerURL.hasPrefix(httpsPrefix) || lowerURL.hasPrefix(httpPrefix),
              var components = URLComponents(string: urlString),
              let rawHost = components.host, !rawHost.isEmpty
        else { return nil }

        let lowerHost = normalizedHost(rawHost)
        let pathRemoved = cleanPathIfNeeded(lowerHost: lowerHost, components: &components)
        var queryRemoved = 0
        if let queryItems = components.percentEncodedQueryItems, !queryItems.isEmpty {
            let kept = queryItems.filter {
                !shouldRemoveQueryItem(name: $0.name, value: $0.value, lowerHost: lowerHost)
            }
            queryRemoved = queryItems.count - kept.count
            if queryRemoved > 0 {
                components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
            }
        }
        let removedCount = pathRemoved + queryRemoved
        guard removedCount > 0, let cleaned = components.string, cleaned != urlString else { return nil }
        return (cleaned: cleaned, removedCount: removedCount)
    }

    /// Returns a cleaned replacement if the trailing HTTP(S) token in `textBeforeCursor`
    /// contains known tracking path segments or query parameters.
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

        let parts = unwrapToken(rawToken)
        guard let result = cleanURL(parts.core) else { return nil }
        let suffix = parts.trailing + trailingSpace
        return Result(
            original: parts.core + suffix,
            cleaned: result.cleaned,
            deleteCount: parts.core.count + suffix.count,
            replacement: result.cleaned + suffix,
            removedCount: result.removedCount
        )
    }

    /// Scans `text` for HTTP(S) URLs, preserving exact whitespace and wrapper punctuation while
    /// cleaning any links with tracking parameters or tracked Amazon paths.
    public static func cleanLinks(in text: String) -> TextScanResult {
        guard !text.isEmpty else {
            return TextScanResult(text: text, foundURLs: [], cleanedLinkCount: 0, removedCount: 0)
        }
        var state = ScanAccumulator(capacity: text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index].isWhitespace {
                let start = index
                while index < text.endIndex, text[index].isWhitespace {
                    index = text.index(after: index)
                }
                state.output.append(contentsOf: text[start ..< index])
            } else {
                let start = index
                while index < text.endIndex, !text[index].isWhitespace {
                    index = text.index(after: index)
                }
                appendCleanedChunk(String(text[start ..< index]), into: &state)
            }
        }
        return TextScanResult(
            text: state.output,
            foundURLs: state.foundURLs,
            cleanedLinkCount: state.cleanedLinkCount,
            removedCount: state.removedCount
        )
    }

    struct ScanAccumulator {
        var output: String
        var foundURLs: [String] = []
        var cleanedLinkCount = 0
        var removedCount = 0

        init(capacity: Int) {
            output = ""
            output.reserveCapacity(capacity)
        }
    }

    struct TokenParts {
        var leading: String
        var core: String
        var trailing: String
    }

    /// Extracts and cleans shared URLs or text links for the Share extension, clipboard button,
    /// and Shortcuts intents. Returns `nil` when no HTTP(S) URL is present.
    public static func cleanSharePayload(urls: [URL], texts: [String]) -> ShareResult? {
        let httpURLs = urls.filter { isHTTPScheme($0.scheme) }
        if !httpURLs.isEmpty {
            return cleanShareURLs(httpURLs)
        }
        let joined = texts.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        let scan = cleanLinks(in: joined)
        guard !scan.foundURLs.isEmpty else { return nil }
        let unique = deduplicated(scan.foundURLs)
        return makeShareResult(
            unique: unique,
            multiText: scan.text,
            cleanedLinkCount: scan.cleanedLinkCount,
            removedCount: scan.removedCount
        )
    }

    private static func cleanShareURLs(_ httpURLs: [URL]) -> ShareResult {
        var resolvedURLs: [String] = []
        var cleanedLinkCount = 0
        var removedCount = 0
        for url in httpURLs {
            let raw = url.absoluteString
            if let result = cleanURL(raw) {
                resolvedURLs.append(result.cleaned)
                cleanedLinkCount += 1
                removedCount += result.removedCount
            } else {
                resolvedURLs.append(raw)
            }
        }
        let unique = deduplicated(resolvedURLs)
        return makeShareResult(
            unique: unique,
            multiText: unique.joined(separator: "\n"),
            cleanedLinkCount: cleanedLinkCount,
            removedCount: removedCount
        )
    }

    private static func deduplicated(_ items: [String]) -> [String] {
        var unique: [String] = []
        var seen: Set<String> = []
        for item in items where seen.insert(item).inserted {
            unique.append(item)
        }
        return unique
    }

    private static func makeShareResult(
        unique: [String], multiText: String, cleanedLinkCount: Int, removedCount: Int
    ) -> ShareResult {
        if unique.count == 1, let first = unique.first {
            return ShareResult(
                text: first,
                singleURL: URL(string: first),
                cleanedLinkCount: cleanedLinkCount,
                removedCount: removedCount
            )
        }
        return ShareResult(
            text: multiText,
            singleURL: nil,
            cleanedLinkCount: cleanedLinkCount,
            removedCount: removedCount
        )
    }

    private static func isHTTPScheme(_ scheme: String?) -> Bool {
        guard let lower = scheme?.lowercased() else { return false }
        return lower == "http" || lower == "https"
    }

    static func isValidHTTPURL(_ string: String) -> Bool {
        let lower = string.lowercased()
        guard lower.hasPrefix(httpsPrefix) || lower.hasPrefix(httpPrefix),
              let components = URLComponents(string: string),
              let host = components.host
        else { return false }
        return !host.isEmpty
    }

    static func unwrapToken(_ rawToken: String) -> TokenParts {
        var slice = rawToken[...]
        var leadingChars: [Character] = []
        while let first = slice.first, leadingWrappers.contains(first) {
            leadingChars.append(first)
            slice = slice.dropFirst()
        }
        var trailingChars: [Character] = []
        while let last = slice.last, trailingWrappers.contains(last) {
            if let opener = closingToOpening[last] {
                let openCount = slice.reduce(0) { $0 + ($1 == opener ? 1 : 0) }
                let closeCount = slice.reduce(0) { $0 + ($1 == last ? 1 : 0) }
                // Only strip paired closing brackets when unbalanced (i.e. outer wrappers),
                // preserving Wikipedia/Markdown URLs like `/wiki/Keyboard_(computing)`.
                if closeCount <= openCount {
                    break
                }
            }
            trailingChars.append(last)
            slice = slice.dropLast()
        }
        return TokenParts(
            leading: String(leadingChars),
            core: String(slice),
            trailing: String(trailingChars.reversed())
        )
    }
}
