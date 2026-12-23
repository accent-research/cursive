import CursiveKeyboardKit
import UIKit

/// Learning → Offensive words (user, 2026-11-20): slurs, or slurs and profanity, suggested less
/// (`OffensiveWordList`). Like words the user asks to see less of: still swiped when meant
/// clearly, never an automatic correction, and a word the user has used is as usual again.
extension KeyboardViewController {
    /// Loaded once per keyboard process, the first time the setting asks for it (nothing is
    /// loaded with it off). Tests set it directly.
    nonisolated(unsafe) static var sharedOffensiveWordsVersion: UInt64 = 0
    nonisolated(unsafe) static var sharedOffensiveWords: OffensiveWordList? {
        didSet { sharedOffensiveWordsVersion &+= 1 }
    }

    private var offensiveWordList: OffensiveWordList {
        if let list = Self.sharedOffensiveWords {
            return list
        }
        let bundle = Bundle(for: KeyboardViewController.self)
        let list = bundle.url(forResource: "OffensiveWords", withExtension: "tsv")
            .flatMap { OffensiveWordList(contentsOf: $0) } ?? OffensiveWordList(kinds: [:])
        Self.sharedOffensiveWords = list
        return list
    }

    /// The offensive words to suggest less with the current setting.
    var offensiveWordsToSuggestLess: Set<String> {
        guard activeLanguage.isEnglish else { return [] }
        let setting = keyboardView.settings.offensiveWords
        guard setting != .asUsual else { return [] }
        let learned = learnedWords
        return offensiveWordList.words(for: setting) { learned.count(of: $0) > 0 }
    }
}
