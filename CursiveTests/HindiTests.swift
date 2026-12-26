@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit, real-encoder swipe, and end-to-end controller tests for Hindi (`hi`) Devanagari Phase 1:
/// QWERTY phonetic transliteration (tap + swipe) and 4-row Devanagari InScript tap layout.
@MainActor
struct HindiTests {
    private static func makeLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "नमस्ते", count: 800_000, explicitKey: "namaste"),
            .init(spelling: "भारत", count: 950_000, explicitKey: "bharat"),
            .init(spelling: "हिंदी", count: 700_000, explicitKey: "hindi"),
            .init(spelling: "हिन्दी", count: 400_000, explicitKey: "hindi"),
            .init(spelling: "में", count: 1_200_000, explicitKey: "men"),
            .init(spelling: "धन्यवाद", count: 600_000, explicitKey: "dhanyavad"),
            .init(spelling: "दिल्ली", count: 650_000, explicitKey: "dilli"),
            .init(spelling: "आप", count: 900_000, explicitKey: "aap"),
            .init(spelling: "मैं", count: 850_000, explicitKey: "main"),
            .init(spelling: "क्या", count: 820_000, explicitKey: "kya"),
            .init(spelling: "कैसे", count: 720_000, explicitKey: "kaise"),
            .init(spelling: "बढ़िया", count: 500_000, explicitKey: "badhiya"),
            .init(spelling: "ज़िंदगी", count: 450_000, explicitKey: "zindagi"),
            .init(spelling: "राम", count: 300_000, explicitKey: "ram"),
            .init(spelling: "रोम", count: 100_000, explicitKey: "ram"),
        ])
        return try #require(Lexicon(data: data))
    }

    private func makeHarness(lexicon: Lexicon, layout: LetterLayout) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .hi
        settings.enabledLanguages = [.hi]
        settings.letterLayout = layout
        settings.setLayout(layout, for: .hi)
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .hi
        harness.controller.keyboardView.language = .hi
        harness.controller.keyboardView.letterLayout = layout
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func metadataAndInScriptLayoutMatchSpecification() {
        #expect(KeyboardLanguage.hi.usesDevanagariComposition)
        #expect(KeyboardLanguage.hi.usesComposition)
        #expect(KeyboardLanguage.hi.usesWordSpaces)
        #expect(KeyboardLanguage.hi.allowedLayouts == [.qwerty, .devanagariInScript])
        #expect(KeyboardLanguage.hi.currencySymbol == "₹")
        #expect(KeyboardLanguage.hi.assetPackID == "lang-hi")
        #expect(KeyboardLanguage.hi.shortBadge == "हि")
        #expect(KeyboardLanguage.hi.preferredTLDs.contains(".in"))
        #expect(KeyboardLanguage.hi.numbersPunctuationRow.contains("।"))
        #expect(KeyboardLanguage.hi.spaceKeyLabel == "स्पेस")
        #expect(KeyboardLanguage.hi.returnKeyLabel == "रिटर्न")
        #expect(LetterLayout.devanagariInScript.hasFourLetterRows)
        #expect(LetterLayout.devanagariInScript.hasShiftKey)
        #expect(LetterLayout.devanagariInScript.rowStrings.count == 4)
        #expect(LetterLayout.devanagariInScript.rowStrings.joined().unicodeScalars.count == 40)
        #expect(KeyboardLanguage.hi.uppercasedCharacter("क") == "ख")
        #expect(KeyboardLanguage.hi.uppercasedCharacter("ब") == "भ")
        #expect(KeyboardLanguage.hi.uppercasedCharacter("ं") == "ँ")
        #expect(KeyboardLanguage.hi.uppercasedCharacter("ा") == "आ")
    }

    @Test func transliteratorMapsCanonicalKeysVariantsAndRuleFallback() {
        #expect(DevanagariTransliterator.devanagariToKey("नमस्ते") == "namaste")
        #expect(DevanagariTransliterator.devanagariToKey("भारत") == "bharat")
        #expect(DevanagariTransliterator.devanagariToKey("हिंदी") == "hindi")
        #expect(DevanagariTransliterator.devanagariToKey("हिन्दी") == "hindi")
        #expect(DevanagariTransliterator.devanagariToKey("क्या") == "kya")
        #expect(DevanagariTransliterator.devanagariToKey("कैसे") == "kaise")
        #expect(DevanagariTransliterator.devanagariToKey("मैं") == "main")
        #expect(DevanagariTransliterator.devanagariToKey("आप") == "aap")
        #expect(DevanagariTransliterator.devanagariToKey("दिल्ली") == "dilli")
        #expect(DevanagariTransliterator.devanagariToKey("धन्यवाद") == "dhanyavad")
        #expect(DevanagariTransliterator.devanagariToKey("ज़िंदगी") == "zindagi")
        #expect(DevanagariTransliterator.devanagariToKey("न") == "na")

        let bhaaratKeys = DevanagariTransliterator.normalizedQueryKeys(for: "bhaarat")
        #expect(bhaaratKeys.contains("bharat"))
        let hindeeKeys = DevanagariTransliterator.normalizedQueryKeys(for: "hindee")
        #expect(hindeeKeys.contains("hindi"))

        #expect(DevanagariTransliterator.transliterate("namaste") == "नमस्ते")
        #expect(DevanagariTransliterator.transliterate("rohit") == "रोहित")
        #expect(DevanagariTransliterator.transliterate("bhaarat") == "भारत")
        #expect(DevanagariTransliterator.transliterate("aap") == "आप")
    }

    @Test func composerHandlesExactVariantsPrefixFallbackAndDemotion() throws {
        let lexicon = try Self.makeLexicon()
        #expect(DevanagariComposer.candidates(forLatin: "namaste", lexicons: [lexicon]).first == "नमस्ते")
        #expect(DevanagariComposer.candidates(forLatin: "bhaarat", lexicons: [lexicon]).first == "भारत")
        #expect(DevanagariComposer.candidates(forLatin: "hindee", lexicons: [lexicon]).first == "हिंदी")
        #expect(DevanagariComposer.candidates(forLatin: "namas", lexicons: [lexicon]).contains("नमस्ते"))
        let oov = DevanagariComposer.candidates(forLatin: "rohit", lexicons: [lexicon])
        #expect(oov.contains("रोहित"))
        #expect(oov.last == "rohit")

        let demoted = DevanagariComposer.candidates(
            forLatin: "ram", lexicons: [lexicon], deprioritized: ["राम"]
        )
        #expect(demoted.first == "रोम")
        #expect(demoted.contains("राम"))
        #expect(demoted.last == "ram")
    }

    @Test func qwertyHarnessComposesSpaceBarPickPunctuationReturnBackspaceAndPrivateMode() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try makeHarness(lexicon: lexicon, layout: .qwerty)
        harness.controller.isPrivateMode = true

        harness.type("namaste")
        #expect(harness.text == "namaste")
        #expect(harness.controller.hindiBuffer == "namaste")
        harness.tap(.space)
        #expect(harness.text == "नमस्ते ")
        #expect(harness.controller.hindiBuffer.isEmpty)
        #expect(harness.controller.learnedWords.count(of: "नमस्ते") == 0)

        harness.type("bharat")
        harness.tap(.character("।"))
        #expect(harness.text == "नमस्ते भारत।")
        #expect(harness.controller.hindiBuffer.isEmpty)

        harness.type("dil")
        harness.tap(.backspace)
        #expect(harness.controller.hindiBuffer == "di")
        harness.type("lli")
        #expect(harness.controller.selectHindiCandidate("दिल्ली"))
        #expect(harness.text == "नमस्ते भारत।दिल्ली ")

        harness.controller.isPrivateMode = false
        harness.type("dilli")
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.controller.suggestionBar.shownTitles.contains("दिल्ली"))
        harness.pick("दिल्ली")
        #expect(harness.text == "नमस्ते भारत।दिल्ली दिल्ली ")

        harness.type("aap")
        harness.tap(.returnKey)
        #expect(harness.text == "नमस्ते भारत।दिल्ली दिल्ली आप\n")
        #expect(harness.controller.hindiBuffer.isEmpty)
    }

    @Test func inScriptHarnessInsertsDirectDevanagariShiftAndMatras() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try makeHarness(lexicon: lexicon, layout: .devanagariInScript)

        harness.tap(.character("क"))
        harness.tap(.character("ा"))
        #expect(harness.text == "का")
        #expect(harness.controller.hindiBuffer.isEmpty)

        let view = harness.controller.keyboardView
        harness.controller.keyboardView(view, didTrigger: .shift)
        harness.tap(.character("क"))
        #expect(harness.text == "काख")
        harness.tap(.character("।"))
        harness.tap(.space)
        #expect(harness.text == "काख। ")
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func qwertyPhoneticSwipesDecodeHindiWords() throws {
        let lexicon = try Self.makeLexicon()
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.language = .hi
        view.letterLayout = .qwerty
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: .qwerty) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let keys = view.swipeKeys()

        for (hinglish, expected) in [
            ("namaste", "नमस्ते"), ("bharat", "भारत"), ("hindi", "हिंदी"), ("dhanyavad", "धन्यवाद"),
        ] {
            let points = try idealSwipePoints(for: hinglish, in: view)
            let path = SwipePath(points: points, width: 1, height: 1)
            let top = engine.decode(path, keys: keys, context: []).first
            #expect(top == expected, "Expected \(expected) for swipe '\(hinglish)', got \(top ?? "nil")")
        }
    }

    @Test func hindiPackRoundTripsWithCompactNGramModelAndDandaContext() throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "pack-hi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "भारत", count: 500, explicitKey: "bharat"),
            .init(spelling: "में", count: 400, explicitKey: "men"),
            .init(spelling: "हिंदी", count: 300, explicitKey: "hindi"),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        let firstID = try #require(lexicon.entryIndex(ofLowercased: "भारत"))
        let secondID = try #require(lexicon.entryIndex(ofLowercased: "में"))
        let ngramData = LanguagePackPipelineTests.makeTinyCNG3v4(
            lexicon: lexicon,
            bigram: .init(from: firstID, to: secondID, logProb: -0.2)
        )
        try LanguagePackStore.installPack(
            for: .hi, lexiconData: lexData, ngramData: ngramData, container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .hi, container: container))
        let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
        let ngramURL = try #require(resources.ngramURL)
        let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))
        let scores = ngram.logProbabilities(of: ["में", "हिंदी"], after: ["भारत"])
        #expect(scores.count == 2)
        #expect(scores[0] > scores[1])
        #expect(ngram.predictions(after: ["भारत"], limit: 1) == ["में"])

        #expect(SwipeContext.words(before: "भारत में हिंदी। नमस्ते भारत") == ["नमस्ते", "भारत"])
        #expect(PunctuationSpacing.endsSentence("नमस्ते।"))

        // Romanized LDNOOBW keys demote matching Devanagari candidates via devanagariToKey.
        let demoteLexData = try LexiconBuilder.build([
            .init(spelling: "नमस्ते", count: 500, explicitKey: "namaste"),
            .init(spelling: "नमन", count: 100, explicitKey: "namaste"),
        ])
        let demoteLex = try #require(Lexicon(data: demoteLexData))
        let demotedPair = DevanagariComposer.candidates(
            forLatin: "namaste", lexicons: [demoteLex], deprioritized: ["namaste"]
        )
        #expect(demotedPair == ["नमन", "नमस्ते", "namaste"])

        // Hinglish normalization maps "mein" -> "men" ("में") and "nahi" -> "nahin" ("नहीं").
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "mein").contains("men"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "nahi").contains("nahin"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "mai").contains("main"))
    }

    private func idealSwipePoints(for word: String, in view: KeyboardView) throws -> [SwipePoint] {
        let centres = try word.map { letter -> CGPoint in
            let cap = try #require(view.keyViews.joined().first {
                if case let .character(label) = $0.spec.action { return label == String(letter) }
                return false
            })
            return CGPoint(x: cap.center.x / view.bounds.width, y: cap.center.y / view.bounds.height)
        }
        var points: [SwipePoint] = []
        var time = 0.0
        for (idx, start) in centres.dropLast().enumerated() {
            let end = centres[idx + 1]
            for step in 0 ..< 8 {
                let tau = Double(step) / 8
                let frac = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * frac,
                    y: start.y + (end.y - start.y) * frac,
                    time: time
                ))
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        return points
    }
}
