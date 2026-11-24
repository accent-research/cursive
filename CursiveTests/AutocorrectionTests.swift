@testable import CursiveKeyboardKit
import Foundation
import Testing

struct AutocorrectionTests {
    /// Counts from 1 to 10⁶, so frequency ≈ 1 + 42·log10(count): 10⁶ → 255, 10⁵ → 213,
    /// 10⁴ → 170, 10 → 43.
    func lexicon() throws -> Lexicon {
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

    func correct(
        _ typed: String, _ lexicons: [Lexicon], strength: CorrectionStrength = .cautious,
        userWords: Set<String> = [], atSentenceStart: Bool = false, context: [String: Float]? = nil
    ) -> String? {
        Autocorrection.correction(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: { userWords.contains($0) },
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
        // Mixed capitals are corrected, capitals kept (user, 2026-11-23; was left alone before).
        #expect(correct("tEh", [lexicon]) == "tHe")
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
            "rizz", "yeet", "smol", "brb", "quokka", "kinda", "gonna", "grok", "cringe",
            "ok", "ya", "yo", "uh", "tv", "pm", "jk", "ty", "ur", "lol",
        ] {
            #expect(correct(typed, [lexicon]) == nil, "\(typed)")
        }
        // A compound typed joined up takes its hyphen (user, 2026-11-14).
        #expect(correct("xray", [lexicon]) == "x-ray")
    }

    @Test func strongerStepsTakeCloserCalls() throws {
        let lexicon = try lexicon()
        // what vs want tie: no step guesses.
        for strength in CorrectionStrength.allCases {
            #expect(correct("waht", [lexicon], strength: strength) == nil)
            #expect(correct("teh", [lexicon], strength: strength) == "the")
            #expect(correct("quokka", [lexicon], strength: strength) == nil)
            #expect(correct("rizz", [lexicon], strength: strength, userWords: ["rizz"]) == nil)
        }
        // hat (169 less a neighbouring slip, 25) vs hit (169 less another key, 50): a 25-point lead.
        #expect(correct("hqt", [lexicon], strength: .cautious) == nil)
        #expect(correct("hqt", [lexicon], strength: .balanced) == "hat")
        #expect(correct("hqt", [lexicon], strength: .eager) == "hat")
    }

    /// The calibration of 2026-11-12 (`docs/decisions.md`), without context.
    @Test func strengthsOnTheRealDictionary() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        // Typed word, then the result at Cautious, Balanced and Eager.
        let cases: [(typed: String, results: [String?])] = [
            ("teh", ["the", "the", "the"]),
            ("nkw", [nil, "now", "now"]),
            ("lnow", [nil, "know", "know"]),
            ("wnat", [nil, "what", "what"]),
            ("cadrt", [nil, nil, "cadet"]),
            ("wierd", [nil, nil, "weird"]),
            ("omg", [nil, nil, nil]), // slang stays (user, 2026-11-24, noisy channel; was "mg" from Balanced)
            ("yeet", [nil, nil, nil]), // slang stays (user, 2026-11-24; was "yet" at Eager)
            ("skrrt", [nil, nil, nil]), // a dead heat
            // In the dictionary hyphenated: the hyphen goes in (user, 2026-11-14); undo keeps it.
            ("lowkey", ["low-key", "low-key", "low-key"]),
            // One letter off "seamless" as well as a join: the misspelling wins (2026-11-14).
            ("seemless", [nil, nil, nil]), // without context: ambiguous, left as typed
            ("selfesteem", ["self-esteem", "self-esteem", "self-esteem"]),
            ("bae", [nil, nil, nil]), // slang stays (user, 2026-11-24; was "be" at Eager)
            // One slip from "blowup" with nothing else near: corrected from Balanced since thumb
            // slips need less (2026-11-13); the price of fixing "boticinf" → "noticing".
            ("glowup", [nil, "blowup", "blowup"]),
            ("boticinf", ["noticing", "noticing", "noticing"]), // Cautious too since 2026-11-24 (user)
            ("oftrntimes", ["oftentimes", "oftentimes", "oftentimes"]),
            ("xoreect", ["correct", "correct", "correct"]),
            ("srsly", [nil, nil, nil]), // nothing common enough
        ]
        for item in cases {
            for (strength, expected) in zip(CorrectionStrength.allCases, item.results) {
                #expect(correct(item.typed, [lexicon], strength: strength) == expected, "\(item.typed) \(strength)")
            }
        }
        for strength in CorrectionStrength.allCases {
            for typed in ["ok", "ya", "yo", "uh", "tv", "pm", "jk", "ty", "ur", "lol", "kinda", "gonna"] {
                #expect(correct(typed, [lexicon], strength: strength) == nil, "\(typed) \(strength)")
            }
            #expect(correct("tk", [lexicon], strength: strength) == "to")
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

/// A table-test row: what's typed, the words before it, and what it should become.
struct CorrectionCase {
    let typed: String
    let context: [String]
    let expected: String
    init(_ typed: String, _ context: [String], _ expected: String) {
        self.typed = typed
        self.context = context
        self.expected = expected
    }
}
