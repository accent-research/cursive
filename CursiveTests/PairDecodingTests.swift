@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Decoding swipes in pairs and the template term (design-notes item 23).
@MainActor
struct PairDecodingTests {
    // MARK: - Template term

    private func geometry(_ word: String) throws -> SwipeTemplate.Geometry {
        // A 3×10 grid of keys 0.1 apart; the path runs through the word's keys.
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var centres = [SwipeTemplate.Point?](repeating: nil, count: 26)
        for (row, letters) in rows.enumerated() {
            for (column, letter) in letters.enumerated() {
                centres[Int(letter.asciiValue ?? 97) - 97] = .init(
                    x: 0.05 + 0.1 * Double(column) + 0.05 * Double(row),
                    y: 0.2 + 0.3 * Double(row)
                )
            }
        }
        let stops = word.compactMap { centres[Int($0.asciiValue ?? 97) - 97] }
        let path = SwipeTemplate.resample(stops) + []
        var features = [Float](repeating: 0, count: 2 * path.count)
        for (index, point) in path.enumerated() {
            features[index] = Float(point.x)
            features[path.count + index] = Float(point.y)
        }
        return try #require(SwipeTemplate.Geometry(features: features, centres: centres))
    }

    @Test func thePathsOwnWordHasNoTemplatePenalty() throws {
        let geometry = try geometry("hello")
        // Not quite 0: the path is resampled twice, which cuts its corners a little.
        let own = try #require(geometry.term(for: "hello"))
        #expect(own > -0.1)
        #expect(geometry.term(for: "Hello") == own, "case doesn't matter")
        #expect(try #require(geometry.term(for: "jello")) < -0.5, "a different first key costs about a key")
        #expect(try #require(geometry.term(for: "help")) < -0.2)
        #expect(geometry.term(for: "héllo") != nil, "letters fold as in the dictionary")
    }

    // MARK: - Pairs in the keyboard

