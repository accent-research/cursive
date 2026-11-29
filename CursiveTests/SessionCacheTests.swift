@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Unit tests for `SessionCache` (2026-11-29, `docs/decisions.md`).
struct SessionCacheTests {
    private func realModels() -> (lexicon: Lexicon, ngram: NGramModel)? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        return (lexicon, ngram)
    }

    @Test func enforcesCapacitySupportsUnrecordingAndForgetting() {
        var cache = SessionCache()
        for index in 0 ..< (SessionCache.maxWords + 10) {
            let word = LearnedWordsTests.letterWord(index)
            cache.recordWord(word)
            cache.recordPair(word, after: "prev")
        }
        #expect(cache.totalWords == SessionCache.maxWords)
        #expect(cache.pairCount == SessionCache.maxPairs)
        #expect(!cache.contains(LearnedWordsTests.letterWord(0)), "oldest word aged out of the 256-word window")

        let latest = LearnedWordsTests.letterWord(SessionCache.maxWords + 9)
        #expect(cache.count(of: latest) == 1)
        cache.recordWord(latest, weight: 2)
        #expect(cache.count(of: latest) == 3)
        cache.unrecordWord(latest, weight: 2)
        #expect(cache.count(of: latest) == 1)
        cache.forget(latest)
        #expect(!cache.contains(latest))
        cache.clearPairs()
        #expect(cache.pairCount == 0)
    }

    @Test func deduplicatesNewWordsAgainstDictionaryPersonalAndSwipeableWords() {
        guard let (lexicon, _) = realModels() else { return }
        var cache = SessionCache()
        cache.recordWord("the")
        cache.recordWord("QuokkaCorp")
        cache.recordWord("AlreadyLearned")
        cache.recordWord("Lavorato")
        let fresh = cache.newWords(
            notIn: lexicon,
            personalWords: ["QuokkaCorp"],
            alreadySwipeable: ["AlreadyLearned"]
        )
        #expect(fresh == ["Lavorato"])
    }

    @Test func blendsSessionWordsAndPairsWithoutLiftingFunctionWords() {
        guard let (_, ngram) = realModels() else { return }
        var cache = SessionCache()
        for _ in 0 ..< 10 {
            cache.recordWord("the")
        }
        cache.recordWord("Lavorato")
        cache.recordWord("mitigation")
        cache.recordPair("Apollo", after: "Project")

        let candidates = ["the", "mitigation", "Lavorato", "Apollo", "unseenquokka"]
        let priors = ngram.unigramLogProbabilities(of: candidates)
        let base: [Float] = [-3.0, -10.0, -3.57, -10.0, -3.57]
        let blended = cache.blend(
            base, of: candidates, after: ["our", "project"],
            unigramLogProbabilities: priors, knownInUnigrams: { _ in false }
        )

        // "the" is above `commonPriorLogCeiling`, so it receives zero session unigram boost.
        #expect(blended[0] < base[0])
        // "mitigation" and 1-mention OOV "Lavorato" are lifted cleanly (without `<unk>` -3.57).
        #expect(blended[1] > base[1] + 2.0)
        #expect(blended[2] > -7.5 && blended[2] < -4.5)
        // "Apollo" after "project" gets the 1-use session pair boost.
        #expect(blended[3] > blended[1])
        // Unseen OOV stays untouched.
        #expect(blended[4] == base[4])
    }

    @Test func engineSessionCacheLiftsSecondMentionPredictionsAndCompletions() {
        guard let (lexicon, ngram) = realModels(), let encoder = TestModels.encoder() else { return }
        let neural = ContextModelTests.StandIn(["status": -1.5], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        var session = SessionCache()
        session.recordWord("Apollo")
        session.recordWord("Lavorato")
        session.recordPair("Apollo", after: "project")
        engine.sessionCache = session
        engine.flush()

        let predicted = engine.personalizedPredictions(after: ["the", "project"], demoted: [], limit: 3)
        #expect(predicted.contains("Apollo"))

        let completed = TypingSuggestions.suggestions(
            for: "Lav", lexicons: engine.lexiconsForTyping, limit: 2,
            contextScores: { engine.personalizedLogProbabilities(of: $0, after: ["hi"]) }
        )
        #expect(completed.first == "Lavorato")
    }
}
