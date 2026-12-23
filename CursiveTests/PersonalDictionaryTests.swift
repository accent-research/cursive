@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The personal dictionary: storage, editing, imports, and how learning treats its words.
struct PersonalDictionaryTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "personal-\(UUID()).txt")
    }

    @Test func addsSortsAndSkipsDuplicatesAndUnswipeable() {
        var dictionary = PersonalDictionary()
        let result = dictionary.add(["rizz", "Cursive", " yeet ", "rizz", "R2D2", "two words", "don’t", ""])
        #expect(result.added == ["rizz", "Cursive", "yeet", "don't"])
        #expect(result.duplicates == ["rizz"])
        #expect(result.rejected == ["R2D2", "two words"])
        #expect(dictionary.words == ["Cursive", "don't", "rizz", "yeet"])
    }

    @Test func keepsDifferentCapitalisationsApart() {
        let dictionary = PersonalDictionary(words: ["paul", "Paul"])
        #expect(dictionary.words == ["Paul", "paul"])
    }

    @Test func editsAndRemoves() {
        var dictionary = PersonalDictionary(words: ["teh", "yeet"])
        let renamed = dictionary.replace("teh", with: "the")
        let duplicate = dictionary.replace("the", with: "yeet") // already there
        let unswipeable = dictionary.replace("the", with: "th3") // can't be swiped
        let unchanged = dictionary.replace("the", with: "the")
        #expect(renamed && !duplicate && !unswipeable && unchanged)
        dictionary.remove("yeet")
        #expect(dictionary.words == ["the"])
    }

    @Test func stopsAtCapacity() {
        let full = (0 ..< PersonalDictionary.capacity).map(LearnedWordsTests.letterWord)
        var dictionary = PersonalDictionary(words: full)
        let result = dictionary.add(["onemore"])
        #expect(result.rejected == ["onemore"])
        #expect(dictionary.words.count == PersonalDictionary.capacity)
    }

    @Test func fileRoundTrips() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PersonalDictionary.load(from: url).isEmpty)
        let dictionary = PersonalDictionary(words: ["Cursive", "rizz", "naïve", "smol"])
        try dictionary.save(to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Cursive\nnaïve\nrizz\nsmol\n")
        #expect(PersonalDictionary.load(from: url) == dictionary)
        #expect(PersonalDictionary.modificationDate(at: url) != nil)
    }

    @Test func exportReimportsAsTheSameWords() {
        let dictionary = PersonalDictionary(words: ["Cursive", "rizz", "o'clock", "e-mail", "Mr."])
        let plan = PersonalDictionary().importPlan(for: WordListFile(text: dictionary.text))
        #expect(plan.format == .plainList)
        #expect(Set(plan.newWords) == Set(dictionary.words))
    }

    @Test func importPlanSkipsKnownAndKeepsTheMostFrequent() {
        let nearlyFull = (0 ..< PersonalDictionary.capacity - 2).map(LearnedWordsTests.letterWord)
        var dictionary = PersonalDictionary(words: nearlyFull)
        dictionary.add(["rizz"])
        let file = WordListFile(text: "rizz\t50\nyeet\t10\nsmol\t900\nbrb\t300\n42\t7\n")
        let plan = dictionary.importPlan(for: file)
        #expect(plan.format == .frequencyList)
        #expect(plan.found == 4)
        #expect(plan.alreadyThere == 1)
        #expect(plan.newWords == ["smol"]) // room for one: the most frequent
        #expect(plan.overCapacity == 2)
        #expect(plan.unusable == 1)
    }

    @Test func importPlanWithoutWeightsKeepsFileOrderAndMergesRepeats() {
        let file = WordListFile(text: "yeet\nrizz\nyeet\nцарь\n42\n")
        let plan = PersonalDictionary().importPlan(for: file)
        #expect(plan.newWords == ["yeet", "rizz", "царь"])
        #expect(plan.unusable == 1) // digits can't be swiped
    }

    // MARK: Learning

    @Test func personalWordsAreKnownToLearning() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "learned-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWords(directory: directory)
        let lexicon = try #require(Lexicon(data: LexiconBuilder.build(
            ["space", "the"].map { .init(spelling: $0, count: 1000) }
        )))
        // "spaxe" looks like a typo of "space", so it would go on trial…
        store.record("spaxe", lexicon: lexicon)
        #expect(store.trials["spaxe"] != nil)
        store.forget("spaxe")
        // …but not once it's in the personal dictionary.
        store.personalWords = ["spaxe"]
        #expect(store.isSwipeable("spaxe", lexicon: lexicon))
        store.record("spaxe", lexicon: lexicon)
        #expect(store.trials["spaxe"] == nil)
        #expect(store.count(of: "spaxe") == 1)
        // Already searchable through the personal lexicon: not repeated in the learned one.
        store.record("spaxe", lexicon: lexicon)
        #expect(store.newWords(notIn: lexicon).isEmpty)
    }

    @Test func addedWordsNotYetInThePersonalDictionary() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "learned-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWords(directory: directory)
        store.addDeliberately("teh")
        store.addDeliberately("yeet")
        store.personalWords = ["yeet"]
        #expect(store.addedNotInPersonalDictionary == ["teh"])
    }

    // MARK: Letters

    @Test func foldsLettersOfOtherLatinAlphabets() {
        #expect(LexiconFormat.key(for: "łódź") == LexiconFormat.key(for: "lodz"))
        #expect(LexiconFormat.key(for: "ılık") == LexiconFormat.key(for: "ilik"))
        #expect(LexiconFormat.key(for: "đường") == LexiconFormat.key(for: "duong"))
        #expect(LexiconFormat.key(for: "þing") == LexiconFormat.key(for: "thing"))
        #expect(LexiconFormat.key(for: "ĳs") == LexiconFormat.key(for: "ijs"))
        #expect(LexiconFormat.key(for: "straße") == LexiconFormat.key(for: "strasse"))
        #expect(LexiconFormat.key(for: "привет", script: .latin) == nil)
        #expect(LexiconFormat.key(for: "привет", script: .cyrillic) != nil)
        #expect(LexiconFormat.key(for: "привет") == LexiconFormat.key(for: "привет", script: .cyrillic))
    }
}
