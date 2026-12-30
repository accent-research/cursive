@testable import CursiveKeyboardKit
import Foundation

/// The keyboard's models as built into the app, for tests that decode real swipes.
nonisolated enum TestModels {
    static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
    static let encoderURL = appex.flatMap { Bundle(url: $0)?.url(
        forResource: "CursiveEncoder",
        withExtension: "mlmodelc"
    ) }
    static let rerankerURL = appex.flatMap { Bundle(url: $0)?.url(
        forResource: "CursiveReranker",
        withExtension: "mlmodelc"
    ) }

    /// Where the real lexicon files live: the appex when installed, else the sources'
    /// `CursiveKeyboard/Lexicon` (fetched by scripts).
    private static let lexiconBase = appex ?? URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "CursiveKeyboard/Lexicon")

    /// Loaded once per process (roadmap 1.2.2): the encoder's Core ML load and the lexicon's
    /// mapping were the slow part of every test that decodes real swipes.
    static let sharedEncoder: CoreMLSwipeEncoder? = encoderURL.flatMap {
        CoreMLSwipeEncoder(compiledModelURL: $0)
    }
    static let sharedReranker: CoreMLSwipeReranker? = rerankerURL.flatMap {
        CoreMLSwipeReranker(compiledModelURL: $0)
    }

    static let sharedLexicon: Lexicon? = Lexicon(contentsOf: lexiconBase.appending(path: "en-US.lexicon"))
    static let sharedNGram: NGramModel? = sharedLexicon.flatMap {
        NGramModel(contentsOf: lexiconBase.appending(path: "en-US.ngram"), lexicon: $0)
    }

    static func encoder() -> CoreMLSwipeEncoder? {
        sharedEncoder
    }

    static func engine(
        lexicon: Lexicon, contextModel: NGramModel? = nil, reranker: CoreMLSwipeReranker? = sharedReranker
    ) -> SwipeDecoderEngine? {
        encoder().map {
            SwipeDecoderEngine(encoder: $0, lexicon: lexicon, contextModel: contextModel, reranker: reranker)
        }
    }
}
