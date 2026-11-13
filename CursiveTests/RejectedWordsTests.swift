@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Words the user turned down for another (automatic demotion, roadmap item 12).
struct RejectedWordsTests {
    private func makeStore() -> (LearnedWords, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID())")
        return (LearnedWords(directory: directory), directory)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let week = LearnedWords.rejectionHalfLife

    @Test func oneRejectionIsAGentlePenaltyAndThreeReachTheManualCap() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(LearnedWords.maxRejectionPenalty == SwipeDecoderEngine.demotedPenalty)
        store.reject("tumor", now: start)
        #expect(store.rejectionPenalties(now: start)["tumor"] == 1)
        #expect(store.autoDemoted(now: start).isEmpty)
        store.reject("tumor", now: start)
        #expect(store.autoDemoted(now: start) == ["tumor"])
        #expect(store.suggestedLess(includingAutomatic: false, now: start).isEmpty)
        #expect(store.suggestedLess(includingAutomatic: true, now: start) == ["tumor"])
        for _ in 0 ..< 5 {
            store.reject("tumor", now: start)
        }
        #expect(store.rejectionPenalties(now: start)["tumor"] == LearnedWords.maxRejectionPenalty)
        #expect(store.rejections["tumor"]?.score == LearnedWords.maxRejectionCount)
    }

    @Test func rejectionsHalveEachWeekAndAreForgotten() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.reject("tumor", weight: 2, now: start)
        let penalty = store.rejectionPenalties(now: start.addingTimeInterval(week))["tumor"] ?? 0
        #expect(abs(penalty - 1) < 1e-9)
        #expect(store.autoDemoted(now: start.addingTimeInterval(week)).isEmpty)
        // Saved, then dropped once it has decayed to nothing (at most about five weeks).
        #expect(LearnedWords(directory: directory, now: start).rejections["tumor"] != nil)
        store.save(now: start.addingTimeInterval(6 * week))
        #expect(store.rejections.isEmpty)
        #expect(LearnedWords(directory: directory, now: start.addingTimeInterval(6 * week)).rejections.isEmpty)
    }

    @Test func keptUsesCancelRejections() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.reject("tumor", weight: 2)
        store.record("tumor")
        #expect(abs((store.rejections["tumor"]?.score ?? 0) - 1) < 1e-3)
        store.record("tumor", weight: 2)
        #expect(store.rejections["tumor"] == nil)
    }

    @Test func restoreForgetAndWipeClearRejections() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.reject("tumor", weight: 2)
        store.demote("tumor")
        store.restore("tumor")
        #expect(store.rejections.isEmpty && store.demoted.isEmpty)
        #expect(LearnedWords(directory: directory).rejections.isEmpty)
        store.reject("tumor")
        store.forget("tumor")
        #expect(store.rejections.isEmpty)
        store.reject("tumor")
        store.wipe()
        #expect(store.rejections.isEmpty)
        #expect(LearnedWords(directory: directory).rejections.isEmpty)
    }

    @Test func addedWordsAreNeverRejectedButPersonalOnesAre() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.addDeliberately("vuxor")
        store.personalWords = ["quokka"]
        store.reject("vuxor")
        store.reject("quokka")
        store.reject("two words")
        #expect(Array(store.rejections.keys) == ["quokka"])
    }

    @Test func storeKeepsAtMostTheLimitDroppingTheWeakest() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.reject("strong", weight: 3, now: start)
        // Distinct letters-only words: "aa", "ab", … (index in base 26).
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for index in 0 ..< LearnedWords.maxRejections {
            let word = String([letters[index / 26 % 26], letters[index % 26], letters[index / 676]])
            store.reject(word, weight: 0.5, now: start)
        }
        #expect(store.rejections.count == LearnedWords.maxRejections)
        #expect(store.rejections["strong"] != nil)
    }
}

struct SwipeSuggestionSpellingTests {
    @Test func spellingUndoesCasing() throws {
        let swipe = try #require(SwipeSuggestions(candidates: ["the", "they"], casing: .capitalized))
        #expect(swipe.spelling(of: "The") == "the")
        #expect(swipe.spelling(of: "They") == "they")
        #expect(swipe.spelling(of: "then") == nil)
    }
}
