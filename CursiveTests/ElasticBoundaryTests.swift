@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Unit and end-to-end tests for Roadmap §6.2 elastic word-boundary decoding
/// (`Autocorrection+ElasticBoundary.swift`, `KeyboardViewController+Retroactive.swift`).
@MainActor
struct ElasticBoundaryTests {
    private static var realAssets: (lexicon: Lexicon, ngram: NGramModel)? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        return (lexicon, ngram)
    }

    private func keyboard(autocorrect: Bool = true, privateMode: Bool = false) throws -> KeyboardHarness? {
        guard let (lexicon, ngram) = Self.realAssets,
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = autocorrect
        settings.correctionStrength = .balanced
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        if privateMode {
            harness.controller.isPrivateMode = true
        }
        return harness
    }

    private struct BoundaryCase {
        var left: String
        var right: String
        var context: [String]
        var expected: String

        init(_ left: String, _ right: String, _ context: [String], _ expected: String) {
            self.left = left
            self.right = right
            self.context = context
            self.expected = expected
        }
    }

    @Test func spuriousSpaceMergesCommonSplitWords() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [BoundaryCase] = [
            .init("th", "e", ["read"], "the"),
            .init("wi", "th", ["go"], "with"),
            .init("an", "d", ["you"], "and"),
            .init("to", "gether", ["work"], "together"),
            .init("bec", "ause", ["leave"], "because"),
        ]
        for item in cases {
            let revision = Autocorrection.elasticBoundaryCorrection(
                for: .init(leftWord: item.left, rightWord: item.right),
                lexicons: [lexicon], strength: .balanced,
                isUserWord: { _ in false }, isDemoted: { _ in false },
                atSentenceStart: item.context.isEmpty, before: item.context, model: ngram
            )
            let got = revision?.replacement ?? "nil"
            #expect(revision?.replacement == item.expected, "\(item.left) \(item.right) → \(got)")
            #expect(revision?.kind == .spuriousSpaceMerge)
        }
    }

    @Test func spaceForLetterSubstitutionAndSpatialProximity() throws {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [BoundaryCase] = [
            .init("a", "out", ["talk"], "about"),
            .init("o", "er", ["walk"], "over"),
            .init("gi", "e", ["please"], "give"),
            .init("be", "ause", ["stay"], "because"),
        ]
        for item in cases {
            let revision = Autocorrection.elasticBoundaryCorrection(
                for: .init(leftWord: item.left, rightWord: item.right),
                lexicons: [lexicon], strength: .balanced,
                isUserWord: { _ in false }, isDemoted: { _ in false },
                atSentenceStart: item.context.isEmpty, before: item.context, model: ngram
            )
            let got = revision?.replacement ?? "nil"
            #expect(revision?.replacement == item.expected, "\(item.left) \(item.right) → \(got)")
            #expect(revision?.kind == .spaceForLetter)
        }
        // Spatial disambiguation: "ha e" could be "have" ('v') or "hate" (not space-bar neighbour).
        // Test "co e" -> "come" ('m') vs "cove" ('v') with space tap near 'm' vs 'v'.
        let centres = LetterLayout.qwerty.keyCentres
        let mCentre = centres[Int((Character("m").asciiValue ?? 97) - 97)]
        let vCentre = centres[Int((Character("v").asciiValue ?? 97) - 97)]
        let nearM = TapPoint(x: mCentre.x, y: mCentre.y + 0.35)
        let nearV = TapPoint(x: vCentre.x, y: vCentre.y + 0.35)
        let customLexData = try LexiconBuilder.build([
            .init(spelling: "come", count: 10_000),
            .init(spelling: "cove", count: 10_000),
            .init(spelling: "co", count: 1),
        ])
        let customLex = try #require(Lexicon(data: customLexData))
        let flatLM = ConstantContextModel(logProb: -6.0)
        let pickM = Autocorrection.elasticBoundaryCorrection(
            for: .init(leftWord: "co", rightWord: "e", spaceTapPoint: nearM, keyCentres: centres),
            lexicons: [customLex], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false },
            atSentenceStart: false, before: [], model: flatLM
        )
        let pickV = Autocorrection.elasticBoundaryCorrection(
            for: .init(leftWord: "co", rightWord: "e", spaceTapPoint: nearV, keyCentres: centres),
            lexicons: [customLex], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false },
            atSentenceStart: false, before: [], model: flatLM
        )
        #expect(pickM?.replacement == "come")
        #expect(pickV?.replacement == "cove")
    }

    @Test func boundaryShiftFixesCrossThumbPairs() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [BoundaryCase] = [
            .init("an", "dthe", ["you"], "and the"),
            .init("thec", "at", ["saw"], "the cat"),
        ]
        for item in cases {
            let revision = Autocorrection.elasticBoundaryCorrection(
                for: .init(leftWord: item.left, rightWord: item.right),
                lexicons: [lexicon], strength: .balanced,
                isUserWord: { _ in false }, isDemoted: { _ in false },
                atSentenceStart: item.context.isEmpty, before: item.context, model: ngram
            )
            let got = revision?.replacement ?? "nil"
            #expect(revision?.replacement == item.expected, "\(item.left) \(item.right) → \(got)")
            #expect(revision?.kind == .boundaryShift)
        }
    }

    @Test func cleanPairsAndProperNounsAreNotMerged() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let untouched: [BoundaryCase] = [
            .init("in", "the", ["live"], ""),
            .init("to", "be", ["want"], ""),
            .init("New", "York", ["visit"], ""),
            .init("of", "it", ["part"], ""),
            .init("a", "cat", ["saw"], ""),
            .init("he", "said", ["then"], ""),
        ]
        for item in untouched {
            let revision = Autocorrection.elasticBoundaryCorrection(
                for: .init(leftWord: item.left, rightWord: item.right),
                lexicons: [lexicon], strength: .balanced,
                isUserWord: { _ in false }, isDemoted: { _ in false },
                atSentenceStart: item.context.isEmpty, before: item.context, model: ngram
            )
            let got = revision?.replacement ?? "nil"
            #expect(revision == nil, "\(item.left) \(item.right) unexpectedly changed to \(got)")
        }
    }

    @Test func endToEndMergeShowsUndoAndRevertsWithOneBackspace() throws {
        guard let harness = try keyboard() else { return }
        harness.type("th e ")
        #expect(harness.text == "the ")
        #expect(harness.controller.retroactiveUndoBar?.original == "th e")
        harness.tap(.backspace)
        #expect(harness.text == "th e ")
        harness.type("again th e ")
        #expect(harness.text.hasSuffix("again th e "), "undone merge stays kept for the session")
    }

    @Test func endToEndSpaceForLetterMergeAndUndoChip() throws {
        guard let harness = try keyboard() else { return }
        harness.type("talk a out ")
        #expect(harness.text == "talk about ")
        #expect(harness.controller.retroactiveUndoBar?.original == "a out")
        harness.controller.revertRetroactiveFromBar()
        #expect(harness.text == "talk a out ")
    }

    @Test func disabledWhenAutocorrectOffOrPrivateMode() throws {
        if let off = try keyboard(autocorrect: false) {
            off.type("th e ")
            #expect(off.text == "th e ")
        }
        if let priv = try keyboard(privateMode: true) {
            priv.type("th e ")
            #expect(priv.text == "th e ")
        }
    }

    @Test func spatialAndSloppyElasticBoundariesRecoverNoisyPairs() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [BoundaryCase] = [
            .init("bec", "suse", ["leave"], "because"),
            .init("t", "hecat", ["saw"], "the cat"),
            .init("an", "dthr", ["you"], "and the"),
        ]
        for item in cases {
            let revision = Autocorrection.elasticBoundaryCorrection(
                for: .init(leftWord: item.left, rightWord: item.right),
                lexicons: [lexicon], strength: .balanced,
                isUserWord: { _ in false }, isDemoted: { _ in false },
                atSentenceStart: item.context.isEmpty, before: item.context, model: ngram
            )
            let got = revision?.replacement ?? "nil"
            #expect(revision?.replacement == item.expected, "\(item.left) \(item.right) → \(got)")
        }
        let oneLetter = Autocorrection.elasticBoundaryCorrection(
            for: .init(leftWord: "o", rightWord: "want", typedLeftWord: "o", typedRightWord: "esnt"),
            lexicons: [lexicon], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false },
            atSentenceStart: true, before: [], model: ngram
        )
        #expect(oneLetter?.replacement != "want", "must never delete stray 1-letter word via merge")
    }

    @Test func endToEndNoisyMergeAfterFirstPassCorrectionUndoesToRawTyped() throws {
        guard let harness = try keyboard() else { return }
        harness.type("leave bec suse ")
        #expect(harness.text == "leave because ")
        #expect(harness.controller.retroactiveUndoBar?.original == "bec suse")
        harness.tap(.backspace)
        #expect(harness.text == "leave bec suse ")
    }
}

private final class ConstantContextModel: ContextModel {
    let logProb: Float

    init(logProb: Float) {
        self.logProb = logProb
    }

    func logProbabilities(of candidates: [String], after _: [String]) -> [Float] {
        Array(repeating: logProb, count: candidates.count)
    }

    func contextualLogProbabilities(of candidates: [String], after _: [String]) -> [Float]? {
        Array(repeating: logProb, count: candidates.count)
    }

    func predictions(after _: [String], limit _: Int) -> [String] {
        []
    }
}
