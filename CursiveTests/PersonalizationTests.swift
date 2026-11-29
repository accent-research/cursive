@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Context LM personalization (`UserUnigramTable`, `PhraseTable` outgoing-count denominator,
/// reranked next-word predictions, and contextual `TypingSuggestions`; 2026-11-28, `docs/decisions.md`).
struct PersonalizationTests {
    private func realModels() -> (lexicon: Lexicon, ngram: NGramModel)? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        return (lexicon, ngram)
    }

    @Test func ngramUnigramPriorsNormalizeKnownWordsAndReturnNilForUnknowns() {
        guard let (_, ngram) = realModels() else { return }
        let thePrior = ngram.unigramLogProbability(of: "the")
        let rarePrior = ngram.unigramLogProbability(of: "mitigation")
        #expect(thePrior != nil)
        #expect(rarePrior != nil)
        #expect((thePrior ?? -99) > (rarePrior ?? 0))
        #expect(ngram.unigramLogProbability(of: "zzyzxquokka") == nil)
        #expect(ngram.unigramLogProbability(of: "<s>") == nil)
        #expect(ngram.unigramLogProbability(of: "<unk>") == nil)
    }

    @Test func marginalUnigramLeavesFunctionWordsAloneAndLiftsPersonalAndOOVWords() {
        guard let (lexicon, ngram) = realModels() else { return }
        // Simulate ~1,000 words of typing where "the" appears at its ordinary ~5 % rate (50 uses),
        // "mitigation" appears 12 times (far above C4's rate), "Lavorato" (OOV) appears 8 times,
        // and "sliponce" (a 1-use OOV typo) appears once.
        let counts: [String: Int] = [
            "the": 50, "to": 30, "and": 25, "of": 25, "in": 20, "for": 15,
            "we": 800, "mitigation": 12, "Lavorato": 8, "sliponce": 1,
        ]
        let table = UserUnigramTable(learnedCounts: counts, lexicon: lexicon)
        #expect(table.contains("Lavorato"))
        #expect(!table.contains("sliponce"), "a single-use unknown word stays out")

        let candidates = ["the", "mitigation", "Lavorato", "unseenquokka"]
        let priors = ngram.unigramLogProbabilities(of: candidates)
        let base: [Float] = [-3.0, -9.0, -3.57, -3.57]
        let blended = table.blend(base, of: candidates, unigramLogProbabilities: priors)

        // "the" at ~5 % personal rate matches C4 (~5 %), so its tilt is near zero (only the small
        // `1 - w_oov` share comes off).
        #expect(abs(blended[0] - base[0]) < 0.25)
        // "mitigation" is used ~1.2 % by this author vs ~1e-5 in C4: strong positive tilt.
        #expect(blended[1] > base[1] + 1.5)
        // Active OOV "Lavorato" gets clean `w_oov * 8 / N` (~ -7.0) instead of `<unk>` (-3.57).
        #expect(blended[2] < -5.5 && blended[2] > -8.5)
        // Unlearned unknown words keep their input score unchanged.
        #expect(blended[3] == base[3])

        let supplement = table.predictions(unigramLogProbabilities: ngram.unigramLogProbabilities(of:), limit: 5)
        #expect(supplement.contains("Lavorato"))
        #expect(supplement.contains("mitigation"))
        #expect(!supplement.contains("the"), "ultra-common function words are excluded from supplement")
    }

    @Test func phraseTableUsesTrueOutgoingCountDenominatorInsteadOfInflatingRarePairs() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phrases-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let phrases = LearnedPhrases(directory: directory)
        // "the" was followed by 97 distinct singletons and "office" 3 times (3 / 100 = 3 %, NOT 100 %).
        for index in 0 ..< 97 {
            phrases.record(LearnedWordsTests.letterWord(index), after: "the")
        }
        for _ in 0 ..< 3 {
            phrases.record("office", after: "the")
        }
        let table = phrases.table
        // After "for the", "first" (-2.2, ~11 %) beats "office" (-7.0, 3 % user share): previously
        // `total` was computed after filtering `< 3`, making "office" 3 / 3 = 100 % and overriding syntax!
        let scores = table.blend([-2.2, -7.0], of: ["first", "office"], after: ["for", "the"])
        #expect(scores[0] > scores[1], "3 out of 100 uses after 'the' must not override syntax")

        // Conversely, a dedicated greeting ("regards" → "John" 5 / 5) genuinely has 100 % share and wins.
        for _ in 0 ..< 5 {
            phrases.record("John", after: "regards")
        }
        let greeting = phrases.table.blend([-2.5, -10.0], of: ["to", "John"], after: ["best", "regards"])
        #expect(greeting[1] > greeting[0])
    }

    @Test func personalizedPredictionsRerankInsteadOfBlindlyPrependingPairs() {
        guard let (lexicon, ngram) = realModels(), let encoder = TestModels.encoder() else { return }
        let directory = FileManager.default.temporaryDirectory.appending(path: "pers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let phrases = LearnedPhrases(directory: directory)
        for index in 0 ..< 60 {
            phrases.record(LearnedWordsTests.letterWord(index), after: "very")
        }
        for _ in 0 ..< 3 {
            phrases.record("good", after: "very")
        }
        let neural = ContextModelTests.StandIn(["much": -0.15, "good": -5.5], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        engine.phraseTable = phrases.table
        engine.flush()
        let predicted = engine.personalizedPredictions(after: ["thank", "you", "very"], demoted: [], limit: 3)
        #expect(predicted.first == "much", "thank you very → much stays #1 despite 'very good' × 3 out of 63")
    }

    @Test func contextualTypingSuggestionsRankBySentenceAndKeepTypoFixes() throws {
        guard let (lexicon, ngram) = realModels() else { return }
        // In "see you tom", static frequency prefers shorter/commoner "tom…" words, whereas context
        // strongly prefers "tomorrow".
        let neural = ContextModelTests.StandIn(["tomorrow": -0.2], fallback: -11)
        let blended = BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        let contextual = TypingSuggestions.suggestions(
            for: "tom", lexicons: [lexicon], limit: 2,
            contextScores: { blended.logProbabilities(of: $0, after: ["see", "you"]) }
        )
        #expect(contextual.first == "tomorrow")

        // Typo corrections ("teh" → "the", "cadrt" → "cadet", "dont" → "don't") remain intact with context.
        let atStart: ([String]) -> [Float]? = { ngram.logProbabilities(of: $0, after: []) }
        #expect(TypingSuggestions.suggestions(for: "teh", lexicons: [lexicon], contextScores: atStart).first == "the")
        #expect(
            TypingSuggestions.suggestions(for: "cadrt", lexicons: [lexicon], contextScores: atStart).first == "cadet"
        )
        #expect(
            TypingSuggestions.suggestions(for: "dont", lexicons: [lexicon], contextScores: atStart).first == "don't"
        )
    }
}
