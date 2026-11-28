@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The KASROZ and ClearFlow practice mode (user, 2026-11-25; `LayoutPractice.swift`).
struct LayoutPracticeTests {
    func common() -> [String]? {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        return Lexicon(contentsOf: url).map { LayoutPractice.commonWords(from: $0, excluding: ["the"], limit: 3000) }
    }

    @Test(arguments: LayoutPractice.layouts)
    func everyLevelHasEnoughOfTheRightWords(_ layout: LetterLayout) throws {
        guard let common = common() else { return }
        #expect(!common.contains("the"), "excluded words stay out")
        #expect(common.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLowercase } })
        let levels = LayoutPractice.levels(for: layout, common: common)
        #expect(levels.map(\.kind) == PracticeLevel.Kind.allCases)
        let middle = LayoutPractice.busiestLetters
        let outer = LayoutPractice.otherLetters(of: layout)
        #expect(middle.count == 10 && outer.count == 16)
        for level in levels {
            #expect(level.items.count >= level.rounds, "\(level.kind)")
        }
        #expect(levels[0].items.allSatisfy { Set($0).isSubset(of: middle) })
        #expect(levels[1].items == Array(common.prefix(25)))
        #expect(levels[3].items.allSatisfy { $0.contains(where: outer.contains) })
    }

    @Test func theSentencesUseEveryLetter() {
        let letters = Set(LayoutPractice.sentences.joined().lowercased().filter(\.isLetter))
        #expect(letters.count == 26)
    }

    @Test func answersAreComparedWithoutCaseOrPunctuation() {
        #expect(LayoutPractice.normalised("  Don’t, ") == "don't")
        #expect(LayoutPractice.normalised("See  you at home tonight.") == "see you at home tonight")
    }

    @Test func aRoundCountsRightAnswersStreaksAndStars() {
        let level = PracticeLevel(kind: .top25, items: ["the", "of", "and", "to"])
        var generator = SystemRandomNumberGenerator()
        let start = Date(timeIntervalSince1970: 0)
        var session = PracticeSession(level: level, now: start, using: &generator)
        #expect(session.items.count == 20, "short lists repeat to fill a round")
        for index in 0 ..< 20 {
            let target = session.target ?? ""
            let typed = index == 7 ? "wrong" : target.capitalized
            let right = session.submit(typed, now: start.addingTimeInterval(Double(index + 1)))
            #expect(right == (index != 7))
        }
        #expect(session.isFinished && session.correct == 19 && session.bestStreak == 12)
        #expect(session.accuracy == 0.95)
        #expect(session.stars == 1, "90 % in time at the first timer earns the first star")
        let extra = session.submit("more")
        #expect(!extra, "nothing after the end")
    }

