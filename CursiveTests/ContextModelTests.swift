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

    /// The bundled neural model, when it's built (skipped otherwise): it knows "thank you very much".
    @Test func theBundledNeuralModelPredictsInContext() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/SwipeModels")
        guard let model = NeuralContextModel(
            compiledModelURL: base.appending(path: "CursiveContext.mlmodelc"),
            vocabularyURL: base.appending(path: "CursiveContext-vocab.txt")
        ) else { return }
        let scores = try #require(model.logProbabilities(of: ["much", "table"], after: ["thank", "you", "very"]))
        #expect((scores[0] ?? -99) > (scores[1] ?? -99))
    }
}
