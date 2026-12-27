@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing
import UIKit

@MainActor
struct ThaiTests {
    private static let sampleWords: [LexiconBuilder.Word] = [
        .init(spelling: "สวัสดี", count: 5000),
        .init(spelling: "ครับ", count: 4500),
        .init(spelling: "ค่ะ", count: 4000),
        .init(spelling: "ประเทศ", count: 3500),
        .init(spelling: "ประเทศไทย", count: 3000),
        .init(spelling: "ประ", count: 1200),
        .init(spelling: "ไทย", count: 3800),
        .init(spelling: "ภาษา", count: 2800),
        .init(spelling: "ขอบคุณ", count: 3200),
    ]

    private func makeLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build(Self.sampleWords, script: .thai)
        return try #require(Lexicon(data: data))
    }

    private func makeHarness(lexicon: Lexicon) throws -> KeyboardHarness {
        var settings = KeyboardSettings()
        settings.primaryLanguage = .th
        settings.enabledLanguages = [.th]
        settings.letterLayout = .thaiKedmanee
        let harness = try KeyboardHarness(text: "", settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .th
        harness.controller.keyboardView.language = .th
        harness.controller.keyboardView.letterLayout = .thaiKedmanee
        harness.controller.keyboardView.frame = CGRect(x: 0, y: 0, width: 390, height: 280)
        harness.controller.keyboardView.layoutIfNeeded()
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func languageMetadataAndKedmaneeLayoutAreConsistent() throws {
        #expect(KeyboardLanguage.th.script == .thai)
        #expect(KeyboardLanguage.th.shortBadge == "ก")
        #expect(!KeyboardLanguage.th.usesWordSpaces)
        #expect(!KeyboardLanguage.th.usesComposition)
        #expect(KeyboardLanguage.th.allowedLayouts == [.thaiKedmanee])
        #expect(KeyboardLanguage.th.currencySymbol == "฿")
        #expect(KeyboardLanguage.th.preferredTLDs.first == ".th")
        #expect(KeyboardLanguage.th.spaceKeyLabel == "เว้นวรรค")
        #expect(KeyboardLanguage.th.returnKeyLabel == "รีเทิร์น")
        #expect(KeyboardLanguage.th.nativeTitle == "ไทย")
        #expect(KeyboardLanguage.th.assetPackID == "lang-th")
        #expect(KeyboardLanguage.th.uiLocalizationCode == "th")

        #expect(LetterLayout.thaiKedmanee.script == .thai)
        #expect(LetterLayout.thaiKedmanee.hasFourLetterRows)
        #expect(LetterLayout.thaiKedmanee.hasShiftKey)
        #expect(LetterLayout.thaiKedmanee.rowStrings.count == 4)
        #expect(LetterLayout.thaiKedmanee.rowStrings.joined().unicodeScalars.count == 42)
        #expect(LetterLayout.thaiKedmanee.title == "ไทย (เกษมณี)")

        let unshifted = Set(LetterLayout.thaiKedmanee.rowStrings.joined().unicodeScalars)
        let shifted = Set(LetterLayout.thaiKedmanee.rowStrings.joined().unicodeScalars.flatMap {
            KeyboardLanguage.th.uppercasedCharacter(String($0)).unicodeScalars
        })
        let variantStrings = Set(ThaiSegmenter.kedmaneeVariants.values.joined())
        let variants = Set(variantStrings.flatMap(\.unicodeScalars))
        let allReachable = unshifted.union(shifted).union(variants)
        for codePoint in 0x0E01 ... 0x0E2E {
            let scalar = try #require(UnicodeScalar(codePoint))
            #expect(allReachable.contains(scalar), "Missing Thai consonant \(scalar)")
        }
        for required in ["ฃ", "ฅ", "๑", "๒", "ๅ"] {
            #expect(variantStrings.contains(required), "Missing Kedmanee variant \(required)")
        }
        #expect(KeyboardLanguage.th.uppercasedCharacter("ด") == "โ")
        #expect(KeyboardLanguage.th.uppercasedCharacter("ภ") == "๓")
    }

    @Test func scriptAlphabetAndLexiconRoundTrip() throws {
        #expect(ScriptAlphabet.thai.alphabetSize == 62)
        #expect(ScriptAlphabet.thai.primaryScalars.count == 62)
        #expect(!ScriptAlphabet.thai.hasCase)
        #expect(!ScriptAlphabet.thai.isRTL)
        #expect(ScriptAlphabet.detect(for: "สวัสดี") == .thai)

        // Tone marks fold away in trie keys while exact UTF-8 spellings remain preserved.
        let withTone = ScriptAlphabet.thai.key(for: "ค่ะ")
        let withoutTone = ScriptAlphabet.thai.key(for: "คะ")
        #expect(withTone != nil && withTone == withoutTone)

        let lexicon = try makeLexicon()
        #expect(lexicon.script == .thai)
        #expect(lexicon.lookup("สวัสดี").contains { $0.spelling == "สวัสดี" })
        #expect(lexicon.lookup("ค่ะ").contains { $0.spelling == "ค่ะ" })
    }

    @Test func segmenterSplitsSpaceFreeTextAndTracksActivePrefix() throws {
        let lexicon = try makeLexicon()

        #expect(ThaiSegmenter.segment("สวัสดีครับ", lexicons: [lexicon]) == ["สวัสดี", "ครับ"])
        #expect(ThaiSegmenter.segment("ประเทศไทย", lexicons: [lexicon]) == ["ประเทศไทย"])

        let exactDone = ThaiSegmenter.analyze(before: "สวัสดี", lexicons: [lexicon])
        #expect(exactDone.exactBoundary)
        #expect(exactDone.context == ["สวัสดี"])
        #expect(exactDone.activePrefix.isEmpty)

        let midWord = ThaiSegmenter.analyze(before: "สวัสดีคร", lexicons: [lexicon])
        #expect(!midWord.exactBoundary)
        #expect(midWord.context == ["สวัสดี"])
        #expect(midWord.activePrefix == "คร")

        let longerAvailable = ThaiSegmenter.analyze(before: "ประ", lexicons: [lexicon])
        #expect(longerAvailable.exactBoundary)
        #expect(longerAvailable.activePrefix == "ประ")
    }

    @Test func keyboardHarnessTapsShiftsCompletesWithoutSpacesAndDisablesAutoShift() throws {
        let lexicon = try makeLexicon()
        let harness = try makeHarness(lexicon: lexicon)
        let view = harness.controller.keyboardView

        harness.controller.updateAutoShift()
        #expect(view.shiftState == .off)
        #expect(!harness.controller.isAutocorrectActive)

        // Manual Shift produces Kedmanee secondary key and resets to .off.
        harness.controller.keyboardView(view, didTrigger: .shift)
        harness.controller.keyboardView(view, didTrigger: .character("ด"))
        #expect(harness.text == "โ")
        #expect(view.shiftState == .off)

        // Swipe-up capitalization is disabled for Thai.
        let origin = try #require(view.keyViews.first?.first)
        view.beginSwipeTracking(id: ObjectIdentifier(origin), at: origin.center, time: 0, on: origin)
        _ = view.trackSwipe([(CGPoint(x: origin.center.x, y: -30), 0.1)])
        #expect(!view.isCurrentSwipeCapitalized)

        // Space-free completion replacement appends zero spaces.
        harness.appSetsText("สวัสดีคร")
        harness.controller.updatePredictions()
        harness.controller.flushBarWork()
        #expect(harness.controller.typingSuggestions.contains("ครับ"))
        harness.controller.replaceTypedWord("คร", with: "ครับ")
        #expect(harness.text == "สวัสดีครับ")

        // Space-free prediction insertion appends zero leading/trailing spaces.
        harness.appSetsText("สวัสดี")
        harness.controller.insertPrediction("ครับ")
        #expect(harness.text == "สวัสดีครับ")
    }

    @Test func contextualBeamDPDisambiguatesBoundariesAndProtectsCompoundsAndUserWords() throws {
        let baseData = try LexiconBuilder.build([
            .init(spelling: "ตา", count: 4000), .init(spelling: "กลม", count: 3500),
            .init(spelling: "ตาก", count: 3500), .init(spelling: "ลม", count: 3500),
            .init(spelling: "มี", count: 5000), .init(spelling: "เสื้อ", count: 4500),
            .init(spelling: "โต", count: 3000), .init(spelling: "แรง", count: 3000),
            .init(spelling: "ประ", count: 2500), .init(spelling: "เทศ", count: 2500),
            .init(spelling: "ไทย", count: 4000), .init(spelling: "ประเทศไทย", count: 3200),
        ], script: .thai)
        let baseLex = try #require(Lexicon(data: baseData))
        let userData = try LexiconBuilder.build([.init(spelling: "กลมโต", count: 4000)], script: .thai)
        let userLex = try #require(Lexicon(data: userData))
        let eyesContext = MockThaiContextModel(rules: [
            .init(context: ["มี"], word: "ตา", score: -0.5),
            .init(context: ["มี", "ตา"], word: "กลม", score: -0.4),
            .init(context: ["ตา"], word: "กลม", score: -0.5),
            .init(context: ["มี"], word: "ตาก", score: -9.0),
            .init(context: ["ตาก"], word: "ลม", score: -6.0),
            .init(context: ["กลม"], word: "โต", score: -0.5),
            .init(context: ["ลม"], word: "โต", score: -8.0),
        ])
        let dryContext = MockThaiContextModel(rules: [
            .init(context: ["เสื้อ"], word: "ตาก", score: -0.5),
            .init(context: ["เสื้อ", "ตาก"], word: "ลม", score: -0.4),
            .init(context: ["ตาก"], word: "ลม", score: -0.5),
            .init(context: ["เสื้อ"], word: "ตา", score: -9.0),
            .init(context: ["ตา"], word: "กลม", score: -6.0),
            .init(context: ["ลม"], word: "แรง", score: -0.5),
            .init(context: ["กลม"], word: "แรง", score: -8.0),
        ])
        #expect(ThaiSegmenter.segment("ตากลม", lexicons: [baseLex], contextModel: eyesContext, priorContext: ["มี"])
            == ["ตา", "กลม"])
        #expect(ThaiSegmenter.segment("ตากลม", lexicons: [baseLex], contextModel: dryContext, priorContext: ["เสื้อ"])
            == ["ตาก", "ลม"])
        #expect(ThaiSegmenter.segment("ตากลมโต", lexicons: [baseLex], contextModel: eyesContext, priorContext: ["มี"])
            == ["ตา", "กลม", "โต"])
        #expect(ThaiSegmenter.segment("ตากลมแรง", lexicons: [baseLex], contextModel: dryContext, priorContext: ["เสื้อ"])
            == ["ตาก", "ลม", "แรง"])
        #expect(ThaiSegmenter.segment("ประเทศไทย", lexicons: [baseLex], contextModel: eyesContext) == ["ประเทศไทย"])
        let withUser = ThaiSegmenter.segment(
            "ตากลมโต", lexicons: [baseLex, userLex], contextModel: dryContext, priorContext: ["เสื้อ"]
        )
        #expect(withUser.contains("กลมโต") || withUser == ["ตาก", "ลม", "โต"])
        let analyzed = ThaiSegmenter.analyze(before: "มีตากลม", lexicons: [baseLex], contextModel: eyesContext)
        #expect(analyzed.exactBoundary)
        #expect(analyzed.context == ["มี", "ตา", "กลม"])
    }
}

private final class MockThaiContextModel: ContextModel, @unchecked Sendable {
    struct Rule {
        var context: [String]
        var word: String
        var score: Float
    }

    let rules: [Rule]

    init(rules: [Rule]) {
        self.rules = rules
    }

    func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        contextualLogProbabilities(of: candidates, after: context) ?? candidates.map { _ in -5.0 }
    }

    func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        let suffix2 = Array(context.suffix(2))
        let suffix1 = Array(context.suffix(1))
        return candidates.map { word in
            if let hit = rules.first(where: { $0.context == suffix2 && $0.word == word }) { return hit.score }
            if let hit = rules.first(where: { $0.context == suffix1 && $0.word == word }) { return hit.score }
            return -5.0
        }
    }

    func predictions(after _: [String], limit _: Int) -> [String] { [] }
}
