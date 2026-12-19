@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The n-gram table blended with a neural context model (0.5, `BlendedContextModel`).
struct ContextModelTests {
    final class StandIn: NextWordScorer, @unchecked Sendable {
        let scores: [String: Float]
        let fallback: Float?
        private let lock = NSLock()
        private var seenContexts: [[String]] = []

        init(_ scores: [String: Float], fallback: Float? = nil) {
            self.scores = scores
            self.fallback = fallback
        }

        var contexts: [[String]] {
            lock.withLock { seenContexts }
        }

        func clearContexts() {
            lock.withLock { seenContexts.removeAll() }
        }

        func logProbabilities(of words: [String], after context: [String]) -> [Float?]? {
            lock.withLock { seenContexts.append(context) }
            return words.map { scores[$0.lowercased()] ?? fallback }
        }

        func predictions(after context: [String], limit: Int) -> [String] {
            guard limit > 0, !context.isEmpty else { return [] }
            return scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(limit).map(\.key)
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
        #expect(model.predictions(after: ["thank", "you", "very"], limit: 3).contains("much"))
        #expect(model.predictions(after: [], limit: 3).isEmpty)

        let cvocURL = appex.appending(path: "CursiveContext-vocab.cvoc")
        let txtURL = appex.appending(path: "CursiveContext-vocab.txt")
        #expect(FileManager.default.fileExists(atPath: cvocURL.path))
        let packedData = try Data(contentsOf: cvocURL)
        let textData = try Data(contentsOf: txtURL)
        #expect(packedData == ContextVocab.build(fromTextData: textData))
        let cvoc = try #require(ContextVocab(contentsOf: cvocURL))
        #expect(cvoc.id(of: "much") != nil)
    }

    /// Next-word predictions rerank the union of n-gram and neural candidates, mapping lowercase
    /// neural vocabulary words ("i", "monday") to their dictionary spellings ("I", "Monday").
    @Test func predictionsCombineNeuralAndNGramCandidatesAndKeepDictionaryCase() throws {
        guard let ngram = ngram() else { return }
        let neural = StandIn(["monday": -0.05, "i": -0.1], fallback: -12)
        let blended = BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        let predicted = blended.predictions(after: ["see", "you", "on"], limit: 3)
        #expect(predicted.first == "Monday")
        #expect(predicted.contains("I"))
        #expect(blended.predictions(after: [], limit: 3).isEmpty)
    }

    @Test func morphologicalUnknownVocabExcludesSpecialSlotsAndClassifiesBuckets() throws {
        let words = [
            "<pad>", "<s>", "<unk>", "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>",
            "hello", "world",
        ]
        let packed = ContextVocab.build(words: words)
        let vocab = try #require(ContextVocab(data: packed))
        #expect(vocab.hasMorphologicalUnknowns)
        #expect(vocab.firstWordIndex == 9)
        for slot in 0 ..< 9 {
            #expect(vocab.id(of: words[slot]) == nil)
        }
        #expect(vocab.id(of: "hello") == 9)
        #expect(vocab.id(of: "world") == 10)
        #expect(vocab.tokenID(of: "Hello", isSentenceStart: true) == 9)
        #expect(vocab.tokenID(of: "2026") == ContextVocab.unkNumID)
        #expect(vocab.tokenID(of: "v2") == ContextVocab.unkNumID)
        #expect(vocab.tokenID(of: "swiping") == ContextVocab.unkIngID)
        #expect(vocab.tokenID(of: "retrained") == ContextVocab.unkEdID)
        #expect(vocab.tokenID(of: "briskly") == ContextVocab.unkLyID)
        #expect(vocab.tokenID(of: "Zorblax", isSentenceStart: false) == ContextVocab.unkCapID)
        #expect(vocab.tokenID(of: "NASA", isSentenceStart: true) == ContextVocab.unkCapID)
        #expect(vocab.tokenID(of: "Zorblax", isSentenceStart: true) == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "Zorblax's") == ContextVocab.unkSID)
        #expect(vocab.tokenID(of: "Zorblax’s") == ContextVocab.unkSID)
        #expect(vocab.tokenID(of: "widgets") == ContextVocab.unkSID)
        #expect(vocab.tokenID(of: "abyss") == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "citrus") == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "finis") == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "zorg") == ContextVocab.unknownID)
    }

    @Test func legacyThreeSpecialVocabStaysBackwardCompatible() throws {
        let words = ["<pad>", "<s>", "<unk>", "hello", "world"]
        let packed = ContextVocab.build(words: words)
        let vocab = try #require(ContextVocab(data: packed))
        #expect(!vocab.hasMorphologicalUnknowns)
        #expect(vocab.firstWordIndex == 3)
        #expect(vocab.id(of: "hello") == 3)
        #expect(vocab.tokenID(of: "swiping") == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "Zorblax", isSentenceStart: false) == ContextVocab.unknownID)
        #expect(vocab.tokenID(of: "2026") == ContextVocab.unknownID)
    }
}
