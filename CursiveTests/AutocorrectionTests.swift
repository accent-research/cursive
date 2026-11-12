@testable import CursiveKeyboardKit
import Foundation
import Testing

struct AutocorrectionTests {
    /// Counts from 1 to 10⁶, so frequency ≈ 1 + 42·log10(count): 10⁶ → 255, 10⁵ → 213,
    /// 10⁴ → 170, 10 → 43.
    private func lexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "the", count: 1_000_000), .init(spelling: "because", count: 100_000),
            .init(spelling: "don't", count: 100_000), .init(spelling: "fizz", count: 100_000),
            .init(spelling: "hat", count: 10000), .init(spelling: "hit", count: 10000),
            .init(spelling: "what", count: 30000), .init(spelling: "want", count: 30000),
            .init(spelling: "quokka", count: 10), .init(spelling: "Paris", count: 100_000),
            .init(spelling: "zzyzx", count: 1),
        ])
        return try #require(Lexicon(data: data))
    }

    private func correct(
        _ typed: String, _ lexicons: [Lexicon], userWords: Set<String> = [], atSentenceStart: Bool = false,
        context: [String: Float]? = nil
    ) -> String? {
        Autocorrection.correction(
            for: typed, lexicons: lexicons, isUserWord: { userWords.contains($0) },
            atSentenceStart: atSentenceStart,
            contextLogProbabilities: context.map { scores in { words in words.map { scores[$0] ?? -12 } } }
        )
    }

    @Test func correctsClearTypos() throws {
        let lexicon = try lexicon()
        #expect(correct("teh", [lexicon]) == "the")
        #expect(correct("becuase", [lexicon]) == "because")
        #expect(correct("dont", [lexicon]) == "don't")
    }

    @Test func leavesKnownWordsAloneHoweverRare() throws {
        let lexicon = try lexicon()
        #expect(correct("quokka", [lexicon]) == nil)
        #expect(correct("the", [lexicon]) == nil)
        #expect(correct("don't", [lexicon]) == nil)
        #expect(correct("don’t", [lexicon]) == nil)
        #expect(correct("paris", [lexicon]) == nil) // a known word in other casing
    }

    @Test func neverForcesARareWord() throws {
        #expect(try correct("quokkx", [lexicon()]) == nil)
    }

    @Test func needsAClearWinner() throws {
        let lexicon = try lexicon()
        #expect(correct("hqt", [lexicon]) == nil) // hat (neighbouring key) vs hit: too close
        #expect(correct("waht", [lexicon]) == nil) // what vs want: a tie
    }

    @Test func contextCanSettleATie() throws {
        let lexicon = try lexicon()
        #expect(correct("waht", [lexicon], context: ["what": -15, "want": -1]) == "want")
        #expect(correct("waht", [lexicon], context: ["what": -1, "want": -15]) == "what")
        // Context that barely prefers one isn't enough.
        #expect(correct("waht", [lexicon], context: ["what": -2, "want": -3]) == nil)
    }

    @Test func neverCorrectsUserWords() throws {
        let lexicon = try lexicon()
        #expect(correct("rizz", [lexicon]) == "fizz") // what would happen otherwise
        #expect(correct("rizz", [lexicon], userWords: ["rizz"]) == nil)
        let learned = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "rizz", count: 1)], fixedFrequency: 120
        )))
        #expect(correct("rizz", [lexicon, learned]) == nil)
    }

    @Test func respectsCasing() throws {
        let lexicon = try lexicon()
        #expect(correct("Teh", [lexicon], atSentenceStart: true) == "The")
        #expect(correct("Teh", [lexicon], userWords: ["teh"], atSentenceStart: true) == nil)
        #expect(correct("Teh", [lexicon]) == nil) // a capital mid-sentence: maybe a name
        #expect(correct("TEH", [lexicon], atSentenceStart: true) == nil) // an acronym
        #expect(correct("tEh", [lexicon]) == nil)
    }

    @Test func leavesShortWordsAndNonWordsAlone() throws {
        let lexicon = try lexicon()
        #expect(correct("te", [lexicon]) == nil)
        #expect(correct("teh2", [lexicon]) == nil)
        #expect(correct("", [lexicon]) == nil)
        #expect(correct("teh", []) == nil)
    }

    @Test func twoLetterWordsOnlyBySlipsToCommonWords() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "to", count: 1_000_000), .init(spelling: "the", count: 1_000_000),
            .init(spelling: "in", count: 1_000_000), .init(spelling: "on", count: 900_000),
            .init(spelling: "ox", count: 100),
        ])
        let lexicon = try #require(Lexicon(data: data))
        #expect(correct("tk", [lexicon]) == "to") // k is next to o
        #expect(correct("ot", [lexicon]) == "to") // a swap
        #expect(correct("Tk", [lexicon], atSentenceStart: true) == "To")
        #expect(correct("te", [lexicon]) == nil) // "the" would need an added letter
        #expect(correct("ix", [lexicon]) == nil) // only "ox", far too rare
        #expect(correct("tk", [lexicon], userWords: ["tk"]) == nil)
    }

    @Test func onTheRealDictionary() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        for (typed, expected) in [
            ("teh", "the"), ("becuase", "because"), ("dont", "don't"), ("thier", "their"),
            ("recieve", "receive"), ("definately", "definitely"), ("jsut", "just"),
            ("tk", "to"), ("tp", "to"), ("ov", "of"), ("ih", "in"), ("iw", "is"),
        ] {
            #expect(correct(typed, [lexicon]) == expected, "\(typed)")
        }
        for typed in [
            "rizz", "yeet", "smol", "lowkey", "brb", "quokka", "kinda", "gonna", "grok", "cringe",
            "ok", "ya", "yo", "uh", "tv", "pm", "jk", "ty", "ur", "lol", "selfesteem", "xray",
        ] {
            #expect(correct(typed, [lexicon]) == nil, "\(typed)")
        }
    }

    @Test func lowercasePronounIIsCapitalised() {
        #expect(Autocorrection.capitalizedPronoun("i") == "I")
        #expect(Autocorrection.capitalizedPronoun("i'm") == "I'm")
        #expect(Autocorrection.capitalizedPronoun("i’ll") == "I’ll")
        #expect(Autocorrection.capitalizedPronoun("i've") == "I've")
        #expect(Autocorrection.capitalizedPronoun("i'd") == "I'd")
        for word in ["I", "im", "ill", "id", "is", "it", "i's", "in", "iPhone", "I'm"] {
            #expect(Autocorrection.capitalizedPronoun(word) == nil, "\(word)")
        }
    }

    @Test func doubleCapitalsAreFixedOnlyForKnownWords() {
        let known: Set = ["the", "MHz", "hello", "IDs"]
        let isKnown = { (word: String) in known.contains(word) }
        #expect(Autocorrection.fixedDoubleCapital("THe", isKnown: isKnown) == "The")
        #expect(Autocorrection.fixedDoubleCapital("HEllo", isKnown: isKnown) == "Hello")
        #expect(Autocorrection.fixedDoubleCapital("MHz", isKnown: isKnown) == nil) // known as typed
        #expect(Autocorrection.fixedDoubleCapital("IDs", isKnown: isKnown) == nil)
        #expect(Autocorrection.fixedDoubleCapital("XYzzy", isKnown: isKnown) == nil) // fix isn't a word
        #expect(Autocorrection.fixedDoubleCapital("THE", isKnown: isKnown) == nil) // all capitals
        #expect(Autocorrection.fixedDoubleCapital("The", isKnown: isKnown) == nil)
    }

    @Test func daysAndMonthsAreCapitalised() {
        #expect(Autocorrection.capitalizedName("monday") == "Monday")
        #expect(Autocorrection.capitalizedName("december") == "December")
        for word in ["may", "march", "august", "Monday", "mon"] {
            #expect(Autocorrection.capitalizedName(word) == nil, "\(word)")
        }
    }
}
