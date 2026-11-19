@testable import CursiveKeyboardKit
import Foundation

/// The keyboard's models as built into the app, for tests that decode real swipes.
nonisolated enum TestModels {
    static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
    static let encoderURL = appex.flatMap { Bundle(url: $0)?.url(
        forResource: "CursiveEncoder",
        withExtension: "mlmodelc"
    ) }

    static func encoder() -> CoreMLSwipeEncoder? {
        encoderURL.flatMap { CoreMLSwipeEncoder(compiledModelURL: $0) }
    }

    static func engine(lexicon: Lexicon, contextModel: NGramModel? = nil) -> SwipeDecoderEngine? {
        encoder().map { SwipeDecoderEngine(encoder: $0, lexicon: lexicon, contextModel: contextModel) }
    }
}
