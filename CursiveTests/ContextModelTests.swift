@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The n-gram table blended with a neural context model (0.5, `BlendedContextModel`).
struct ContextModelTests {
    final class StandIn: NextWordScorer, @unchecked Sendable {
        let scores: [String: Float]
        var contexts: [[String]] = []

        init(_ scores: [String: Float]) {
            self.scores = scores
        }

        func logProbabilities(of words: [String], after context: [String]) -> [Float?]? {
            contexts.append(context)
            return words.map { scores[$0] }
        }
    }

    func ngram() -> NGramModel? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")) else { return nil }
        return NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
    }

    @Test func blendsLogLinearlyAndKeepsTheNGramForUnknownWords() throws {
        guard let ngram = ngram() else { return } // the tables are fetched by scripts
        let neural = StandIn(["much": -1, "more": -30])
        let blended = BlendedContextModel(ngram: ngram, neural: neural, weight: 0.3)
        let context = ["thank", "you", "very"]
        let words = ["much", "more", "zzyzx"]
        let base = ngram.logProbabilities(of: words, after: context)
        let mixed = blended.logProbabilities(of: words, after: context)
        #expect(abs(mixed[0] - (0.7 * base[0] + 0.3 * -1)) < 1e-4)
        #expect(abs(mixed[1] - (0.7 * base[1] + 0.3 * BlendedContextModel.floor)) < 1e-4, "floored")
        #expect(mixed[2] == base[2], "a word the neural model lacks keeps its n-gram score")
        #expect(neural.contexts == [context])
        #expect(blended.predictions(after: context, limit: 3) == ngram.predictions(after: context, limit: 3))
    }

    /// The next word's scores are worked out ahead, in the background, as soon as the context is
    /// known (2026-11-25), and a model swapped in later (the neural one after loading) is used.
    @Test func theNextWordIsScoredAheadAndALaterModelIsUsed() throws {
        guard let ngram = ngram(), let lexicon = ngram.lexicon, let encoder = TestModels.encoder() else { return }
        let engine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        engine.prepareContext(["thank", "you"])
        engine.flushPreparedContext()
        let neural = StandIn(["very": -1])
        engine.contextModel = BlendedContextModel(ngram: ngram, neural: neural, weight: 0.5)
        engine.prepareContext(["thank", "you"])
        engine.flushPreparedContext()
        #expect(neural.contexts == [["thank", "you"]])
    }

    nonisolated static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
    nonisolated static let bundled = appex.map { $0.appending(path: "CursiveContext.mlmodelc") }
        .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }

    /// The neural model as bundled in the keyboard, when it's installed (skipped otherwise; run it on
    /// the phone too, where Core ML may pad outputs): it knows "thank you very much".
    @Test(.enabled(if: bundled != nil)) func theBundledNeuralModelPredictsInContext() throws {
        let appex = try #require(Self.appex)
        let model = try #require(NeuralContextModel(
            compiledModelURL: appex.appending(path: "CursiveContext.mlmodelc"),
            vocabularyURL: appex.appending(path: "CursiveContext-vocab.txt")
        ))
        let scores = try #require(model.logProbabilities(of: ["much", "table"], after: ["thank", "you", "very"]))
        #expect((scores[0] ?? -99) > (scores[1] ?? -99))
    }
}
