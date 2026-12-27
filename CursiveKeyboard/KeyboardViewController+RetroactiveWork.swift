import CursiveKeyboardKit
import UIKit

/// Context scoring closures and off-main-thread retroactive/elastic/`swipe → tap` evaluation
/// (split from `KeyboardViewController+Autocorrect.swift` and `+Retroactive.swift` for line limits).
extension KeyboardViewController {
    struct ContextScorers {
        var words: (([String]) -> [Float]?)?
        var pair: ((String, String) -> Float?)?
        var pairBound: ((String, String) -> (upper: Float, fallback: Float)?)?
        var chain: (([String], String) -> Float?)?
        var chainBound: (([String], String) -> (upper: Float, fallback: Float)?)?
        var end: (([String]) -> Float?)?
    }

    /// The context model's scores for candidate words after `context` (blended with the phrase
    /// table), and for a split's subsequent words. Nil without a context model.
    static func contextScores(
        _ decoder: SwipeDecoderEngine, after context: [String], endsSentence: Bool = false
    ) -> ContextScorers {
        guard let model = decoder.contextModel else { return ContextScorers() }
        let phrases = decoder.phraseTable
        let session = decoder.sessionCache
        let unigrams = decoder.unigramTable
        let words: ([String]) -> [Float]? = { words in
            guard let base = model.contextualLogProbabilities(of: words, after: context) else { return nil }
            guard !phrases.isEmpty || !session.isEmpty else { return base }
            let priors = model.unigramLogProbabilities(of: words)
            let withPhrases = phrases.blend(base, of: words, after: context) { index in
                priors[index] == nil && !unigrams.contains(words[index]) && !session.contains(words[index])
            }
            return session.blend(
                withPhrases, of: words, after: context, unigramLogProbabilities: priors,
                knownInUnigrams: { unigrams.contains($0) }
            )
        }
        // Learned pairs aren't blended into two-word splits (2026-11-25, `docs/decisions.md`):
        // a wrong split learned earlier ("not mal") must not lift the split past the one word.
        let pair: (String, String) -> Float? = { first, second in
            model.contextualLogProbabilities(of: [second], after: context + [first])?.first
        }
        let pairBound: (String, String) -> (upper: Float, fallback: Float)? = { first, second in
            model.fastUpperBoundLogProbability(of: second, after: context + [first])
        }
        let chain: ([String], String) -> Float? = { prefix, next in
            model.contextualLogProbabilities(of: [next], after: context + prefix)?.first
        }
        let chainBound: ([String], String) -> (upper: Float, fallback: Float)? = { prefix, next in
            model.fastUpperBoundLogProbability(of: next, after: context + prefix)
        }
        let end: (([String]) -> Float?)? = endsSentence && !context.isEmpty
            ? { words in model.endOfSentenceLogProbability(after: context + words) }
            : nil
        return ContextScorers(
            words: words, pair: pair, pairBound: pairBound, chain: chain, chainBound: chainBound, end: end
        )
    }

    struct RetroQueryInput {
        var previous: UncorrectedWord
        var prevInDoc: String
        var precedingSwipe: SwipedWord?
        var nextWord: String
        var nextAtSentenceStart: Bool
        var nextTapContext: TapContext?
        var boundary: Autocorrection.ElasticBoundaryContext
        var boundaryOriginal: String
        var inDocBoundary: String
        var lexicons: [Lexicon]
        var strength: CorrectionStrength
        var counts: [String: Int]
        var suggestedLess: Set<String>
        var penalties: [String: Double]
        var supplementary: SupplementaryLexicon
        var kept: Set<String>
        var keptPair: Set<String>
        var unigrams: UserUnigramTable
        var phrases: PhraseTable
        var session: SessionCache
        var isSensitive: Bool
        var model: any ContextModel
    }

