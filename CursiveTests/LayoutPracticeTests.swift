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
        let middle = LayoutPractice.middleLetters(of: layout)
        let outer = LayoutPractice.outerLetters(of: layout)
        #expect(middle.count == 12 && outer.count == 14)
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
            let right = session.submit(index == 7 ? "wrong" : target.capitalized, now: start.addingTimeInterval(Double(index + 1)))
            #expect(right == (index != 7))
        }
        #expect(session.isFinished && session.correct == 19 && session.bestStreak == 12)
        #expect(session.accuracy == 0.95)
        #expect(session.stars == 3, "95 % at well over 25 words a minute")
        let extra = session.submit("more")
        #expect(!extra, "nothing after the end")
    }

    @Test func starsFollowAccuracyAndSpeed() {
        func stars(right: Int, seconds: Double) -> Int {
            let level = PracticeLevel(kind: .top100, items: ["word"])
            let start = Date(timeIntervalSince1970: 0)
            var generator = SystemRandomNumberGenerator()
            var session = PracticeSession(level: level, now: start, using: &generator)
            for index in 0 ..< 20 {
                session.submit(index < right ? "word" : "x", now: start.addingTimeInterval(seconds))
            }
            return session.stars
        }
        #expect(stars(right: 19, seconds: 600) == 2, "95 % but slow")
        #expect(stars(right: 18, seconds: 10) == 2)
        #expect(stars(right: 15, seconds: 10) == 1)
        #expect(stars(right: 14, seconds: 10) == 0)
    }

    @Test func twoStarsOpenTheNextLevelAndBestsAreKept() throws {
        var records = PracticeRecords()
        #expect(records.isUnlocked(.kasroz, .middleRows))
        #expect(!records.isUnlocked(.kasroz, .top25))
        let level = PracticeLevel(kind: .middleRows, items: ["sort"])
        let start = Date(timeIntervalSince1970: 0)
        var generator = SystemRandomNumberGenerator()
        var good = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { good.submit("sort", now: start.addingTimeInterval(30)) }
        let better = records.note(good, layout: .kasroz)
        #expect(better)
        #expect(records.isUnlocked(.kasroz, .top25))
        #expect(!records.isUnlocked(.clearflow, .top25), "per layout")
        var worse = PracticeSession(level: level, now: start, using: &generator)
        for _ in 0 ..< 20 { worse.submit("x", now: start.addingTimeInterval(30)) }
        let changed = records.note(worse, layout: .kasroz)
        #expect(!changed, "a worse round changes nothing")
        let defaults = try #require(UserDefaults(suiteName: "LayoutPracticeTests.\(UUID().uuidString)"))
        records.save(to: defaults)
        #expect(PracticeRecords.load(from: defaults) == records)
    }
}
