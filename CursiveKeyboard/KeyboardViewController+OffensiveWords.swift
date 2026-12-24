import CursiveKeyboardKit
import UIKit

/// Learning → Offensive words (user, 2026-11-20): slurs, or slurs and profanity, suggested less
/// (`OffensiveWordList`). Like words the user asks to see less of: still swiped when meant
/// clearly, never an automatic correction, and a word the user has used is as usual again.
extension KeyboardViewController {
    /// Loaded once per keyboard process, the first time the setting asks for it (nothing is
    /// loaded with it off). Tests set `sharedOffensiveWords` directly.
    nonisolated(unsafe) static var sharedOffensiveWordsVersion: UInt64 = 0
    nonisolated(unsafe) static var sharedOffensiveWords: OffensiveWordList? {
        didSet { sharedOffensiveWordsVersion &+= 1 }
    }

    nonisolated(unsafe) static var sharedOffensiveWordsByScope: [String: OffensiveWordList] = [:]

    private func offensiveWordList(for scope: String) -> OffensiveWordList {
        if let injected = Self.sharedOffensiveWords {
            return injected
        }
        if let cached = Self.sharedOffensiveWordsByScope[scope] {
            return cached
        }
        let bundle = Bundle(for: KeyboardViewController.self)
        let resourceName = scope == "en" ? "OffensiveWords" : "OffensiveWords-\(scope)"
        let list = bundle.url(forResource: resourceName, withExtension: "tsv")
            .flatMap { OffensiveWordList(contentsOf: $0) } ?? OffensiveWordList(kinds: [:])
        Self.sharedOffensiveWordsByScope[scope] = list
        return list
    }

    /// The offensive words to suggest less with the current setting and active language.
    var offensiveWordsToSuggestLess: Set<String> {
        let setting = keyboardView.settings.offensiveWords
        guard setting != .asUsual else { return [] }
        let learned = learnedWords
        return offensiveWordList(for: activeLanguage.learningScopeID)
            .words(for: setting) { learned.count(of: $0) > 0 }
    }
}
