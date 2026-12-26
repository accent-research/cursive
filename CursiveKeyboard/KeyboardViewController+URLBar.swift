import CursiveKeyboardKit
import UIKit

/// Address-bar and inline-URL post-period spacing suppression plus the URL context bar.
extension KeyboardViewController {
    static let httpsScheme = "https" + "://"
    static let httpScheme = "http" + "://"
    static let wwwPrefix = "www."

    private static let completedTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int",
        "io", "dev", "app", "ai", "uk", "ca", "de", "fr", "jp", "au",
    ]
    private static let inlineSchemeTriggers: Set<String> = ["http:", "https:", "http:/", "https:/"]
    private static let leadingTokenWrappers: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "‘"]
    private static let excludedURLBarTypes: Set<UITextContentType> = [
        .oneTimeCode, .creditCardNumber, .creditCardSecurityCode,
        .username, .password, .newPassword, .emailAddress,
    ]

    struct URLBarChip: Equatable, Sendable {
        var title: String
        var deleteCount: Int
        var insertText: String
        var undoOriginal: String?
    }

    /// True for address, URL, search, and browser-omnibox fields where static URL chips belong.
    var isURLBarField: Bool {
        let proxy = textDocumentProxy
        guard !isFieldBlind, proxy.isSecureTextEntry != true else { return false }
        let keyboard = proxy.keyboardType ?? .default
        if keyboard == .URL || keyboard == .webSearch { return true }
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        if contentType == .URL { return true }
        if proxy.returnKeyType == .go, proxy.autocapitalizationType == UITextAutocapitalizationType.none {
            if let contentType, Self.excludedURLBarTypes.contains(contentType) { return false }
            return Self.allowsBrowserOmniboxKeyboard(keyboard)
        }
        return false
    }

    private static func allowsBrowserOmniboxKeyboard(_ keyboard: UIKeyboardType) -> Bool {
        switch keyboard {
        case .emailAddress, .numberPad, .phonePad, .numbersAndPunctuation,
             .decimalPad, .namePhonePad, .asciiCapableNumberPad:
            false
        default:
            true
        }
    }

    /// Ordinary text fields where explicit `http:` / `https:` prefixes offer `://` completion.
    var allowsInlineURLSchemeBar: Bool {
        !isURLBarField && !isSensitiveField && !isFieldBlind && textDocumentProxy.autocorrectionType != .no
    }

    /// Suppresses spaces after `.` in URL/search/email/identifier fields and inline URL tokens.
    func suppressesPeriodAutoSpace(before textBeforeDot: String) -> Bool {
        if isURLBarField { return true }
        let proxy = textDocumentProxy
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        if (proxy.keyboardType ?? .default) == .emailAddress || contentType == .emailAddress { return true }
        if proxy.autocapitalizationType == UITextAutocapitalizationType.none,
           proxy.autocorrectionType == UITextAutocorrectionType.no
        {
            return true
        }
        return Self.isInlineURLTokenBeforePeriod(textBeforeDot)
    }

    /// Whether a swiped word after `text` should be preceded by an automatic space.
    func needsSpaceBeforeSwipedWord(after text: String) -> Bool {
        guard activeLanguage.usesWordSpaces else { return false }
        if text.last == ".", suppressesPeriodAutoSpace(before: String(text.dropLast())) {
            return false
        }
        return PunctuationSpacing.needsSpaceBeforeWord(after: text)
    }

    private static func trailingURLToken(in text: String) -> String {
        let suffix = text.reversed().prefix { !$0.isWhitespace }.reversed()
        let unwrapped = suffix.drop { leadingTokenWrappers.contains($0) }
        return String(unwrapped)
    }

    private static func isInlineURLTokenBeforePeriod(_ textBeforeDot: String) -> Bool {
        let lower = trailingURLToken(in: textBeforeDot).lowercased()
        return lower.contains("://") || lower == "www" || lower.hasPrefix(wwwPrefix)
    }

    /// Computes URL quick-insert chips (and offline `"Clean link"`) from a synchronous snapshot.
    static func urlBarChips(
        isURLBar: Bool, allowsInlineScheme: Bool, before: String, after: String,
        cleanLinkTitle: String? = nil
    ) -> [URLBarChip?]? {
        guard !WordAtCursor.startsWord(after),
              after.isEmpty || after.first?.isWhitespace == true
        else { return nil }
        if let cleanLinkTitle, let clean = URLCleaner.cleanTrailingURL(in: before) {
            return [
                nil,
                .init(
                    title: cleanLinkTitle,
                    deleteCount: clean.deleteCount,
                    insertText: clean.replacement,
                    undoOriginal: clean.original
                ),
                nil,
            ]
        }
        if isURLBar {
            return urlFieldChips(for: before)
        }
        guard allowsInlineScheme else { return nil }
        let token = trailingURLToken(in: before)
        guard inlineSchemeTriggers.contains(token.lowercased()) else { return nil }
        return [
            .init(title: httpScheme, deleteCount: token.count, insertText: httpScheme),
            .init(title: httpsScheme, deleteCount: token.count, insertText: httpsScheme),
            nil,
        ]
    }

    private static func urlFieldChips(for before: String) -> [URLBarChip?]? {
        if before.isEmpty {
            return [
                .init(title: httpScheme, deleteCount: 0, insertText: httpScheme),
                .init(title: httpsScheme, deleteCount: 0, insertText: httpsScheme),
                .init(title: wwwPrefix, deleteCount: 0, insertText: wwwPrefix),
            ]
        }
        guard !before.contains(where: \.isWhitespace) else { return nil }
        let lower = before.lowercased()
        if lower != httpsScheme, lower != httpScheme,
           httpsScheme.hasPrefix(lower) || httpScheme.hasPrefix(lower)
        {
            return [
                .init(title: httpScheme, deleteCount: before.count, insertText: httpScheme),
                .init(title: httpsScheme, deleteCount: before.count, insertText: httpsScheme),
                nil,
            ]
        }
        if lower == httpsScheme || lower == httpScheme {
            return [nil, .init(title: wwwPrefix, deleteCount: 0, insertText: wwwPrefix), nil]
        }
        if lower != wwwPrefix, wwwPrefix.hasPrefix(lower) {
            return [
                nil,
                .init(title: wwwPrefix, deleteCount: before.count, insertText: wwwPrefix),
                .init(title: ".com", deleteCount: 0, insertText: ".com"),
            ]
        }
        return domainTLDChips(for: before, lower: lower)
    }

    private static func domainTLDChips(for before: String, lower: String) -> [URLBarChip?]? {
        var host = lower[...]
        if host.hasPrefix(httpsScheme) {
            host = host.dropFirst(httpsScheme.count)
        } else if host.hasPrefix(httpScheme) {
            host = host.dropFirst(httpScheme.count)
        }
        if host.hasPrefix(wwwPrefix) {
            host = host.dropFirst(wwwPrefix.count)
        }
        guard !host.isEmpty,
              !host.contains(where: { $0 == "/" || $0 == "?" || $0 == "#" }),
              host.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        if !before.hasSuffix("."), let dot = host.lastIndex(of: ".") {
            let tld = host[host.index(after: dot)...]
            if completedTLDs.contains(String(tld)) { return nil }
        }
        let deleteCount = before.hasSuffix(".") ? 1 : 0
        return [
            .init(title: ".org", deleteCount: deleteCount, insertText: ".org"),
            .init(title: ".com", deleteCount: deleteCount, insertText: ".com"),
            .init(title: ".net", deleteCount: deleteCount, insertText: ".net"),
        ]
    }

    func currentURLBarChips(before text: String, after: String) -> [URLBarChip?]? {
        guard suggestions == nil else { return nil }
        let proxy = textDocumentProxy
        let isSecure = proxy.isSecureTextEntry == true
        let isURLBar = isURLBarField
        let allowsInline = !isURLBar && !isSensitiveField && !isFieldBlind && proxy.autocorrectionType != .no
        let cleanTitle: String? = !isFieldBlind && !isSecure
            ? String(localized: "Clean link", bundle: KeyboardStrings.bundle)
            : nil
        return Self.urlBarChips(
            isURLBar: isURLBar,
            allowsInlineScheme: allowsInline,
            before: text,
            after: after,
            cleanLinkTitle: cleanTitle
        )
    }

    func showURLBarChips(_ chips: [URLBarChip?]) {
        typingSession.bar.clearOverlay()
        suggestionBar.showActions(chips.map { chip in
            chip.map { chip in
                .init(title: chip.title) { [weak self] in self?.applyURLBarChip(chip) }
            }
        })
    }

    func applyURLBarChip(_ chip: URLBarChip) {
        discardPendingBarWork()
        suggestions = nil
        isRecalled = false
        recalledAfterCount = 0
        pendingPunctuationSpace = nil
        automaticSpace = nil
        doubleSpacePeriodContext = nil
        retroactiveUndoBar = nil
        lastRetroactiveCorrection = nil
        lastCorrection = nil
        pendingWordDeleteUndo = nil
        lastPairRevision = nil
        isComposingHangul = false
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        for _ in 0 ..< chip.deleteCount {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(chip.insertText)
        if let undoOriginal = chip.undoOriginal {
            let expectedBefore = String(before.dropLast(min(chip.deleteCount, before.count))) + chip.insertText
            smartPunctuationUndo = SmartPunctuationUndo(
                expectedBefore: expectedBefore,
                replacement: chip.insertText,
                original: undoOriginal,
                hadAutomaticSpace: false,
                hadPendingPunctuationSpace: false
            )
        } else {
            smartPunctuationUndo = nil
        }
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }
}