    nonisolated static func evaluateRetroactive(_ input: RetroQueryInput, generation: Int) -> RetroWork.Found? {
        if let swipe = input.precedingSwipe, !input.isSensitive {
            return evaluateSwipeBeforeTap(input, swipe: swipe, generation: generation)
        }
        let isUser: (String) -> Bool = {
            (input.counts[$0] ?? 0) >= LearnedWords.newWordThreshold || input.supplementary.containsWord($0)
        }
        let isDemoted: (String) -> Bool = { input.suggestedLess.contains($0) }
        if !input.kept.contains(input.boundaryOriginal.lowercased()),
           let revision = Autocorrection.elasticBoundaryCorrection(
               for: input.boundary, lexicons: input.lexicons, strength: input.strength,
               isUserWord: isUser, isDemoted: isDemoted,
               atSentenceStart: input.previous.atSentenceStart, before: input.previous.context, model: input.model
           )
        {
            return .init(
                original: input.boundaryOriginal, replacement: revision.replacement, middle: "",
                atSentenceStart: input.previous.atSentenceStart, generation: generation,
                inDocOriginal: input.inDocBoundary
            )
        }
        guard let replacement = evaluateRetroactiveTapWord(input, isUser: isUser, isDemoted: isDemoted) else {
            return nil
        }
        return .init(
            original: input.previous.word, replacement: replacement,
            middle: " " + input.nextWord, atSentenceStart: input.previous.atSentenceStart,
            generation: generation, inDocOriginal: input.prevInDoc
        )
    }

    private nonisolated static func evaluateSwipeBeforeTap(
        _ input: RetroQueryInput, swipe: SwipedWord, generation: Int
    ) -> RetroWork.Found? {
        guard let first = swipe.swipe.candidates.first else { return nil }
        let nextOpts = Autocorrection.nextWordOptions(
            for: input.nextWord, lexicons: input.lexicons, atSentenceStart: input.nextAtSentenceStart,
            before: input.previous.context + [first.lowercased()], model: input.model,
            tapContext: input.nextTapContext, channel: .standard,
            limit: Autocorrection.retroactiveMaxNextCandidates
        )
        guard let rev = SwipeDecoderEngine.reviseSwipeBeforeTap(
            first: swipe.swipe.swipeScores, firstWord: first, nextOptions: nextOpts,
            before: input.previous.context, margin: SwipeDecoderEngine.pairMargin(for: input.strength),
            contextModel: input.model, unigrams: input.unigrams, phrases: input.phrases, session: input.session
        ) else { return nil }
        let revisedText = swipe.swipe.casing.apply(to: rev.word)
        return .init(
            original: swipe.swipe.current, replacement: revisedText,
            middle: " " + input.nextWord, atSentenceStart: input.previous.atSentenceStart,
            generation: generation, inDocOriginal: swipe.swipe.current, swipeRecord: swipe
        )
    }

    private nonisolated static func evaluateRetroactiveTapWord(
        _ input: RetroQueryInput, isUser: (String) -> Bool, isDemoted: (String) -> Bool
    ) -> String? {
        if input.previous.wasCorrected {
            return Autocorrection.retroactiveCommittedRevision(
                typed: input.previous.word, committed: input.prevInDoc,
                firstPassLogOdds: input.previous.firstPassLogOdds,
                lexicons: input.lexicons, strength: input.strength,
                isUserWord: isUser, isDemoted: isDemoted,
                demotionPenalty: { Float(input.penalties[$0] ?? 0) },
                learnedUses: { input.counts[$0] ?? 0 },
                atSentenceStart: input.previous.atSentenceStart, before: input.previous.context,
                next: input.nextWord, nextAtSentenceStart: input.nextAtSentenceStart,
                nextTapContext: input.nextTapContext, model: input.model, tapContext: input.previous.tapContext
            )
        }
        return Autocorrection.retroactiveCorrection(
            for: input.previous.word, lexicons: input.lexicons, strength: input.strength,
            isUserWord: isUser, isDemoted: isDemoted,
            demotionPenalty: { Float(input.penalties[$0] ?? 0) },
            learnedUses: { input.counts[$0] ?? 0 },
            atSentenceStart: input.previous.atSentenceStart, before: input.previous.context,
            next: input.nextWord, nextAtSentenceStart: input.nextAtSentenceStart,
            nextTapContext: input.nextTapContext, model: input.model, tapContext: input.previous.tapContext
        )
    }
}