    private static let lexiconFolder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "CursiveKeyboard/Lexicon")

    /// The real dictionary and context model; nil if the table isn't built.
    private func keyboard(
        autocorrect: Bool = true,
        strength: CorrectionStrength = .balanced
    ) throws -> KeyboardHarness? {
        guard let lexicon = Lexicon(contentsOf: Self.lexiconFolder.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: Self.lexiconFolder.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = autocorrect
        settings.correctionStrength = strength
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: model))
        keyboard.controller.decoderEngine = engine
        return keyboard
    }

    /// A swipe read as `scores` (spelling: swipe score without context), best first by score.
    private func swipe(_ keyboard: KeyboardHarness, _ scores: [String: Double]) {
        guard let engine = keyboard.controller.decoderEngine else {
            Issue.record("no decoder")
            return
        }
        engine.lastSwipeScores = scores
        keyboard.controller.keyboardView(
            keyboard.controller.keyboardView, didSwipe: SwipePath(points: [], width: 1, height: 1),
            candidates: scores.sorted { $0.value > $1.value }.map(\.key)
        )
        keyboard.controller.textDidChange(nil)
    }

    /// "in short" / "I'm sorry" (user, 2026-11-17): read alone, the first swipe looks like "in",
    /// and after "in" the second reads as "short"; but the second swipe is a much better
    /// "sorry", and "I'm sorry" wins as a pair (by about 1.5 nats with the bundled table).
    private static let first = ["in": -1.0, "I'm": -1.6, "on": -2.5]
    private static let second = ["sorry": -1.0, "short": -3.5, "story": -4.6]

    @Test func theSecondSwipeCanChangeTheFirstWordAndBackspaceUndoesIt() throws {
        guard let keyboard = try keyboard() else { return }
        swipe(keyboard, Self.first)
        #expect(keyboard.text == "in")
        swipe(keyboard, Self.second)
        #expect(keyboard.text == "I'm sorry")
        keyboard.backspace()
        // Both words back as the keyboard put them in (this harness passes the second swipe's
        // candidates in swipe-score order, without the context ranking).
        #expect(keyboard.text == "in sorry", "both words back")
        // Not changed again while the keyboard is open.
        #expect(keyboard.controller.keptPairOriginals.contains("in"))
    }

    @Test func nonMutatingKeysPreserveLastPairRevision() throws {
        guard let keyboard = try keyboard() else { return }
        swipe(keyboard, Self.first)
        swipe(keyboard, Self.second)
        #expect(keyboard.text == "I'm sorry")
        keyboard.tap(.shift)
        keyboard.tap(.switchLayer(.numbers))
        keyboard.tap(.switchLayer(.letters))
        keyboard.tap(.capsLock)
        keyboard.tap(.capsLock)
        #expect(keyboard.controller.lastPairRevision != nil, "non-mutating keys must not clear lastPairRevision")
        keyboard.backspace()
        #expect(keyboard.text == "in sorry", "backspace still undoes the pair revision after non-mutating keys")
    }

    @Test func goingBackIntoARevisedWordOffersTheOriginal() throws {
        guard let keyboard = try keyboard() else { return }
        swipe(keyboard, Self.first)
        swipe(keyboard, Self.second)
        try keyboard.moveCursor(after: "I'm")
        keyboard.pick("in")
        #expect(keyboard.text == "in sorry")
    }

    @Test func notWithAutocorrectionOffOrAfterAPickedWord() throws {
        guard let off = try keyboard(autocorrect: false) else { return }
        swipe(off, Self.first)
        swipe(off, Self.second)
        #expect(off.text == "in sorry")

        guard let picked = try keyboard() else { return }
        swipe(picked, Self.first)
        picked.pick("on")
        swipe(picked, Self.second)
        #expect(picked.text.hasPrefix("on "), "a picked word is the user's choice")
        // Cautious needs a 2-nat win; this pair wins by about 1.5.
        guard let cautious = try keyboard(strength: .cautious) else { return }
        swipe(cautious, Self.first)
        swipe(cautious, Self.second)
        #expect(cautious.text == "in sorry")
    }

    @Test func theMarginDecides() throws {
        guard let keyboard = try keyboard() else { return }
        let engine = try #require(keyboard.controller.decoderEngine)
        let revision = try #require(engine.revisePair(
            first: Self.first, firstWord: "in", second: Self.second, before: [], margin: 0
        ))
        #expect(revision.first == "I'm" && revision.second == "sorry")
        #expect(engine.revisePair(
            first: Self.first, firstWord: "in", second: Self.second, before: [], margin: revision.gain + 0.01
        ) == nil)
        #expect(SwipeDecoderEngine.pairMargin(for: .cautious) > SwipeDecoderEngine.pairMargin(for: .balanced))
        #expect(SwipeDecoderEngine.pairMargin(for: .balanced) > SwipeDecoderEngine.pairMargin(for: .eager))
    }

    /// Words for the random pruning cases: some that pair up, some that don't.
    private static let pruningWords = [
        "in",
        "I'm",
        "on",
        "is",
        "it",
        "sorry",
        "sorts",
        "short",
        "story",
        "going",
        "doing",
        "home",
        "hone",
        "the",
        "then",
        "them",
        "a",
        "an",
        "and",
        "are",
        "we",
        "were",
        "to",
        "too",
        "two",
        "for",
        "four",
        "of",
        "off",
        "or",
        "out",
        "our",
        "your",
        "you",
    ]

    /// Item 19, 2026-11-19: the pair check prunes first words that can't win. Same answer as
    /// scoring every pair, over many random cases with the real models.
    @Test(.enabled(if: TestModels.appex != nil)) func pruningPairsGivesTheSameAnswer() throws {
        let appex = try #require(TestModels.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let ngram = NGramModel(contentsOf: appex.appending(path: "en-US.ngram"), lexicon: lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: ngram))
        let words = Self.pruningWords
        var random = SplitMix64(seed: 2_026_119)
        var revised = 0
        for _ in 0 ..< 400 {
            func scores() -> [String: Double] {
                Dictionary(uniqueKeysWithValues: words.shuffled(using: &random).prefix(16).map {
                    ($0, -12.0 * Double(random.next() % 1_000_001) / 1_000_000)
                })
            }
            let first = scores(), second = scores()
            let kept = try #require(first.max { $0.value < $1.value }?.key)
            let contexts: [[String]] = [["we", "are"], ["thank", "you"], [], ["I", "am"]]
            let before = contexts[random.nextInt(upperBound: contexts.count)]
            let margins: [Double] = [0.5, 1.0, 2.0]
            let margin = margins[random.nextInt(upperBound: margins.count)]
            let pruned = engine.revisePair(
                first: first,
                firstWord: kept,
                second: second,
                before: before,
                margin: margin
            )
            let full = engine.revisePair(
                first: first, firstWord: kept, second: second, before: before, margin: margin, pruning: false
            )
            #expect(pruned == full)
            revised += full == nil ? 0 : 1
        }
        #expect(revised > 0, "some cases revise, so the comparison means something")
    }

    // MARK: - Sentence-end punctuation rescoring

    @Test func sentenceEndPunctuationRevisesAndUndoRestores() throws {
        guard let keyboard = try keyboard() else { return }
        let engine = try #require(keyboard.controller.decoderEngine)
        let ngram = try #require(engine.contextModel as? NGramModel)
        let scorer = MockSentenceEndScorer(endScores: ["the": -10.0, "three": -0.5, "mr": -10.0, "my": -0.5])
        let blended = BlendedContextModel(ngram: ngram, neural: scorer, weight: 0.7)
        engine.contextModel = blended

        let scores = ["the": -1.0, "three": -1.2]
        let revision = try #require(engine.reviseForSentenceEnd(
            candidates: scores, currentWord: "the", before: ["we", "saw"], margin: 0.5
        ))
        #expect(revision.word == "three")
        #expect(revision.gain > 0.5)
        #expect(engine.reviseForSentenceEnd(
            candidates: scores, currentWord: "the", before: ["we", "saw"], margin: revision.gain + 0.01
        ) == nil)

        swipe(keyboard, scores)
        #expect(keyboard.text == "the")
        keyboard.type(".")
        #expect(keyboard.text == "three.", "period evidence should revise to the sentence-final word")
        keyboard.backspace()
        #expect(keyboard.text == "the", "backspace right after should restore the original swiped word")

        swipe(keyboard, ["Mr": -1.0, "my": -1.2])
        keyboard.type(".")
        #expect(keyboard.text == "the Mr.", "abbreviations do not trigger sentence-end revision")
    }

    @Test func legacyContextModelWithoutEndTokenReturnsNilEndProbability() throws {
        guard let keyboard = try keyboard() else { return }
        let ngram = try #require(keyboard.controller.decoderEngine?.contextModel as? NGramModel)
        #expect(ngram.endOfSentenceLogProbability(after: ["we", "saw", "the"]) == nil)
        let engine = try #require(keyboard.controller.decoderEngine)
        #expect(engine.reviseForSentenceEnd(
            candidates: ["the": -1.0, "three": -1.2], currentWord: "the", before: ["we", "saw"], margin: 0.5
        ) == nil)
    }

    @Test func bundledContextModelScoresSentenceEnd() throws {
        guard let appex = TestModels.appex,
              let modelURL = Bundle(url: appex)?.url(forResource: "CursiveContext", withExtension: "mlmodelc"),
              let vocabURL = Bundle(url: appex)?.url(forResource: "CursiveContext-vocab", withExtension: "txt"),
              let neural = NeuralContextModel(compiledModelURL: modelURL, vocabularyURL: vocabURL)
        else { return }
        let themEnd = try #require(neural.endOfSentenceLogProbability(after: ["we", "saw", "them"]))
        let theEnd = try #require(neural.endOfSentenceLogProbability(after: ["we", "saw", "the"]))
        #expect(themEnd.isFinite && themEnd < 0)
        #expect(theEnd.isFinite && theEnd < 0)
        #expect(themEnd > theEnd, "completed sentence end should score higher than trailing article")
    }
}

