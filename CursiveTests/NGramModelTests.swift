@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// The experimental n-gram context model (`scripts/build-context-ngrams.sh`) as bundled with
/// the keyboard. Skipped when the table hasn't been built.
@MainActor
struct NGramModelTests {
    nonisolated static let keyboard = Bundle.main.builtInPlugInsURL
        .flatMap { Bundle(url: $0.appending(path: "CursiveKeyboard.appex")) }
    nonisolated static let tableURL = keyboard?.url(forResource: "en-US", withExtension: "ngram")

    @Test(.enabled(if: tableURL != nil))
    func bundledTableMatchesTheDictionaryAndRanksByContext() throws {
        let lexicon = try #require(Self.keyboard?.url(forResource: "en-US", withExtension: "lexicon")
            .flatMap { Lexicon(contentsOf: $0) })
        let url = try #require(Self.tableURL)
        let model = try #require(NGramModel(contentsOf: url, lexicon: lexicon))
        #expect(model.vocabularySize == lexicon.entryCount + 2)
        // "Hill" and "hill" share an id; unknown words score as <unk>.
        #expect(model.id(for: "Hill") == model.id(for: "hill"))
        #expect(model.id(for: "qzxqzx") == nil)
        func best(_ candidates: [String], after context: [String]) -> String {
            let scores = model.logProbabilities(of: candidates, after: context)
            return scores.indices.max { scores[$0] < scores[$1] }.map { candidates[$0] } ?? ""
        }
        #expect(best(["much", "mush", "mich"], after: ["thank", "you", "very"]) == "much")
        #expect(best(["of", "if", "on"], after: ["one"]) == "of")
        #expect(best(["the", "thee", "then"], after: []) == "the") // a sentence start
    }

    /// The decoder's n-gram path (`SwipeDecoderEngine.contextModel`) on synthetic swipes through
    /// the key centres, decoded by the real encoder.
    @Test(.enabled(if: tableURL != nil))
    func decoderRanksWithTheNGramModel() throws {
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let url = try #require(Self.tableURL)
        let ngram = try #require(NGramModel(contentsOf: url, lexicon: lexicon))
        let decoder = try #require(TestModels.engine(lexicon: lexicon, contextModel: ngram))
        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres = Dictionary(keys.map { ($0.label, CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { a, _ in a }
        func swipe(_ word: String) -> SwipePath {
            var points: [SwipePoint] = []
            let letters = word.map { centres[String($0)] ?? .zero }
            for (from, to) in zip(letters, letters.dropFirst()) {
                for step in 0 ..< 8 {
                    let t = Double(step) / 8
                    points.append(SwipePoint(
                        x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t,
                        time: Double(points.count) * 0.012
                    ))
                }
            }
            return SwipePath(points: points, width: 430, height: 230)
        }
        #expect(decoder.decode(swipe("much"), keys: keys, context: ["thank", "you", "very"]).first == "much")
        #expect(decoder.decode(swipe("hello"), keys: keys, context: []).first == "hello")
        #expect(decoder.decode(swipe("world"), keys: keys, context: ["hello"]).first == "world")
    }

    @Test(.enabled(if: tableURL != nil))
    func predictsNextWords() throws {
        let lexicon = try #require(Self.keyboard?.url(forResource: "en-US", withExtension: "lexicon")
            .flatMap { Lexicon(contentsOf: $0) })
        let url = try #require(Self.tableURL)
        let model = try #require(NGramModel(contentsOf: url, lexicon: lexicon))
        #expect(model.predictions(after: ["thank", "you", "very"], limit: 3).first == "much")
        #expect(model.predictions(after: ["I", "don't"], limit: 5).contains("know"))
        #expect(model.predictions(after: [], limit: 3).isEmpty) // none at a sentence start
    }

    @Test func formatThreeNeedsItsDictionary() {
        // A CNG3 table without the lexicon it was built against doesn't load.
        guard let url = Self.tableURL else { return }
        #expect(NGramModel(contentsOf: url) == nil)
    }
}
