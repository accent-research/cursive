@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Learning → Offensive words (user, 2026-11-20: "there are some unfortunately quite risky
/// suggestions near common words like 'bigger'"). Placeholder words stand in for the list here,
/// except where the real list is read; no test spells one out.
@MainActor
@Suite(.serialized)
struct OffensiveWordsTests {
    private static let placeholders = OffensiveWordList(kinds: ["zorblat": .slur, "frazzit": .profanity])

    @Test func eachLevelSuggestsItsWordsLessAndAWordInUseAsUsual() {
        let list = Self.placeholders
        let unused = { (_: String) in false }
        #expect(KeyboardSettings.defaults.offensiveWords == .slurs)
        #expect(list.words(for: .asUsual, usedByUser: unused).isEmpty)
        #expect(list.words(for: .slurs, usedByUser: unused) == ["zorblat"])
        #expect(list.words(for: .slursAndProfanity, usedByUser: unused) == ["zorblat", "frazzit"])
        #expect(list.words(for: .slursAndProfanity) { $0 == "frazzit" } == ["zorblat"], "used: as usual")
        #expect(OffensiveWordList(tsv: "zorblat\tslur\nfrazzit\tprofanity\nbad line\n").kinds == list.kinds)
    }

    @Test func theKeyboardSuggestsThemLessAndTheDecoderRanksThemDown() throws {
        let saved = KeyboardViewController.sharedOffensiveWords
        KeyboardViewController.sharedOffensiveWords = Self.placeholders
        defer { KeyboardViewController.sharedOffensiveWords = saved }
        for (setting, expected) in [
            (OffensiveWordSetting.asUsual, Set<String>()), (.slurs, ["zorblat"]),
            (.slursAndProfanity, ["zorblat", "frazzit"]),
        ] {
            var settings = KeyboardHarness.testSettings
            settings.offensiveWords = setting
            let keyboard = try KeyboardHarness(settings: settings)
            let controller = keyboard.controller
            let lexicon = try #require(controller.lexicon)
            let engine = try #require(TestModels.engine(lexicon: lexicon))
            controller.decoderEngine = engine
            controller.updatePersonalization()
            #expect(controller.offensiveWordsToSuggestLess == expected, "\(setting)")
            #expect(controller.suggestedLessWords.isSuperset(of: expected))
            for word in expected {
                #expect(controller.decoderEngine?.demotionPenalties[word] == SwipeDecoderEngine.demotedPenalty)
            }
        }
    }

    @Test func aWordTheUserUsesIsSuggestedAsUsual() throws {
        let saved = KeyboardViewController.sharedOffensiveWords
        KeyboardViewController.sharedOffensiveWords = Self.placeholders
        defer { KeyboardViewController.sharedOffensiveWords = saved }
        var settings = KeyboardHarness.testSettings
        settings.offensiveWords = .slursAndProfanity
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.controller.learnedWords.record("frazzit")
        #expect(keyboard.controller.offensiveWordsToSuggestLess == ["zorblat"])
    }

    /// The reported case: a swipe through "bigger" doesn't come out as a slur with the setting
    /// on. Reads the bundled list (built by scripts/fetch-offensive-words.sh).
    @Test(.enabled(if: TestModels.appex != nil)) func biggerStaysBiggerWithSlursLess() throws {
        let appex = try #require(TestModels.appex)
        let list = try #require(OffensiveWordList(contentsOf: appex.appending(path: "OffensiveWords.tsv")))
        let slurs = list.words(for: .slurs) { _ in false }
        #expect(!slurs.isEmpty)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        for word in slurs {
            #expect(!lexicon.lookup(word).isEmpty, "only words the dictionary has")
        }
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        engine
            .demotionPenalties = Dictionary(uniqueKeysWithValues: slurs.map { ($0, SwipeDecoderEngine.demotedPenalty) })
        // "bigger" swiped through the keys' centres.
        let keyboard = KeyboardView(theme: .amber)
        keyboard.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        keyboard.layoutIfNeeded()
        let keys = keyboard.swipeKeys()
        let centres = "bigger".compactMap { char in keys.first { $0.label == String(char) }?.center }
        var points: [SwipePoint] = []
        for (index, (start, end)) in zip(centres, centres.dropFirst()).enumerated() {
            for step in 0 ..< 10 {
                let frac = Double(step) / 10
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac,
                    time: Double(index * 10 + step) * 0.01
                ))
            }
        }
        let words = engine.decode(SwipePath(points: points, width: 430, height: 230), keys: keys, context: [])
        let first = try #require(words.first)
        #expect(!slurs.contains(first) && !slurs.contains(first.lowercased()))
        #expect(first.lowercased() == "bigger")
    }

    @Test(.enabled(if: TestModels.appex != nil)) func nonEnglishBundledListsLoadAndHandleMissingScopes() throws {
        let appex = try #require(TestModels.appex)
        let saved = KeyboardViewController.sharedOffensiveWords
        let savedByScope = KeyboardViewController.sharedOffensiveWordsByScope
        KeyboardViewController.sharedOffensiveWords = nil
        KeyboardViewController.sharedOffensiveWordsByScope = [:]
        defer {
            KeyboardViewController.sharedOffensiveWords = saved
            KeyboardViewController.sharedOffensiveWordsByScope = savedByScope
        }
        let scopes = ["es", "de", "ru", "tr", "ar", "ko", "zh-Hans", "zh-Hant", "ja", "hi", "th"]
        for scope in scopes {
            let list = try #require(
                OffensiveWordList(contentsOf: appex.appending(path: "OffensiveWords-\(scope).tsv")),
                "Missing bundled OffensiveWords-\(scope).tsv"
            )
            let allWords = list.words(for: .slursAndProfanity) { _ in false }
            #expect(!allWords.isEmpty, "Expected entries in OffensiveWords-\(scope).tsv")
        }
        var settings = KeyboardHarness.testSettings
        settings.offensiveWords = .slursAndProfanity
        let harness = try KeyboardHarness(settings: settings)
        harness.controller.activeLanguage = .kk
        #expect(harness.controller.offensiveWordsToSuggestLess.isEmpty)
    }
}