extension PairDecodingTests {
    @Test func tapSentenceEndRescoringRescuesFinalTypoAndPreservesAbbreviationsAndUnknowns() throws {
        guard let keyboard = try keyboard() else { return }
        let engine = try #require(keyboard.controller.decoderEngine)
        let originalContext = engine.contextModel
        defer { engine.contextModel = originalContext }
        let ngram = try #require((originalContext as? BlendedContextModel)?.ngram ?? (originalContext as? NGramModel))
        engine.contextModel = BlendedContextModel(
            ngram: ngram,
            neural: MockSentenceEndScorer(
                wordScores: ["the": -1.5, "then": -2.5], defaultWordScore: -10.0,
                endScores: ["the": -12.0, "then": -0.2, "thn": -4.0], defaultEndScore: -10.0
            ),
            weight: 0.7
        )
        let wordCtx: ([String]) -> [Float]? = { words in
            words.map { $0.lowercased() == "the" ? -2.2 : ($0.lowercased() == "then" ? -3.2 : -10.0) }
        }
        let eos: ([String]) -> Float? = { words in
            ["the": -12.0, "then": -0.2, "thn": -4.0][words.last?.lowercased() ?? ""] ?? -10.0
        }
        let lex = engine.lexicon
        #expect(Autocorrection.correction(
            for: "thn", lexicons: [lex], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: wordCtx, pairLogProbability: nil, endLogProbability: nil
        ) == "the")
        #expect(Autocorrection.correction(
            for: "thn", lexicons: [lex], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: wordCtx, pairLogProbability: nil, endLogProbability: eos
        ) == "then")
        #expect(Autocorrection.correction(
            for: "Kaelen", lexicons: [lex], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: { $0.map { _ in Float(-6.0) } }, pairLogProbability: nil,
            endLogProbability: { _ in -1.5 }
        ) == nil)
        keyboard.appSetsText("thn")
        keyboard.type(".")
        #expect(keyboard.text == "the.")
        keyboard.appSetsText("Talk to Mr")
        keyboard.type(".")
        #expect(keyboard.text == "Talk to Mr.")
        keyboard.appSetsText("We saw thn")
        keyboard.type(" ")
        #expect(keyboard.text == "We saw the ")
        keyboard.appSetsText("We saw thn")
        keyboard.type(".")
        #expect(keyboard.text == "We saw then.")
        keyboard.backspace()
        #expect(keyboard.text == "We saw thn")
    }
}