    /// 2026-11-25: every word is timed; the timer is the next star's, shorter as stars are earned.
    @Test func eachStarIsPlayedAtAShorterTimer() {
        let level = PracticeLevel(kind: .top100, items: ["word"])
        let sentences = PracticeLevel(kind: .sentences, items: ["see you at home tonight"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        let limits = (0 ... 3).map { PracticeSession(level: level, stars: $0, now: start, using: &generator).timeLimit }
        #expect(limits == [8, 3.5, 2.5, 2.5])
        #expect(PracticeSession(level: sentences, stars: 1, now: start, using: &generator).timeLimit == 3.5 * 5 + 1)
        func stars(right: Int, timeouts: Int, tier: Int) -> Int {
            var session = PracticeSession(level: level, stars: tier, now: start, using: &generator)
            for index in 0 ..< 20 {
                if index < timeouts {
                    session.timeOut(now: start)
                } else {
                    session.submit(index - timeouts < right ? "word" : "x", now: start)
                }
            }
            return session.stars
        }
        #expect(stars(right: 18, timeouts: 0, tier: 0) == 1)
        #expect(stars(right: 18, timeouts: 0, tier: 1) == 2)
        #expect(stars(right: 18, timeouts: 0, tier: 2) == 3)
        #expect(stars(right: 17, timeouts: 0, tier: 2) == 0, "below 90 %")
        #expect(stars(right: 17, timeouts: 3, tier: 0) == 0, "running out of time is a miss")
        var session = PracticeSession(level: level, now: start, using: &generator)
        #expect(session.timeLeft(now: start.addingTimeInterval(2)) == 6)
        session.submit("word", now: start.addingTimeInterval(2))
        #expect(session.timeLeft(now: start.addingTimeInterval(3)) == 7, "each word gets its own clock")
    }

    @Test func aStarOpensTheNextLevelAndBestsAreKept() throws {
        var records = PracticeRecords()
        #expect(records.isUnlocked(.kasroz, .busiestKeys))
        #expect(!records.isUnlocked(.kasroz, .top25))
        let level = PracticeLevel(kind: .busiestKeys, items: ["sort"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        var good = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { good.submit("sort", now: start.addingTimeInterval(30)) }
        let better = records.note(good, layout: .kasroz)
        #expect(better == .newStar)
        #expect(records.isUnlocked(.kasroz, .top25))
        #expect(!records.isUnlocked(.clearflow, .top25), "per layout")
        var worse = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { worse.submit("x", now: start.addingTimeInterval(30)) }
        let changed = records.note(worse, layout: .kasroz)
        #expect(changed == .nothing, "a worse round changes nothing")
        let defaults = try #require(UserDefaults(suiteName: "LayoutPracticeTests.\(UUID().uuidString)"))
        records.save(to: defaults)
        #expect(PracticeRecords.load(from: defaults) == records)
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): a word that lands just after its time ran out was judged as the
    /// next word's answer. After a timeout the missed word stays up, and whatever lands next only
    /// moves on; the next word's clock starts then.
    @Test func aLateWordOnlyMovesOnAfterATimeout() {
        let level = PracticeLevel(kind: .top25, items: ["the", "of"])
        var generator = SystemRandomNumberGenerator()
        let start = Date(timeIntervalSince1970: 0)
        var session = PracticeSession(level: level, now: start, using: &generator)
        let first = session.shown
        session.timeOut(now: start.addingTimeInterval(5))
        #expect(session.isWaitingAfterTimeout)
        #expect(session.shown == first, "the missed word stays up")
        #expect(session.results == [false])
        let late = session.submit(first ?? "", now: start.addingTimeInterval(6))
        #expect(!late, "a late word earns nothing")
        #expect(session.results == [false], "and isn't counted against the next word")
        #expect(!session.isWaitingAfterTimeout)
        #expect(session.timeLeft(now: start.addingTimeInterval(7)) == 7, "the next clock starts when it shows")
        let next = session.shown ?? ""
        let right = session.submit(next, now: start.addingTimeInterval(8))
        #expect(right)
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: practice is for swiping; tapped letters are dropped.
    @Test func tappedLettersAreDropped() {
        #expect(LayoutPractice.isTappedLetter(old: "", new: "t"))
        #expect(LayoutPractice.isTappedLetter(old: "th", new: "the"))
        #expect(!LayoutPractice.isTappedLetter(old: "", new: "the"), "a swipe lands whole")
        #expect(!LayoutPractice.isTappedLetter(old: "see you", new: "see you "), "a space isn't a letter")
        #expect(LayoutPractice.isTappedLetter(old: "", new: "a"), "no one-letter words to swipe")
        #expect(!LayoutPractice.isTappedLetter(old: "the", new: "th"), "deleting")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): 12 of 20 showed "New star!" because any better score counted.
    /// Only a star earned for the first time is a new star; other bests are new bests.
    @Test func aLosingRoundIsNoNewStar() {
        let level = PracticeLevel(kind: .busiestKeys, items: ["sort"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        var records = PracticeRecords()
        var losing = PracticeSession(level: level, now: start, using: &generator)
        for index in 0 ..< 20 { losing.submit(index < 12 ? "sort" : "x", now: start.addingTimeInterval(30)) }
        #expect(losing.stars == 0)
        let first = records.note(losing, layout: .kasroz)
        #expect(first == .newBest, "a first score is a best, not a star")
        var winning = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { winning.submit("sort", now: start.addingTimeInterval(30)) }
        let second = records.note(winning, layout: .kasroz)
        #expect(second == .newStar)
        let again = records.note(winning, layout: .kasroz)
        #expect(again == .nothing)
    }

    /// The first star is generous to newcomers (user, 2026-11-25).
    @Test func theFirstStarHasTheLongestTimer() {
        #expect(PracticeSession.limits == [8, 3.5, 2.5])
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): "off" kept coming out as "of". A doubled letter is the same
    /// key, so the two swipes are the same shape; the keyboard picks the commoner word. A word
    /// that differs from the target only in doubled letters counts as right.
    @Test func aDoubledLetterTheSwipeCantShowIsNoMiss() {
        let level = PracticeLevel(kind: .top100, items: ["off"])
        var generator = SystemRandomNumberGenerator()
        var session = PracticeSession(level: level, using: &generator)
        let right = session.submit("of")
        #expect(right)
        #expect(LayoutPractice.sameShape("to", "too"))
        #expect(LayoutPractice.sameShape("see you", "se you"))
        #expect(!LayoutPractice.sameShape("of", "on"))
        #expect(!LayoutPractice.sameShape("off", "oaf"))
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): after a star, "Faster timer" opened with QWERTY. The layout is
    /// lent for practice and given back once, to the user's own, however often it's borrowed.
    @Test func theKeyboardIsLentAndGivenBackOnce() throws {
        var settings = KeyboardSettings.defaults
        settings.letterLayout = .qwerty
        let defaults = try #require(UserDefaults(suiteName: "LayoutPracticeTests.\(UUID().uuidString)"))
        let lending = KeyboardLending(defaults: defaults)
        #expect(lending.borrow(&settings, for: .kasroz))
        #expect(!lending.borrow(&settings, for: .kasroz), "already lent")
        #expect(settings.letterLayout == .kasroz)
        lending.giveBack(&settings)
        #expect(settings.letterLayout == .qwerty)
        settings.letterLayout = .dvorak // changed elsewhere afterwards
        lending.giveBack(&settings)
        #expect(settings.letterLayout == .dvorak, "given back only once")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: players pick the difficulty; each opens with a star at the one before.
    @Test func difficultiesOpenWithStars() {
        var records = PracticeRecords()
        #expect(records.difficulties(.kasroz, .top25) == 0 ... 0)
        let level = PracticeLevel(kind: .top25, items: ["the"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        for tier in 0 ..< 3 {
            var session = PracticeSession(level: level, stars: tier, now: start, using: &generator)
            for _ in 0 ..< 20 { session.submit("the", now: start) }
            records.note(session, layout: .kasroz)
            #expect(records.difficulties(.kasroz, .top25) == 0 ... min(tier + 1, 2))
        }
        #expect(records.record(.kasroz, .top25).stars == 3)
        #expect(records.difficulties(.clearflow, .top25) == 0 ... 0, "per layout")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): "Next level" showed after a round that missed the 90 %, because
    /// an earlier star had opened the next level. It's offered only after a round that passed.
    @Test func nextLevelIsOfferedOnlyAfterAPassingRound() {
        let level = PracticeLevel(kind: .busiestKeys, items: ["sort"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        var records = PracticeRecords()
        var passed = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { passed.submit("sort", now: start) }
        records.note(passed, layout: .kasroz)
        #expect(records.offersNextLevel(after: passed, layout: .kasroz))
        var failed = PracticeSession(level: level, stars: 1, now: start, using: &generator)
        for index in 0 ..< 20 { failed.submit(index < 12 ? "sort" : "x", now: start) }
        records.note(failed, layout: .kasroz)
        #expect(records.isUnlocked(.kasroz, .top25), "still open from the earlier star")
        #expect(!records.offersNextLevel(after: failed, layout: .kasroz))
        let lastLevel = PracticeLevel(kind: .sentences, items: ["a b"])
        var last = PracticeSession(level: lastLevel, now: start, using: &generator)
        for _ in 0 ..< 5 { last.submit("a b", now: start) }
        #expect(!records.offersNextLevel(after: last, layout: .kasroz), "no level after the last")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25 (play-testing): "its" swiped as "it's" was a miss. An apostrophe isn't on the
    /// swipe's path either, so it doesn't count against it.
    @Test func anApostropheTheSwipeCantShowIsNoMiss() {
        #expect(LayoutPractice.sameShape("it's", "its"))
        #expect(LayoutPractice.sameShape("its", "It’s"))
        #expect(LayoutPractice.sameShape("well", "we'll"))
        #expect(!LayoutPractice.sameShape("its", "is"))
        let level = PracticeLevel(kind: .top100, items: ["its"])
        var generator = SystemRandomNumberGenerator()
        var session = PracticeSession(level: level, using: &generator)
        let right = session.submit("it's")
        #expect(right)
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: the round's drawing helps by difficulty.
    @Test func theDrawingHelpsLessAtHarderDifficulties() {
        let easy = LayoutPractice.hint(for: "That", difficulty: 0)
        #expect(easy.keys == Set("tha") && easy.start == "t")
        let medium = LayoutPractice.hint(for: "that", difficulty: 1)
        #expect(medium.keys == Set("tha") && medium.start == nil)
        let hard = LayoutPractice.hint(for: "that", difficulty: 2)
        #expect(hard.keys.isEmpty && hard.start == nil)
        #expect(LayoutPractice.nextWord(of: "see you at home", after: "") == "see")
        #expect(LayoutPractice.nextWord(of: "see you at home", after: "See you") == "at")
        #expect(LayoutPractice.nextWord(of: "it's me", after: "it’s") == "me")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: an app closed for good during practice left the keyboard on the practised
    /// layout. The user's own is kept on disk and goes back at the next launch.
    @Test func aLayoutLentWhenTheAppWasClosedGoesBackAtLaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "LayoutPracticeTests.\(UUID().uuidString)"))
        var settings = KeyboardSettings.defaults
        settings.letterLayout = .dvorak
        KeyboardLending(defaults: defaults).borrow(&settings, for: .kasroz)
        // The app is closed here; a new launch has a new lending.
        KeyboardLending.restoreLeftOver(&settings, defaults: defaults)
        #expect(settings.letterLayout == .dvorak)
        KeyboardLending.restoreLeftOver(&settings, defaults: defaults)
        #expect(settings.letterLayout == .dvorak, "only once")
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: "questionable two letter words like et and de" in the busiest keys.
    @Test func onlyEverydayShortWords() throws {
        guard let common = common() else { return }
        let short = common.filter { $0.count <= 2 }
        #expect(!short.contains("et") && !short.contains("de"))
        #expect(short.allSatisfy(LayoutPractice.everydayShortWords.contains))
        #expect(short.contains("to") && short.contains("in"))
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: the results list each prompted word with its time and outcome, and offer the
    /// next difficulty on the same level after a pass.
    @Test func aRoundKeepsEachTryAndOffersTheNextDifficulty() {
        let level = PracticeLevel(kind: .top25, items: ["the"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        var session = PracticeSession(level: level, now: start, using: &generator)
        session.submit("The", now: start.addingTimeInterval(1.5))
        session.submit("thy", now: start.addingTimeInterval(3))
        session.timeOut(now: start.addingTimeInterval(11))
        #expect(session.entries.map(\.typed) == ["the", "thy", ""])
        #expect(session.entries.map(\.seconds) == [1.5, 1.5, 8])
        #expect(session.entries.map(\.isRight) == [true, false, false])
        #expect(session.entries.map(\.timedOut) == [false, false, true])
        session.submit("late", now: start.addingTimeInterval(12)) // moves on only
        #expect(session.entries.count == 3)
        #expect(session.entries[2].typed == "late", "the word that landed late is shown with the timeout")
        #expect(!session.entries[2].isRight)

        var records = PracticeRecords()
        var passed = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { passed.submit("the", now: start) }
        records.note(passed, layout: .kasroz)
        #expect(records.offersNextDifficulty(after: passed, layout: .kasroz))
        var hard = PracticeSession(level: level, stars: 2, now: start, using: &generator)
        for _ in 0 ..< 20 { hard.submit("the", now: start) }
        records.note(hard, layout: .kasroz)
        #expect(!records.offersNextDifficulty(after: hard, layout: .kasroz), "none after Hard")
        var failed = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { failed.submit("x", now: start) }
        #expect(!records.offersNextDifficulty(after: failed, layout: .kasroz))
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: "if there are any one letter words they should be removed".
    @Test func noOneLetterWords() throws {
        #expect(LayoutPractice.sentences.allSatisfy { !$0.split(separator: " ").contains { $0.count == 1 } })
        guard let common = common() else { return }
        for layout in LayoutPractice.layouts {
            for level in LayoutPractice.levels(for: layout, common: common) where level.kind != .sentences {
                #expect(level.items.allSatisfy { $0.count >= 2 }, "\(level.kind)")
            }
        }
    }
}

extension LayoutPracticeTests {
    /// 2026-11-25: QWERTY too, for learning to swipe and as a benchmark; every layout has its text.
    @Test func qwertyIsPractisedToo() {
        #expect(LayoutPractice.layouts == [.qwerty, .kasroz, .clearflow])
        for layout in LayoutPractice.layouts {
            #expect(!LayoutPractice.origin(of: layout).isEmpty)
            #expect(!LayoutPractice.benefits(of: layout).isEmpty)
            #expect(LayoutPractice.realSwipes(of: layout).contains(layout.title))
        }
        var records = PracticeRecords()
        #expect(!records.hasAny)
        var generator = SystemRandomNumberGenerator()
        let start = Date(timeIntervalSince1970: 0)
        var session = PracticeSession(level: PracticeLevel(kind: .top25, items: ["the"]), now: start, using: &generator)
        for _ in 0 ..< 20 { session.submit("the", now: start.addingTimeInterval(20)) }
        records.note(session, layout: .qwerty)
        #expect(records.hasAny)
        #expect(records.record(.qwerty, .top25).bestWordsPerMinute > 0)
        #expect(records.record(.kasroz, .top25).bestWordsPerMinute == 0, "kept per layout")
    }
}
