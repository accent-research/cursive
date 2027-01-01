@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct SloppyAutocorrectTests {
    private static var realAssets: (lexicon: Lexicon, ngram: NGramModel)? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        return (lexicon, ngram)
    }

    private static func exactTapContext(for word: String, centres: [TapPoint]) -> TapContext {
        let points = word.lowercased().compactMap { char -> TapPoint? in
            guard let ascii = char.asciiValue, ascii >= 97, ascii <= 122 else { return nil }
            return centres[Int(ascii - 97)]
        }
        return TapContext(points: points, keyCentres: centres)
    }

    @Test func letterLayoutKeyCentresMatchPhysicalPhoneGeometry() throws {
        let qwerty = LetterLayout.qwerty.keyCentres
        #expect(qwerty.count == 26)
        for (char, expectedX) in [("q", Float(0.0)), ("s", 1.5), ("z", 1.5), ("m", 7.5), ("l", 8.5)] {
            let ascii = try #require(Character(char).asciiValue)
            #expect(abs(qwerty[Int(ascii - 97)].x - expectedX) < 1e-5)
        }
        #expect(LetterLayout.qwerty.diagonalNeighbours[11].contains(12))
        let dvorak = LetterLayout.dvorak.keyCentres
        #expect(abs(dvorak[16].x - 1.0) < 1e-5)
        let kasroz = LetterLayout.kasroz.keyCentres
        #expect(abs(kasroz[6].x - 1.0) < 1e-5 && abs(kasroz[6].y - 0.0) < 1e-5)
    }

    @Test func trieGuidedFallbackRescuesMultiSlipAndDiagonalWords() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [CorrectionCase] = [
            CorrectionCase("vondidrr", ["we", "should"], "consider"),
            CorrectionCase("ebrtuone", ["to", "thank"], "everyone"),
            CorrectionCase("outdrznfkng", ["business", "issues"], "outstanding"),
            CorrectionCase("pmdase", [], "Please"),
            CorrectionCase("thjnn", ["i"], "think"),
        ]
        for item in cases {
            let typed = item.context.isEmpty ? item.typed.capitalized : item.typed
            let out = Autocorrection.correction(
                for: typed, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: item.context.isEmpty,
                contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: item.context) },
                pairLogProbability: { ngram.contextualLogProbabilities(of: [$1], after: item.context + [$0])?.first }
            )
            #expect(out == item.expected, "\(typed) after \(item.context): \(out ?? "nil")")
        }
        for (name, before) in [("Vallarta", ["puerto"]), ("McElroy", []), ("Bahuguna", [])] {
            let out = Autocorrection.correction(
                for: name, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: before.isEmpty,
                contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: before) },
                pairLogProbability: { ngram.contextualLogProbabilities(of: [$1], after: before + [$0])?.first }
            )
            #expect(out == nil, "\(name) became \(out ?? "nil")")
        }
    }

    @Test func sloppySpaceSplitsFixSpacebarPlusLetterSlipInContext() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [CorrectionCase] = [
            CorrectionCase("withbthr", ["concerned"], "with the"),
            CorrectionCase("ofbthr", ["one"], "of the"),
        ]
        for item in cases {
            let cased = item.context.isEmpty ? item.typed.capitalized : item.typed
            let out = Autocorrection.correction(
                for: cased, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: item.context.isEmpty,
                contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: item.context) },
                pairLogProbability: { ngram.contextualLogProbabilities(of: [$1], after: item.context + [$0])?.first }
            )
            #expect(out == item.expected, "\(cased) after \(item.context): \(out ?? "nil")")
        }
    }

    @Test func motorOrthographicChannelPreservesExactCentres() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let centres = LetterLayout.qwerty.keyCentres
        for slang in ["yeet", "bae", "omg", "skrrt", "srsly", "rizz"] {
            let out = Autocorrection.correction(
                for: slang, lexicons: [lexicon], strength: .eager,
                atSentenceStart: false, tapContext: Self.exactTapContext(for: slang, centres: centres)
            )
            #expect(out == nil, "\(slang) at exact centres became \(out ?? "nil")")
        }
        #expect(Autocorrection.correction(
            for: "definately", lexicons: [lexicon], strength: .cautious,
            atSentenceStart: false, tapContext: Self.exactTapContext(for: "definately", centres: centres)
        ) == "definitely")
        let leafKept = Autocorrection.correction(
            for: "leaf", lexicons: [lexicon], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: ["taking", "the"]) },
            tapContext: Self.exactTapContext(for: "leaf", centres: centres)
        )
        #expect(leafKept == nil)
    }

    @Test func motorOrthographicChannelLiftsBoundarySlips() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let centres = LetterLayout.qwerty.keyCentres
        let sCentre = centres[18], dCentre = centres[3]
        let wadBoundary = TapContext(
            points: [
                centres[22],
                centres[0],
                TapPoint(x: 0.46 * sCentre.x + 0.54 * dCentre.x, y: dCentre.y + 0.14),
            ],
            keyCentres: centres
        )
        let wadFixed = Autocorrection.correction(
            for: "Wad", lexicons: [lexicon], strength: .balanced, atSentenceStart: true,
            contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: []) },
            tapContext: wadBoundary
        )
        #expect(wadFixed == "Was")

        let tCentre = centres[19], yCentre = centres[24], oCentre = centres[14], kCentre = centres[10]
        let ykBoundary = TapContext(
            points: [
                TapPoint(x: 0.46 * tCentre.x + 0.54 * yCentre.x, y: 0.46 * tCentre.y + 0.54 * yCentre.y + 0.12),
                TapPoint(x: 0.46 * oCentre.x + 0.54 * kCentre.x, y: 0.46 * oCentre.y + 0.54 * kCentre.y + 0.12),
            ],
            keyCentres: centres
        )
        let ykFixed = Autocorrection.correction(
            for: "yk", lexicons: [lexicon], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: ["want"]) },
            tapContext: ykBoundary
        )
        #expect(ykFixed == "to")
    }

    @Test func keyboardViewCapturesPerWordTapsAndClearsOnBoundaries() throws {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.correctionStrength = .balanced
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon, contextModel: ngram)
        harness.controller.inputView?.frame = CGRect(x: 0, y: 0, width: 393, height: 270)
        harness.controller.inputView?.layoutIfNeeded()
        let view = harness.controller.keyboardView

        func keyView(_ label: String) -> KeyCapView? {
            view.keyViews.joined().first { $0.spec.action == .character(label) }
        }
        let wKey = try #require(keyView("w"))
        let aKey = try #require(keyView("a"))
        let sKey = try #require(keyView("s"))
        let dKey = try #require(keyView("d"))
        let fKey = try #require(keyView("f"))
        let backspaceKey = try #require(view.keyViews.joined().first { $0.spec.action == .backspace })
        let spaceKey = try #require(view.keyViews.joined().first { $0.spec.action == .space })

        func tapPoint(_ point: CGPoint) {
            view.tap(at: point)
            harness.controller.textDidChange(nil)
            harness.controller.flushBarWork()
        }

        tapPoint(wKey.center)
        tapPoint(aKey.center)
        tapPoint(fKey.center)
        tapPoint(backspaceKey.center)
        tapPoint(CGPoint(x: 0.47 * sKey.center.x + 0.53 * dKey.center.x, y: dKey.center.y + 4))
        tapPoint(spaceKey.center)
        #expect(harness.text.lowercased() == "was ")
        #expect(view.takeWordTapContext(for: "was") == nil, "separator cleared the word tap buffer")

        tapPoint(wKey.center)
        tapPoint(aKey.center)
        harness.controller.isPrivateMode = true
        harness.controller.textDidChange(nil)
        #expect(view.takeWordTapContext(for: "wa") == nil)
    }

    @Test func heavyTailedMotorChannelRescuesSingleWildOutlierTap() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let centres = LetterLayout.qwerty.keyCentres
        let inv2SX2 = 0.5 / (Float(0.40) * 0.40)
        let inv2SY2 = 0.5 / (Float(0.34) * 0.34)
        // A wild tap ~1.8 key widths off 'n' in "think" saturates far less softly under Student-t than Gaussian.
        let nCentre = centres[Int((Character("n").asciiValue ?? 97) - 97)]
        let wildTap = TapPoint(x: nCentre.x + 1.8, y: nCentre.y + 0.14)
        let studentT = Autocorrection.tapLogLikelihood(
            wildTap, centre: nCentre, inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: 0.14, tailDF: 5.0
        )
        let gaussian = Autocorrection.tapLogLikelihood(
            wildTap, centre: nCentre, inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: 0.14, tailDF: 0
        )
        #expect(studentT > gaussian)
        // Typed "thimk" where 'm' was a wild outlier (~1.8 widths right of 'n') still fixes to "think".
        var points = Self.exactTapContext(for: "think", centres: centres).points
        points[3] = wildTap
        let out = Autocorrection.correction(
            for: "thimk", lexicons: [lexicon], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: ["i"]) },
            tapContext: TapContext(points: points, keyCentres: centres)
        )
        #expect(out == "think")
    }

    @Test func prunedTwoIndelSearchRescuesLongerWordsWithoutTouchingSlang() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        // Two dropped letters ("recmmnd" -> "recommend") or two extra letters ("beecausse" -> "because")
        // on length >= 6 words are found by the pruned 2-indel walker.
        let out = Autocorrection.correction(
            for: "beecausse", lexicons: [lexicon], strength: .balanced, atSentenceStart: false,
            contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: ["left"]) }
        )
        #expect(out == "because")
        for slang in ["yeet", "skrrt", "srsly", "bae", "rizz"] {
            let untouched = Autocorrection.correction(
                for: slang, lexicons: [lexicon], strength: .eager, atSentenceStart: false
            )
            #expect(untouched == nil, "\(slang) became \(untouched ?? "nil")")
        }
    }

    @Test func multiWordContractionAndJoinedSlipSplits() {
        guard let (lexicon, ngram) = Self.realAssets else { return }
        let cases: [CorrectionCase] = [
            CorrectionCase("goingtothe", ["i", "am"], "going to the"),
            CorrectionCase("willctrycto", ["i"], "will try to"),
            CorrectionCase("idontknow", [], "I don't know"),
            CorrectionCase("talecare", [], "take care"),
        ]
        for item in cases {
            let out = Autocorrection.correction(
                for: item.typed, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: item.context.isEmpty,
                contextLogProbabilities: { ngram.contextualLogProbabilities(of: $0, after: item.context) },
                pairLogProbability: { ngram.contextualLogProbabilities(of: [$1], after: item.context + [$0])?.first },
                chainLogProbability: { prefix, next in
                    ngram.contextualLogProbabilities(of: [next], after: item.context + prefix)?.first
                }
            )
            #expect(out == item.expected, "\(item.typed) after \(item.context): \(out ?? "nil")")
        }
    }
}
