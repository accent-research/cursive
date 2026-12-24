@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit, real-encoder swipe, and end-to-end controller tests for Simplified Chinese Pinyin
/// (`zh-Hans`) Phase 1 (`PinyinComposer`, explicit-key `CVLX` v1 lexicons, key-aware templates).
@MainActor
struct PinyinTests {
    private static func makePinyinLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "你好", count: 500_000, explicitKey: "nihao"),
            .init(spelling: "拟好", count: 1_000, explicitKey: "nihao"),
            .init(spelling: "你", count: 900_000, explicitKey: "ni"),
            .init(spelling: "好", count: 800_000, explicitKey: "hao"),
            .init(spelling: "我", count: 1_000_000, explicitKey: "wo"),
            .init(spelling: "握", count: 10_000, explicitKey: "wo"),
            .init(spelling: "喜欢", count: 400_000, explicitKey: "xihuan"),
            .init(spelling: "中国", count: 700_000, explicitKey: "zhongguo"),
            .init(spelling: "中", count: 500_000, explicitKey: "zhong"),
            .init(spelling: "国", count: 450_000, explicitKey: "guo"),
            .init(spelling: "西安", count: 200_000, explicitKey: "xian"),
            .init(spelling: "先", count: 300_000, explicitKey: "xian"),
            .init(spelling: "女", count: 250_000, explicitKey: "nv"),
            .init(spelling: "行", count: 300_000, explicitKey: "xing"),
            .init(spelling: "行", count: 150_000, explicitKey: "hang"),
            .init(spelling: "北京", count: 350_000, explicitKey: "beijing"),
        ])
        return try #require(Lexicon(data: data))
    }

    private func makeHarness(lexicon: Lexicon) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .zhHans
        settings.enabledLanguages = [.zhHans]
        settings.letterLayout = .qwerty
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .zhHans
        harness.controller.keyboardView.language = .zhHans
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func explicitKeyLexiconPreservesPolyphonicReadingsAndMetadata() throws {
        let lexicon = try Self.makePinyinLexicon()
        #expect(lexicon.script == .latin)
        #expect(lexicon.lookup("xing").first?.spelling == "行")
        #expect(lexicon.lookup("hang").first?.spelling == "行")
        #expect(lexicon.lookup("nihao").first?.spelling == "你好")
        #expect(lexicon.lookup("nv").first?.spelling == "女")

        #expect(KeyboardLanguage.zhHans.usesPinyinComposition)
        #expect(!KeyboardLanguage.zhHans.usesWordSpaces)
        #expect(KeyboardLanguage.zhHans.allowedLayouts == [.qwerty])
        #expect(KeyboardLanguage.zhHans.currencySymbol == "¥")
        #expect(KeyboardLanguage.zhHans.assetPackID == "lang-zh-hans")
        #expect(KeyboardLanguage.zhHans.numbersPunctuationRow.contains("，"))
    }

    @Test func syllableSegmentationHandlesPhrasesSeparatorsPartialsAndInitials() {
        #expect(PinyinComposer.segment("nihao") == ["ni", "hao"])
        #expect(PinyinComposer.segment("xi'an") == ["xi", "an"])
        #expect(PinyinComposer.formattedPreedit("nihao") == "ni'hao")
        #expect(PinyinComposer.segment("woxihuanzhongguo") == ["wo", "xi", "huan", "zhong", "guo"])
        #expect(PinyinComposer.segment("nv") == ["nv"])
        #expect(PinyinComposer.segment("woxih") == ["wo", "xi", "h"])
        #expect(PinyinComposer.segment("zg") == ["z", "g"])
        #expect(PinyinComposer.segment("nü") == ["nv"])
    }

    @Test func composerRanksExactSentencePrefixInitialsAndRawFallback() throws {
        let lexicon = try Self.makePinyinLexicon()

        let greeting = PinyinComposer.candidates(for: "nihao", lexicons: [lexicon])
        #expect(greeting.first == .init(text: "你好", consumedLength: 5))
        #expect(greeting.contains { $0.text == "nihao" && $0.consumedLength == 5 })

        let sentence = PinyinComposer.candidates(for: "woxihuanzhongguo", lexicons: [lexicon])
        #expect(sentence.first == .init(text: "我喜欢中国", consumedLength: 16))
        #expect(sentence.contains { $0.text == "我" && $0.consumedLength == 2 })

        let initials = PinyinComposer.candidates(for: "zg", lexicons: [lexicon])
        #expect(initials.first?.text == "中国")

        let greetingInitials = PinyinComposer.candidates(for: "nh", lexicons: [lexicon])
        #expect(greetingInitials.first?.text == "你好")

        let partial = PinyinComposer.candidates(for: "zhon", lexicons: [lexicon])
        #expect(partial.contains { $0.text == "中" || $0.text == "中国" })
    }

    @Test func realEncoderDecodesPinyinSwipesWithKeyAwareTemplate() throws {
        let lexicon = try Self.makePinyinLexicon()
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .amber)
        view.language = .zhHans
        view.letterLayout = .qwerty
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()

        for (pinyin, expected) in [("nihao", "你好"), ("zhongguo", "中国")] {
            let points = try idealSwipePoints(for: pinyin, in: view)
            let path = SwipePath(points: points, width: 393, height: 230)
            let decoded = engine.decode(path, keys: keys, context: [])
            #expect(decoded.first == expected, "\(pinyin) decoded as \(decoded.prefix(5))")
        }
    }

    @Test func endToEndPinyinTypingPrefixSelectionSpaceReturnAndBackspace() throws {
        let lexicon = try Self.makePinyinLexicon()
        let harness = try makeHarness(lexicon: lexicon)

        harness.type("nihao")
        #expect(harness.text == "nihao")
        #expect(harness.controller.pinyinBuffer == "nihao")
        #expect(harness.controller.suggestionBar.shownTitles.first == "你好")
        harness.tap(.space)
        #expect(harness.text == "你好")
        #expect(harness.controller.pinyinBuffer.isEmpty)

        harness.type("woxihuan")
        harness.pick("我")
        #expect(harness.text == "你好我xihuan")
        #expect(harness.controller.pinyinBuffer == "xihuan")
        #expect(harness.controller.suggestionBar.shownTitles.first == "喜欢")
        harness.tap(.space)
        #expect(harness.text == "你好我喜欢")

        harness.type("hello")
        harness.tap(.returnKey)
        #expect(harness.text == "你好我喜欢hello")
        #expect(harness.controller.pinyinBuffer.isEmpty)

        harness.type("niha")
        harness.tap(.backspace)
        #expect(harness.controller.pinyinBuffer == "nih")
        #expect(harness.text.hasSuffix("nih"))
    }

    @Test func swipesPunctuationAndEndSessionRespectNoSpaceChineseRules() throws {
        let lexicon = try Self.makePinyinLexicon()
        let harness = try makeHarness(lexicon: lexicon)
        let wordPath = SwipePath(points: [], width: 1, height: 1)

        harness.controller.keyboardView(harness.controller.keyboardView, didSwipe: wordPath, candidates: ["你好"])
        harness.controller.textDidChange(nil)
        harness.controller.keyboardView(harness.controller.keyboardView, didSwipe: wordPath, candidates: ["中国"])
        harness.controller.textDidChange(nil)
        #expect(harness.text == "你好中国")

        harness.type("wo")
        harness.tap(.character("，"))
        #expect(harness.text == "你好中国我，")
        #expect(harness.controller.pinyinBuffer.isEmpty)

        harness.type("ni")
        #expect(!harness.controller.pinyinBuffer.isEmpty)
        harness.controller.endSession()
        #expect(harness.controller.pinyinBuffer.isEmpty)
    }

    @Test func cjkSwipeContextExtractsTrailingTokens() {
        #expect(SwipeContext.words(before: "你好世界今天") == ["今天", "今", "天"])
        #expect(SwipeContext.words(before: "你好") == ["你好"])
        #expect(SwipeContext.words(before: "hello world") == ["hello", "world"])
    }

    @Test func privateModeComposesWithoutLearningAndDeprioritizesOffensiveWords() throws {
        let lexicon = try Self.makePinyinLexicon()
        let demoted = PinyinComposer.candidates(
            for: "nihao",
            lexicons: [lexicon],
            deprioritized: ["你好"]
        )
        #expect(demoted.first?.text == "拟好")
        #expect(demoted.last?.text == "nihao")
        #expect(demoted.contains { $0.text == "你好" })

        let harness = try makeHarness(lexicon: lexicon)
        harness.controller.isPrivateMode = true
        harness.type("nihao")
        #expect(harness.controller.pinyinBuffer == "nihao")
        harness.tap(.space)
        #expect(harness.text == "你好")
        #expect(harness.controller.pinyinBuffer.isEmpty)
        #expect(harness.controller.learnedWords.count(of: "你好") == 0)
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