extension PairDecodingTests {
    @Test func swipeToTapLookAheadRevisesAndUndoesAcrossDirectAndManualSpace() throws {
        guard let direct = try keyboard() else { return }
        swipe(direct, Self.first)
        #expect(direct.text == "in")
        direct.type("sorry ")
        #expect(direct.text == "I'm sorry ", "direct tap after swipe triggers look-ahead revision")
        direct.tap(.backspace)
        #expect(direct.text == "in sorry ")
        #expect(direct.controller.keptPairOriginals.contains("in"))

        guard let spaced = try keyboard() else { return }
        swipe(spaced, Self.first)
        spaced.type(" sorry ")
        #expect(spaced.text == "I'm sorry ", "manual space + tap after swipe triggers look-ahead revision")
        spaced.tap(.backspace)
        #expect(spaced.text == "in sorry ")

        guard let picked = try keyboard() else { return }
        swipe(picked, Self.first)
        picked.pick("on")
        picked.type("sorry ")
        #expect(picked.text == "on sorry ", "picked swipes must not be revised by following taps")

        guard let off = try keyboard(autocorrect: false) else { return }
        swipe(off, Self.first)
        off.type("sorry ")
        #expect(off.text == "in sorry ")
    }
}

private final class MockSentenceEndScorer: NextWordScorer, @unchecked Sendable {
    let wordScores: [String: Float], defaultWordScore: Float
    let endScores: [String: Float], defaultEndScore: Float?

    init(
        wordScores: [String: Float] = [:], defaultWordScore: Float = -3.0,
        endScores: [String: Float], defaultEndScore: Float? = nil
    ) {
        self.wordScores = wordScores
        self.defaultWordScore = defaultWordScore
        self.endScores = endScores
        self.defaultEndScore = defaultEndScore
    }

    func logProbabilities(of words: [String], after _: [String]) -> [Float?]? {
        words.map { wordScores[$0.lowercased()] ?? defaultWordScore }
    }

    func endOfSentenceLogProbability(after context: [String]) -> Float? {
        context.last.flatMap { endScores[$0.lowercased()] ?? defaultEndScore }
    }
}
