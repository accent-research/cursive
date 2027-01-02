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

    @Test func turkishAgglutinativeRulesRoundTripAndMatchPython() throws {
        // Turkish (12 specials, Turkic İ/I folding + <unk-cap> last)
        let trWords = [
            "<pad>", "<s>", "<unk>",
            "<unk-num>",
            "<unk-suf-tr:4:lar|ler|ları|leri>",
            "<unk-suf-tr:5:dan|den|tan|ten>",
            "<unk-suf-tr:4:da|de|ta|te|nda|nde>",
            "<unk-suf-tr:4:nın|nin|nun|nün|ın|in|un|ün>",
            "<unk-suf-tr:5:yor|mak|mek|mış|miş|muş|müş|acak|ecek|dık|dik>",
            "<unk-suf-tr:4:dı|di|du|dü|tı|ti|tu|tü|sa|se|an|en>",
            "<unk-suf-tr:4:la|le|lı|li|lu|lü|sız|siz|ya|ye|na|ne>",
            "<unk-cap>",
            "ve", "bir",
        ]
        let trVocab = try #require(ContextVocab(data: ContextVocab.build(words: trWords)))
        #expect(trVocab.hasMorphologicalUnknowns)
        #expect(trVocab.firstWordIndex == 12)
        #expect(trVocab.id(of: "ve") == 12)
        #expect(trVocab.tokenID(of: "İSTANBUL'DA", isSentenceStart: false) == 6)
        #expect(trVocab.tokenID(of: "Ankara'dan", isSentenceStart: false) == 5)
        #expect(trVocab.tokenID(of: "Işık'tan", isSentenceStart: false) == 5)
        #expect(trVocab.tokenID(of: "evlerimizden", isSentenceStart: false) == 5)
        #expect(trVocab.tokenID(of: "geliyor", isSentenceStart: false) == 8)
        #expect(trVocab.tokenID(of: "2027'de", isSentenceStart: false) == 3)
        #expect(trVocab.tokenID(of: "Mehmet", isSentenceStart: false) == 11)
        #expect(trVocab.tokenID(of: "Mehmet", isSentenceStart: true) == 2)
        #expect(trVocab.tokenID(of: "TBMM", isSentenceStart: true) == 11)
    }

    @Test func koreanAndGeorgianAgglutinativeRulesRoundTripAndMatchPython() throws {
        // Korean (11 specials, caseless Hangul)
        let koWords = [
            "<pad>", "<s>", "<unk>",
            "<unk-num>",
            "<unk-suf:3:에서|에게|으로|부터|까지|처럼|보다|마다>",
            "<unk-suf:2:은|는|이|가|을|를|의|에|로|도|만|와|과>",
            "<unk-suf:3:니다|습니|입니|합니|됩니|였습|았습|었습>",
            "<unk-suf:2:다|요|죠|네|군|자|지>",
            "<unk-suf:2:고|서|면|며|지만|는데|니까|아서|어서>",
            "<unk-suf:2:한|하는|된|되는|할|될|인|적인|기>",
            "<unk-suf:2:들|들이|들은|들을|들의>",
            "그리고",
        ]
        let koVocab = try #require(ContextVocab(data: ContextVocab.build(words: koWords)))
        #expect(koVocab.firstWordIndex == 11)
        #expect(koVocab.tokenID(of: "서울에서") == 4)
        #expect(koVocab.tokenID(of: "맛집을") == 5)
        #expect(koVocab.tokenID(of: "했습니다") == 6)
        #expect(koVocab.tokenID(of: "먹었다") == 7)
        #expect(koVocab.tokenID(of: "사람들이") == 5)
        #expect(koVocab.tokenID(of: "2027년") == 3)

        // Georgian (10 specials, caseless Mkhedruli)
        let kaWords = [
            "<pad>", "<s>", "<unk>",
            "<unk-num>",
            "<unk-suf:4:ის|სთვის|იდან|ამდე>",
            "<unk-suf:4:ში|ზე|ით|ად|თან>",
            "<unk-suf:4:ები|ებს|ების|ებმა|ებით>",
            "<unk-suf:4:მა|ს>",
            "<unk-suf:5:ება|ობს|ავს|ული|ებული|ებაა|ია|ან>",
            "<unk-suf:4:ი|ა>",
            "და",
        ]
        let kaVocab = try #require(ContextVocab(data: ContextVocab.build(words: kaWords)))
        #expect(kaVocab.firstWordIndex == 10)
        #expect(kaVocab.tokenID(of: "საქართველოს") == 7)
        #expect(kaVocab.tokenID(of: "თბილისში") == 5)
        #expect(kaVocab.tokenID(of: "ბავშვები") == 6)
    }
}
