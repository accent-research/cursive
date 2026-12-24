@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit, real-encoder swipe, and end-to-end controller tests for Traditional Chinese (`zh-Hant`)
/// Pinyin-to-Traditional and 4-row Taiwan Zhuyin (Bopomofo) composition.
@MainActor
struct TraditionalChineseTests {
    private static func makeLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "你好", count: 500_000, explicitKey: "nihao"),
            .init(spelling: "擬好", count: 1_000, explicitKey: "nihao"),
            .init(spelling: "你", count: 900_000, explicitKey: "ni"),
            .init(spelling: "好", count: 800_000, explicitKey: "hao"),
            .init(spelling: "台灣", count: 700_000, explicitKey: "taiwan"),
            .init(spelling: "台", count: 400_000, explicitKey: "tai"),
            .init(spelling: "灣", count: 250_000, explicitKey: "wan"),
            .init(spelling: "台北", count: 500_000, explicitKey: "taibei"),
            .init(spelling: "中國", count: 650_000, explicitKey: "zhongguo"),
            .init(spelling: "香港", count: 550_000, explicitKey: "xianggang"),
            .init(spelling: "女", count: 250_000, explicitKey: "nv"),
            .init(spelling: "行", count: 300_000, explicitKey: "xing"),
            .init(spelling: "行", count: 150_000, explicitKey: "hang"),
            .init(spelling: "軟體", count: 200_000, explicitKey: "ruanti"),
        ])
        return try #require(Lexicon(data: data))
    }

    private func makeHarness(lexicon: Lexicon, layout: LetterLayout) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .zhHant
        settings.enabledLanguages = [.zhHant]
        settings.letterLayout = layout
        settings.setLayout(layout, for: .zhHant)
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .zhHant
        harness.controller.keyboardView.language = .zhHant
        harness.controller.keyboardView.letterLayout = layout
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func metadataAndZhuyinLayoutGeometryMatchSpecification() {
        #expect(KeyboardLanguage.zhHant.usesPinyinComposition)
        #expect(!KeyboardLanguage.zhHant.usesWordSpaces)
        #expect(KeyboardLanguage.zhHant.allowedLayouts == [.qwerty, .zhuyin])
        #expect(KeyboardLanguage.zhHant.currencySymbol == "$")
        #expect(KeyboardLanguage.zhHant.assetPackID == "lang-zh-hant")
        #expect(KeyboardLanguage.zhHant.doubleQuotes == ("「", "」"))
        #expect(KeyboardLanguage.zhHant.singleQuotes == ("『", "』"))
        #expect(KeyboardLanguage.zhHant.preferredTLDs.contains(".tw"))
        #expect(KeyboardLanguage.zhHant.numbersPunctuationRow.contains("，"))
        #expect(LetterLayout.zhuyin.hasFourLetterRows)
        #expect(!LetterLayout.zhuyin.hasShiftKey)
        #expect(LetterLayout.zhuyin.rowStrings.count == 4)
        #expect(LetterLayout.zhuyin.rowStrings.joined().count == 41)
    }

    @Test func zhuyinConverterMapsSyllablesOrthographyAndRawOffsets() {
        let taiwan = ZhuyinConverter.convert("ㄊㄞˊㄨㄢ")
        #expect(taiwan.pinyin == "tai'wan")
        #expect(taiwan.rawConsumed(forPinyinConsumed: 3) == 3)
        #expect(taiwan.rawConsumed(forPinyinConsumed: taiwan.pinyin.count) == 5)

        #expect(ZhuyinConverter.convert("ㄋㄧˇㄏㄠˇ").pinyin == "ni'hao")
        #expect(ZhuyinConverter.convert("ㄓㄨㄥㄍㄨㄛˊ").pinyin == "zhong'guo")
        #expect(ZhuyinConverter.convert("ㄒㄧㄢ").pinyin == "xian")
        #expect(ZhuyinConverter.convert("ㄐㄩㄢ").pinyin == "juan")
        #expect(ZhuyinConverter.convert("ㄋㄩˇ").pinyin == "nv")
        #expect(ZhuyinConverter.convert("ㄌㄩㄝˋ").pinyin == "lve")
        #expect(ZhuyinConverter.convert("ㄧㄥ").pinyin == "ying")
        #expect(ZhuyinConverter.convert("ㄨㄛˇ").pinyin == "wo")
        #expect(ZhuyinConverter.convert("ㄩㄝˋ").pinyin == "yue")
        #expect(ZhuyinConverter.convert("ㄓ").pinyin == "zhi")
        #expect(ZhuyinConverter.convert("ㄅ").pinyin == "b")
    }

    @Test func zhuyinCandidatesSupportPrefixSelectionAndDemotion() throws {
        let lexicon = try Self.makeLexicon()
        let candidates = PinyinComposer.candidates(forZhuyin: "ㄊㄞˊㄨㄢ", lexicons: [lexicon])
        #expect(candidates.first?.text == "台灣")
        #expect(candidates.first?.consumedLength == 5)
        let prefix = try #require(candidates.first { $0.text == "台" })
        #expect(prefix.consumedLength == 3)

        let demoted = PinyinComposer.candidates(
            forZhuyin: "ㄋㄧˇㄏㄠˇ",
            lexicons: [lexicon],
            deprioritized: ["你好"]
        )
        #expect(demoted.first?.text == "擬好")
        #expect(demoted.last?.text == "ㄋㄧˇㄏㄠˇ")
    }

    @Test func zhuyinHarnessComposesPrefixSpaceReturnAndBackspace() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try makeHarness(lexicon: lexicon, layout: .zhuyin)
        harness.controller.isPrivateMode = true

        for char in "ㄊㄞˊㄨㄢ" {
            harness.tap(.character(String(char)))
        }
        #expect(harness.controller.pinyinBuffer == "ㄊㄞˊㄨㄢ")
        #expect(harness.controller.selectPinyinCandidate("台"))
        #expect(harness.controller.pinyinBuffer == "ㄨㄢ")
        #expect(harness.text == "台ㄨㄢ")
        harness.tap(.space)
        #expect(harness.text == "台灣")
        #expect(harness.controller.pinyinBuffer.isEmpty)
        #expect(harness.controller.learnedWords.count(of: "台灣") == 0)

        for char in "ㄋㄧˇ" {
            harness.tap(.character(String(char)))
        }
        harness.tap(.backspace)
        #expect(harness.controller.pinyinBuffer == "ㄋㄧ")
        harness.tap(.returnKey)
        #expect(harness.controller.pinyinBuffer.isEmpty)
        #expect(harness.text == "台灣ㄋㄧ")
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func qwertyPinyinSwipesDecodeTraditionalChineseWords() throws {
        let lexicon = try Self.makeLexicon()
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.language = .zhHant
        view.letterLayout = .qwerty
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: .qwerty) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let keys = view.swipeKeys()

        for (pinyin, expected) in [("taiwan", "台灣"), ("nihao", "你好")] {
            let points = try idealSwipePoints(for: pinyin, in: view)
            let path = SwipePath(points: points, width: 1, height: 1)
            let top = engine.decode(path, keys: keys, context: []).first
            #expect(top == expected, "Expected \(expected) for swipe '\(pinyin)', got \(top ?? "nil")")
        }
    }

    @Test func traditionalChinesePackRoundTripsWithCompactNGramModel() throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "pack-zh-hant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "台灣", count: 500, explicitKey: "taiwan"),
            .init(spelling: "台北", count: 350, explicitKey: "taibei"),
            .init(spelling: "香港", count: 250, explicitKey: "xianggang"),
            .init(spelling: "行", count: 400, explicitKey: "xing"),
            .init(spelling: "行", count: 100, explicitKey: "hang"),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        let twID = try #require(lexicon.entryIndex(ofLowercased: "台灣"))
        let tbID = try #require(lexicon.entryIndex(ofLowercased: "台北"))
        let polyID = try #require(lexicon.entryIndex(ofLowercased: "行"))
        #expect(lexicon.spelling(atEntry: polyID) == "行")

        let ngramData = LanguagePackPipelineTests.makeTinyCNG3v4(
            lexicon: lexicon,
            bigram: .init(from: twID, to: tbID, logProb: -0.2)
        )
        try LanguagePackStore.installPack(
            for: .zhHant,
            lexiconData: lexData,
            ngramData: ngramData,
            container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .zhHant, container: container))
        let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
        let ngramURL = try #require(resources.ngramURL)
        let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))
        let scores = ngram.logProbabilities(of: ["台北", "香港"], after: ["台灣"])
        #expect(scores.count == 2)
        #expect(scores[0] > scores[1])
        #expect(ngram.predictions(after: ["台灣"], limit: 1) == ["台北"])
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
                let frac = Double(step) / 8.0
                let eased = frac * frac * frac * (10 - 15 * frac + 6 * frac * frac)
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * eased,
                    y: start.y + (end.y - start.y) * eased,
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
