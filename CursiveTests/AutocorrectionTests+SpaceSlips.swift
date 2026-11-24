@testable import CursiveKeyboardKit
import Foundation
import Testing

extension AutocorrectionTests {
    // MARK: - A letter tapped for the space bar (user, 2026-11-13)

    func spaceLexicon() throws -> Lexicon {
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
        // Not "never ind", and not "never mind" either: the user, 2026-11-24, with the noisy-channel
        // autocorrect ("splitting up nevermind shouldn't happen").
        #expect(correct("nevermind", [lexicon]) != "never ind")
        #expect(correct("nevermind", [lexicon]) == nil)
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
    /// or suggested. The real dictionary plus the added word as the keyboard builds it. Since
    /// the web words (2026-11-24) the dictionary has "spacebar" itself, so the added-word path
    /// is checked with "longpress", which it lacks, and "spacebar" as a dictionary word.
    @Test(arguments: CorrectionStrength.allCases)
    func correctsTowardsAnAddedWordOnTheRealDictionary(_ strength: CorrectionStrength) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let dictionary = Lexicon(contentsOf: url) else { return }
        #expect(!LearnedWords.isKnown("longpress", in: dictionary))
        let added = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "longpress", count: 1)], fixedFrequency: SwipeDecoderEngine.personalWordFrequency
        )))
        for typed in ["lomgpress", "longprwss", "lonfpress"] {
            #expect(correct(typed, [dictionary, added], strength: strength) == "longpress", "\(typed)")
            let suggested = TypingSuggestions.suggestions(for: typed, lexicons: [dictionary, added], limit: 4)
            #expect(suggested.contains("longpress"), "\(typed): \(suggested)")
        }
        // A dictionary word of middling frequency: Cautious keeps its calibration (2026-11-12)
        // and leaves it; the other steps correct it.
        for typed in ["spaxebar", "spacebsr", "soacebar"] {
            let suggested = TypingSuggestions.suggestions(for: typed, lexicons: [dictionary], limit: 4)
            #expect(suggested.contains("spacebar"), "\(typed): \(suggested)")
            if strength != .cautious {
                #expect(correct(typed, [dictionary], strength: strength) == "spacebar", "\(typed)")
            }
        }
    }

    /// A word that is both a join and close to one word: the sentence decides (2026-11-14).
    @Test func theContextDecidesBetweenTwoWordsAndOne() {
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
    @Test func theRealContextModelDecidesJoins() {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for item in [
            CorrectionCase("seemless", ["it", "felt"], "seamless"), CorrectionCase("forthe", ["thanks"], "for the"),
            CorrectionCase("alot", ["thanks"], "a lot"), CorrectionCase("upto", ["what", "are", "you"], "up to"),
            CorrectionCase("infact", [], "in fact"), CorrectionCase("ofwhat", ["think"], "of what"),
        ] as [CorrectionCase] {
            let (typed, context, expected) = (item.typed, item.context, item.expected)
            let out = Autocorrection.correction(
                for: typed, lexicons: [lexicon], strength: .balanced, atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
            #expect(out?.lowercased() == expected, "\(typed) after \(context)")
        }
    }
}
