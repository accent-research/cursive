@testable import CursiveKeyboardKit
import Foundation
import Testing

struct LearnedWordsTests {
    private func makeStore() -> (LearnedWords, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID())")
        return (LearnedWords(directory: directory), directory)
    }

    /// A distinct letters-only word per number ("wa", "wb", … "wba", …).
    static func letterWord(_ number: Int) -> String {
        var number = number
        var word = ""
        repeat {
            word.append(Character(UnicodeScalar(UInt8(97 + number % 26))))
            number /= 26
        } while number > 0
        return "w" + word
    }

    private func lexicon(_ words: [String]) throws -> Lexicon {
        let data = try LexiconBuilder.build(words.map { .init(spelling: $0, count: 10) })
        return try #require(Lexicon(data: data))
    }

    @Test func recordsWordsAndCounts() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("hello")
        store.record("hello", weight: 2)
        store.record("world")
        #expect(store.count(of: "hello") == 3)
        #expect(store.wordsByUse.map(\.word) == ["hello", "world"])
    }

    /// User, 2026-11-17: "uo" stayed under "Not swipeable yet" after adding it to the personal
    /// dictionary in the app and deleting it there. Deleting a word in the app now forgets it
    /// in the keyboard too (the keyboard notices on its next read of the list).
    @Test func aWordDeletedFromThePersonalDictionaryIsForgotten() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try lexicon(["up", "the", "hello"])
        store.record("uo", lexicon: lexicon) // a typo-like word: on trial
        store.record("zqxw")
        store.addDeliberately("blorp")
        #expect(store.notePersonalWords(["uo", "blorp", "quokka"]).isEmpty, "the first read only notes the list")
        // Reopened (a new keyboard process): the list it saw is kept.
        let reopened = LearnedWords(directory: directory)
        #expect(reopened.notePersonalWords(["quokka"]) == ["blorp", "uo"])
        #expect(!reopened.knows("uo"))
        #expect(!reopened.knows("blorp"))
        #expect(!reopened.added.contains("blorp"))
        #expect(reopened.knows("zqxw"), "words never in the list stay")
        #expect(reopened.wordsByStatus(lexicon: lexicon).notYetSwipeable.allSatisfy { $0.word != "uo" })
        #expect(reopened.notePersonalWords(["quokka"]).isEmpty, "nothing more removed")
    }

    @Test func ignoresWhatCantBeSwiped() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        for word in ["1234", "two words", "", "R2D2", String(repeating: "a", count: 41)] {
            store.record(word)
        }
        store.record("ok", weight: 0)
        #expect(store.counts.isEmpty)
        store.record("don't")
        store.record("café")
        #expect(store.counts.count == 2)
    }

    @Test func persistsAndWipes() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("rizz", weight: 3)
        store.save()
        #expect(LearnedWords(directory: directory).count(of: "rizz") == 3)
        store.wipe()
        #expect(store.counts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(LearnedWords(directory: directory).counts.isEmpty)
    }

    @Test func forgetRemovesOneWordOnDisk() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("keep")
        store.record("drop")
        store.save()
        store.forget("drop")
        #expect(LearnedWords(directory: directory).counts == ["keep": 1])
    }

    @Test func newWordsNeedTwoUsesAndMustBeUnknown() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let known = try lexicon(["hello"])
        store.record("hello", weight: 5)
        store.record("rizz")
        store.record("yeet", weight: 2)
        #expect(store.newWords(notIn: known) == ["yeet"])
        store.record("rizz")
        #expect(store.newWords(notIn: known) == ["rizz", "yeet"])
    }

    @Test func capacityDropsTheLeastUsed() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("common", weight: 10)
        func letters(_ number: Int) -> String {
            var number = number
            var word = ""
            repeat {
                word.append(Character(UnicodeScalar(UInt8(97 + number % 26))))
                number /= 26
            } while number > 0
            return "w" + word
        }
        // "common" plus these words takes the store one past the threshold on the last one.
        for index in 0 ..< LearnedWords.pruneThreshold {
            store.record(letters(index))
        }
        #expect(store.counts.count == LearnedWords.capacity)
        #expect(store.count(of: "common") == 10)
        #expect(store.count(of: letters(LearnedWords.pruneThreshold - 1)) == 1)
    }

    @Test func backupOptInFollowsTheSetting() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("hello")
        store.save()
        #expect(store.isExcludedFromBackup == true)
        store.includedInBackups = true
        #expect(store.isExcludedFromBackup == false)
        // Recreated after a wipe: the setting is applied again.
        store.wipe()
        store.record("again")
        store.save()
        #expect(store.isExcludedFromBackup == false)
    }

    @Test func sentenceStartCapitalsAreDroppedForKnownWords() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let known = try lexicon(["the", "Paris", "polish", "Polish"])
        #expect(store.spellingToLearn("The", capitalizedByShift: true, lexicon: known) == "the")
        #expect(store.spellingToLearn("Paris", capitalizedByShift: true, lexicon: known) == "Paris")
        #expect(store.spellingToLearn("Polish", capitalizedByShift: true, lexicon: known) == "polish")
        #expect(store.spellingToLearn("Polish", capitalizedByShift: false, lexicon: known) == "Polish")
        #expect(store.spellingToLearn("Yeet", capitalizedByShift: true, lexicon: known) == "yeet")
        #expect(store.spellingToLearn("NASA", capitalizedByShift: true, lexicon: known) == "NASA")
    }

    // MARK: - Typo-like words

    private func commonLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "space", count: 1000), .init(spelling: "yet", count: 1000),
            .init(spelling: "don't", count: 1000), .init(spelling: "Ritz", count: 1000),
            .init(spelling: "zebra", count: 1),
        ])
        return try #require(Lexicon(data: data))
    }

    @Test func nearMissesAreOneEditFromACommonLowercaseWord() throws {
        let lexicon = try commonLexicon()
        for typo in ["spaxr", "spac", "spacee", "sapce", "dont", "yeet"] {
            #expect(LearnedWords.isNearMiss(typo, lexicon: lexicon), "\(typo)")
        }
        // Too far, only near a name, only near a rare word, or the word itself.
        for word in ["spxxr", "spqzr", "rizz", "zebrq", "space"] {
            #expect(!LearnedWords.isNearMiss(word, lexicon: lexicon), "\(word)")
        }
    }

    @Test func neighbouringKeysFollowQwerty() {
        func near(_ letter: Character) -> String {
            String(LearnedWords.neighbours[Int(letter.asciiValue ?? 97) - 97].map { Character(UnicodeScalar($0 + 97)) }
                .sorted())
        }
        #expect(near("x") == "cdsz")
        #expect(near("e") == "drsw")
        #expect(near("q") == "aw")
    }

    @Test func aTypoMadeTwiceADayIsNeverLearned() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for day in 0 ..< 7 {
            for hour in [9.0, 21.0] {
                store.record("spaxr", lexicon: lexicon, now: start + Double(day) * 86400 + hour * 3600)
            }
        }
        #expect(store.count(of: "spaxr") == 0)
        #expect(store.trials["spaxr"]?.uses ?? 0 < LearnedWords.nearMissUses)
        #expect(store.newWords(notIn: lexicon).isEmpty)
    }

    @Test func aTypoLikeWordUsedOftenInADayIsLearned() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for use in 0 ..< LearnedWords.nearMissUses {
            #expect(store.count(of: "yeet") == 0)
            store.record("yeet", lexicon: lexicon, now: start + Double(use) * 3600)
        }
        #expect(store.count(of: "yeet") == LearnedWords.nearMissUses)
        #expect(store.trials.isEmpty)
        #expect(store.newWords(notIn: lexicon) == ["yeet"])
        // Other new words still need just two uses.
        store.record("rizz", lexicon: lexicon, now: start)
        store.record("rizz", lexicon: lexicon, now: start)
        #expect(store.newWords(notIn: lexicon) == ["rizz", "yeet"])
    }

    @Test func trialsExpireAfterADayOnDisk() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        store.record("spaxr", lexicon: lexicon, now: start)
        store.save(now: start)
        #expect(LearnedWords(directory: directory, now: start + 3600).trials["spaxr"]?.uses == 1)
        let later = LearnedWords(directory: directory, now: start + 2 * 86400)
        #expect(later.trials.isEmpty)
        later.save(now: start + 2 * 86400)
        let data = try Data(contentsOf: store.fileURL)
        #expect(String(bytes: data, encoding: .utf8)?.contains("spaxr") == false)
    }

    @Test func wordsAreSplitByWhetherTheyAffectSwiping() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        store.record("space", weight: 3, lexicon: lexicon)
        store.record("rizz", weight: 2, lexicon: lexicon)
        store.record("blorp", lexicon: lexicon)
        store.record("spaxr", lexicon: lexicon)
        let split = store.wordsByStatus(lexicon: lexicon)
        #expect(split.learned.map(\.word) == ["space", "rizz"])
        #expect(split.notYetSwipeable.map(\.word) == ["blorp", "spaxr"])
        store.forget("spaxr")
        #expect(store.trials.isEmpty)
    }

    @Test func addedWordsAreSwipeableAtOnceAndKept() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        // "teh" is typo-like, so typing it once puts it on trial; adding it skips that.
        store.record("teh", lexicon: lexicon)
        #expect(!store.isSwipeable("teh", lexicon: lexicon))
        store.addDeliberately("teh")
        #expect(store.isSwipeable("teh", lexicon: lexicon))
        #expect(store.trials.isEmpty)
        #expect(store.newWords(notIn: lexicon) == ["teh"])
        #expect(LearnedWords(directory: directory).added == ["teh"])
        // Never pruned, even as the least used word in a full store.
        for index in 0 ..< LearnedWords.pruneThreshold {
            store.record(Self.letterWord(index), weight: 3)
        }
        #expect(store.count(of: "teh") == LearnedWords.newWordThreshold)
        store.forget("teh")
        #expect(store.added.isEmpty)
        #expect(!store.isSwipeable("teh", lexicon: lexicon))
    }

    @Test func unlearnTakesBackUsesButNotAddedWords() {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.record("hello", weight: 3)
        store.unlearn("hello")
        #expect(store.count(of: "hello") == 2)
        store.unlearn("hello", weight: 5)
        #expect(!store.knows("hello"))
        store.addDeliberately("teh")
        store.unlearn("teh", weight: 5)
        #expect(store.count(of: "teh") == LearnedWords.newWordThreshold)
    }

    @Test func typoUsesSettingChangesTheTrial() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lexicon = try commonLexicon()
        store.requiredTrialUses = 2
        store.record("spaxr", lexicon: lexicon)
        #expect(store.count(of: "spaxr") == 0)
        store.record("spaxr", lexicon: lexicon)
        #expect(store.count(of: "spaxr") == 2)
    }

    // MARK: - Finished words

    @Test func lastWordsSkipSpacesAndPunctuation() {
        #expect(FinishedWord.lastWords(in: "I said hello, world. ", count: 2) == ["hello", "world"])
        #expect(FinishedWord.lastWords(in: "spaxr space", count: 2) == ["spaxr", "space"])
        #expect(FinishedWord.lastWords(in: "don’t stop", count: 2) == ["don't", "stop"])
        #expect(FinishedWord.lastWords(in: "one", count: 2) == ["one"])
        #expect(FinishedWord.lastWords(in: "  ", count: 1).isEmpty)
    }

    @Test func finishedWordIsTheWordBeforeTheCursor() {
        #expect(FinishedWord(textBeforeCursor: "I said hello")?.word == "hello")
        #expect(FinishedWord(textBeforeCursor: "I said hello")?.atSentenceStart == false)
        #expect(FinishedWord(textBeforeCursor: "Hello")?.atSentenceStart == true)
        #expect(FinishedWord(textBeforeCursor: "Done. Next")?.atSentenceStart == true)
        #expect(FinishedWord(textBeforeCursor: "it’s")?.word == "it's")
        #expect(FinishedWord(textBeforeCursor: "'quoted")?.word == "quoted")
        #expect(FinishedWord(textBeforeCursor: "well-known")?.word == "well-known")
        #expect(FinishedWord(textBeforeCursor: "hello ") == nil)
        #expect(FinishedWord(textBeforeCursor: "") == nil)
        #expect(FinishedWord(textBeforeCursor: "call 911") == nil)
    }

    // MARK: - Settings and the learned lexicon

    @Test func learningSettingsDefaultsAndRoundTrip() throws {
        #expect(KeyboardSettings.defaults.learningEnabled)
        #expect(!KeyboardSettings.defaults.learnedDataInBackups)
        let store = try #require(UserDefaults(suiteName: "test-\(UUID())"))
        var settings = KeyboardSettings()
        settings.learningEnabled = false
        settings.learnedDataInBackups = true
        settings.save(to: store)
        #expect(KeyboardSettings.load(from: store) == settings)
        #expect(KeyboardSettings.learnedDataWipeRequest(in: store) == nil)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        KeyboardSettings.requestLearnedDataWipe(at: date, in: store)
        #expect(KeyboardSettings.learnedDataWipeRequest(in: store) == date)
    }

    @Test func learnedLexiconUsesTheFixedFrequency() throws {
        let data = try LexiconBuilder.build(
            [.init(spelling: "rizz", count: 1), .init(spelling: "yeet", count: 99)],
            fixedFrequency: 120
        )
        let lexicon = try #require(Lexicon(data: data))
        #expect(lexicon.lookup("rizz").first?.frequency == 120)
        #expect(lexicon.lookup("yeet").first?.frequency == 120)
    }
}

/// Words the user asked to see less of (long-press → Suggest less).
struct DemotedWordsTests {
    @Test func demoteRestoreAndWipeSurviveReloads() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWords(directory: directory)
        store.demote("tumor")
        store.demote("tumor")
        store.demote("two words") // not something a swipe can spell
        #expect(store.demoted == ["tumor"])
        #expect(LearnedWords(directory: directory).demoted == ["tumor"])
        store.restore("tumor")
        #expect(LearnedWords(directory: directory).demoted.isEmpty)
        store.demote("ducking")
        store.wipe()
        #expect(store.demoted.isEmpty)
        #expect(LearnedWords(directory: directory).demoted.isEmpty)
    }

    @Test func demotedWordsAreNeverAnAutocorrection() throws {
        let data = try LexiconBuilder.build([.init(spelling: "the", count: 1_000_000), .init(spelling: "a", count: 10)])
        let lexicon = try #require(Lexicon(data: data))
        #expect(Autocorrection.correction(for: "teh", lexicons: [lexicon], atSentenceStart: false) == "the")
        #expect(Autocorrection.correction(
            for: "teh", lexicons: [lexicon], isDemoted: { $0 == "the" }, atSentenceStart: false
        ) == nil)
    }
}
