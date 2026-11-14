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
            ("omg", [nil, "mg", "mg"]), // the price of Balanced: slang near common words
            ("yeet", [nil, nil, "yet"]),
            ("skrrt", [nil, nil, nil]), // a dead heat
            // In the dictionary hyphenated: the hyphen goes in (user, 2026-11-14); undo keeps it.
            ("lowkey", ["low-key", "low-key", "low-key"]),
            // One letter off "seamless" as well as a join: the misspelling wins (2026-11-14).
            ("seemless", [nil, nil, nil]), // without context: ambiguous, left as typed
            ("selfesteem", ["self-esteem", "self-esteem", "self-esteem"]),
            ("bae", [nil, nil, "be"]),
            // One slip from "blowup" with nothing else near: corrected from Balanced since thumb
            // slips need less (2026-11-13); the price of fixing "boticinf" → "noticing".
            ("glowup", [nil, "blowup", "blowup"]),
            ("boticinf", [nil, "noticing", "noticing"]),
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

    // MARK: - A letter tapped for the space bar (user, 2026-11-13)

    private func spaceLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "hello", count: 100_000), .init(spelling: "world", count: 100_000),
            .init(spelling: "of", count: 1_000_000), .init(spelling: "the", count: 1_000_000),
            .init(spelling: "a", count: 1_000_000), .init(spelling: "dog", count: 30000),
            .init(spelling: "i", count: 1_000_000), .init(spelling: "think", count: 100_000),
            .init(spelling: "quokka", count: 10), .init(spelling: "ran", count: 30000),
            .init(spelling: "rang", count: 30000),
            .init(spelling: "never", count: 100_000), .init(spelling: "mind", count: 100_000),
            .init(spelling: "ind", count: 100_000),
        ])
        return try #require(Lexicon(data: data))
    }

    @Test func splitsALetterTappedForTheSpaceBar() throws {
        let lexicon = try spaceLexicon()
        #expect(correct("hellonworld", [lexicon]) == "hello world")
        #expect(correct("ofcthe", [lexicon]) == "of the")
        #expect(correct("ibthink", [lexicon]) == "I think")
        #expect(correct("Hellonworld", [lexicon], atSentenceStart: true) == "Hello world")
    }

    @Test func splitsOnlyAtKeysAboveTheSpaceBarIntoCommonWords() throws {
        let lexicon = try spaceLexicon()
        #expect(correct("hellopworld", [lexicon]) == nil) // p is nowhere near the space bar
        #expect(correct("ofcquokka", [lexicon]) == nil) // "quokka" is too rare to force
        #expect(correct("ofcquokka", [lexicon], userWords: ["quokka"]) == "of quokka")
        #expect(correct("rang", [lexicon]) == nil) // a word as typed is never split
        #expect(correct("ranng", [lexicon]) != "ran g") // never a lone letter but "a" or "I"
        #expect(correct("nevermind", [lexicon]) == "never mind") // a join, not "never ind"
    }

    /// Two words typed joined are split; a compound in the dictionary is left alone, since it's
    /// a known word (user, 2026-11-14: "nevermind is in the dictionary but ofwhat is not").
    @Test func splitsJoinedWordsButNotKnownCompounds() throws {
        let lexicon = try spaceLexicon()
        #expect(correct("ofthe", [lexicon]) == "of the")
        #expect(correct("thedog", [lexicon]) == "the dog")
        let compound = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "nevermind", count: 100_000)], fixedFrequency: 150
        )))
        #expect(correct("nevermind", [lexicon, compound]) == nil)
    }

    /// A typo of the user's own word is fixed like a typo of a common word (user, 2026-11-13:
    /// "lkngpeess" wasn't corrected to the added word "longpress").
    @Test func correctsTyposOfTheUsersOwnWords() throws {
        let dictionary = try lexicon()
        let user = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "longpress", count: 1)], fixedFrequency: 120
        )))
        #expect(correct("lkngpeess", [dictionary, user]) == "longpress")
        #expect(correct("lkngpeess", [dictionary]) == nil)
    }

    /// User report 2026-11-14: "spacebar" in My added words, yet "spaxebar" wasn't corrected
    /// or suggested. The real dictionary plus the added word as the keyboard builds it.
    @Test(arguments: CorrectionStrength.allCases)
    func correctsTowardsAnAddedWordOnTheRealDictionary(_ strength: CorrectionStrength) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let dictionary = Lexicon(contentsOf: url) else { return }
        let added = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "spacebar", count: 1)], fixedFrequency: SwipeDecoderEngine.personalWordFrequency
        )))
        for typed in ["spaxebar", "spacebsr", "soacebar"] {
            #expect(correct(typed, [dictionary, added], strength: strength) == "spacebar", "\(typed)")
            let suggested = TypingSuggestions.suggestions(for: typed, lexicons: [dictionary, added], limit: 4)
            #expect(suggested.contains("spacebar"), "\(typed): \(suggested)")
        }
    }

    /// A word that is both a join and close to one word: the sentence decides (2026-11-14).
    @Test func theContextDecidesBetweenTwoWordsAndOne() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return }
        // Stand-in context model: log P(word | sentence) and log P(second | first).
        let single: [String: Float] = ["seamless": -8, "seem": -7, "forth": -11, "for": -4]
        let pairs: [String: Float] = ["seem less": -9, "for the": -1.5]
        func correct(_ typed: String) -> String? {
            Autocorrection.correction(
                for: typed, lexicons: [lexicon], strength: .balanced, atSentenceStart: false,
                contextLogProbabilities: { words in words.map { single[$0] ?? -14 } },
                pairLogProbability: { pairs["\($0) \($1)"] ?? -14 }
            )
        }
        #expect(correct("seemless") == "seamless")
        #expect(correct("forthe") == "for the")
    }

    /// The same with the real context model (skipped if the table isn't built): the sentence
    /// picks two words or one (2026-11-14).
    @Test func theRealContextModelDecidesJoins() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for (typed, context, expected) in [
            ("seemless", ["it", "felt"], "seamless"), ("forthe", ["thanks"], "for the"),
            ("alot", ["thanks"], "a lot"), ("upto", ["what", "are", "you"], "up to"),
            ("infact", [], "in fact"), ("ofwhat", ["think"], "of what"),
        ] as [(String, [String], String)] {
            let out = Autocorrection.correction(
                for: typed, lexicons: [lexicon], strength: .balanced, atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
            #expect(out?.lowercased() == expected, "\(typed) after \(context)")
        }
    }
}
