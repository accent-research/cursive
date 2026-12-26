@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Regression tests for §6.5 state-machine transitions and touch-level lifecycle cleanup.
@MainActor
struct StateMachineTransitionTests {
    private static func makeLexicon(_ words: [LexiconBuilder.Word], script: ScriptAlphabet = .latin) throws -> Lexicon {
        let data = try LexiconBuilder.build(words, script: script)
        return try #require(Lexicon(data: data))
    }

    private func makeScriptHarness(
        language: KeyboardLanguage,
        layout: LetterLayout,
        words: [LexiconBuilder.Word]
    ) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = language
        settings.enabledLanguages = [language]
        settings.letterLayout = layout
        settings.setLayout(layout, for: language)
        let script: ScriptAlphabet = language.usesComposition ? .latin : language.script
        let lexicon = try Self.makeLexicon(words, script: script)
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = language
        harness.controller.keyboardView.language = language
        harness.controller.keyboardView.letterLayout = layout
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func hindiCompositionBarSurvivesTextDidChangeAndSupportsBarPick() throws {
        let harness = try makeScriptHarness(
            language: .hi,
            layout: .qwerty,
            words: [
                .init(spelling: "नमस्ते", count: 800_000, explicitKey: "namaste"),
                .init(spelling: "दिल्ली", count: 650_000, explicitKey: "dilli"),
                .init(spelling: "दिल", count: 400_000, explicitKey: "dil"),
            ]
        )
        harness.type("dilli")
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.controller.isComposingHindi)
        #expect(harness.controller.suggestionBar.shownTitles.contains("दिल्ली"))
        harness.pick("दिल्ली")
        #expect(harness.text == "दिल्ली ")
        #expect(harness.controller.hindiBuffer.isEmpty)
    }

    @Test func cursorMoveSendAndExternalTextChangesClearPreeditState() throws {
        let chinese = try makeScriptHarness(
            language: .zhHans,
            layout: .qwerty,
            words: [.init(spelling: "你好", count: 500_000, explicitKey: "nihao")]
        )
        chinese.type("nihao")
        chinese.moveCursor(to: 0)
        #expect(chinese.controller.pinyinBuffer.isEmpty)
        chinese.tap(.space)
        #expect(chinese.text == " nihao")

        let japanese = try makeScriptHarness(
            language: .ja,
            layout: .qwerty,
            words: [.init(spelling: "日本", count: 500_000, explicitKey: "nihon")]
        )
        japanese.type("nihon")
        japanese.send()
        #expect(japanese.controller.japaneseDisplayBuffer.isEmpty)
        #expect(japanese.controller.japaneseRomajiRaw.isEmpty)

        let hindi = try makeScriptHarness(
            language: .hi,
            layout: .qwerty,
            words: [.init(spelling: "नमस्ते", count: 800_000, explicitKey: "namaste")]
        )
        hindi.type("namaste")
        hindi.appSetsText("fresh")
        #expect(hindi.controller.hindiBuffer.isEmpty)
        hindi.tap(.space)
        #expect(hindi.text == "fresh ")

        let korean = try makeScriptHarness(
            language: .ko,
            layout: .korean2Beolsik,
            words: [.init(spelling: "한글", count: 500_000)]
        )
        korean.tap(.character("ㅎ"))
        korean.tap(.character("ㅏ"))
        #expect(korean.controller.isComposingHangul)
        korean.moveCursor(to: 0)
        #expect(!korean.controller.isComposingHangul)
    }

    @Test func openingEmojiOrPanelCommitsActiveCompositionCleanly() throws {
        let chinese = try makeScriptHarness(
            language: .zhHans,
            layout: .qwerty,
            words: [.init(spelling: "你好", count: 500_000, explicitKey: "nihao")]
        )
        chinese.type("nihao")
        chinese.controller.showEmojiPicker()
        #expect(chinese.controller.pinyinBuffer.isEmpty)
        #expect(chinese.text == "你好")

        let hindi = try makeScriptHarness(
            language: .hi,
            layout: .qwerty,
            words: [.init(spelling: "नमस्ते", count: 800_000, explicitKey: "namaste")]
        )
        hindi.type("namaste")
        hindi.controller.showPanel()
        #expect(hindi.controller.hindiBuffer.isEmpty)
        #expect(hindi.text == "नमस्ते")

        let japanese = try makeScriptHarness(
            language: .ja,
            layout: .qwerty,
            words: [.init(spelling: "日本", count: 500_000, explicitKey: "nihon")]
        )
        japanese.type("nihon")
        japanese.controller.showPanel()
        #expect(japanese.controller.japaneseDisplayBuffer.isEmpty)
        #expect(japanese.text == "日本")

        let korean = try makeScriptHarness(
            language: .ko,
            layout: .korean2Beolsik,
            words: [.init(spelling: "한글", count: 500_000)]
        )
        korean.tap(.character("ㅎ"))
        korean.controller.showEmojiPicker()
        #expect(!korean.controller.isComposingHangul)
    }

    @Test func endSessionAndLanguageSwitchClearHangulAndTransientState() throws {
        let packsDir = FileManager.default.temporaryDirectory.appending(path: "sm-packs-\(UUID().uuidString)")
        let learningDir = FileManager.default.temporaryDirectory.appending(path: "sm-learn-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: packsDir)
            try? FileManager.default.removeItem(at: learningDir)
        }
        for (lang, word) in [(KeyboardLanguage.enUS, "hello"), (.frFR, "bonjour")] {
            let dir = try #require(LanguagePackStore.packDirectory(for: lang, container: packsDir))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try LexiconBuilder.build([.init(spelling: word, count: 500)])
            try data.write(to: dir.appending(path: "\(lang.rawValue).lexicon"), options: .atomic)
        }
        let harness = try makeScriptHarness(
            language: .ko,
            layout: .korean2Beolsik,
            words: [.init(spelling: "한글", count: 500)]
        )
        harness.tap(.character("ㅎ"))
        #expect(harness.controller.isComposingHangul)
        harness.controller.endSession()
        #expect(!harness.controller.isComposingHangul)

        let env = try #require(harness.controller.testEnvironment)
        env.languagePacksContainerURL = packsDir
        env.learningDirectory = learningDir
        harness.controller.viewWillAppear(false)
        harness.controller.activeLanguage = .enUS
        harness.controller.typingSession.uncorrectedWord = .init(
            word: "helo", before: "", atSentenceStart: true, context: []
        )
        harness.controller.typingSession.pendingPrevious = ("world", "hello")
        harness.controller.automaticSpaceContext = "hello "
        harness.controller.typingSession.recentSwipes = [
            try #require(SwipeSuggestions(candidates: ["hello", "help"], casing: .asIs)),
        ]
        harness.controller.applyActiveLanguage(.frFR)
        #expect(harness.controller.typingSession.uncorrectedWord == nil)
        #expect(harness.controller.typingSession.pendingPrevious == nil)
        #expect(harness.controller.typingSession.automaticSpace == nil)
        #expect(harness.controller.typingSession.recentSwipes.isEmpty)
        #expect(!harness.controller.isComposingHangul)
    }

    @Test func purgeEndedTouchesCleansOrphanedGestureStates() throws {
        let harness = try KeyboardHarness()
        let view = harness.controller.keyboardView
        let keyA = view.letterKey("a")
        let keySpace = try #require(harness.keyView(for: .space))
        let keyBackspace = try #require(harness.keyView(for: .backspace))

        let popupTouch = harness.beginTouch(at: keyA.center, time: 0)
        view.showPopup(for: keyA, character: "a", touch: ObjectIdentifier(popupTouch), fingerX: keyA.center.x)
        #expect(view.popup != nil)
        popupTouch.customPhase = .ended
        let next1 = harness.beginTouch(at: keyA.center, time: 0.2)
        #expect(view.popup == nil)
        harness.cancelTouch(next1)

        let spaceTouch = harness.beginTouch(at: keySpace.center, time: 0.3)
        harness.moveTouch(spaceTouch, to: CGPoint(x: keySpace.center.x + 40, y: keySpace.center.y), time: 0.35)
        #expect(view.spaceDrag?.isMovingCursor == true)
        spaceTouch.customPhase = .cancelled
        let next2 = harness.beginTouch(at: keyA.center, time: 0.4)
        #expect(view.spaceDrag == nil)
        #expect(!keyA.isContentDimmed)
        harness.cancelTouch(next2)

        let bsTouch = harness.beginTouch(at: keyBackspace.center, time: 0.5)
        #expect(view.backspaceHold != nil)
        bsTouch.customPhase = .ended
        let next3 = harness.beginTouch(at: keyA.center, time: 0.6)
        #expect(view.backspaceHold == nil)
        harness.cancelTouch(next3)

        let kanaHarness = try makeScriptHarness(
            language: .ja,
            layout: .japaneseKana,
            words: [.init(spelling: "あ", count: 500, explicitKey: "a")]
        )
        let kanaView = kanaHarness.controller.keyboardView
        let kanaKey = kanaView.letterKey("あ")
        let kanaTouch = kanaHarness.beginTouch(at: kanaKey.center, time: 0.7)
        #expect(kanaView.kanaFlickTracking != nil)
        kanaTouch.customPhase = .ended
        let next4 = kanaHarness.beginTouch(at: kanaKey.center, time: 0.8)
        #expect(kanaView.kanaFlickTracking?.touch == ObjectIdentifier(next4))
        kanaHarness.cancelTouch(next4)
        #expect(kanaView.kanaFlickTracking == nil)
    }

    @Test func touchPipelineExercisesStickyShiftStickyNumbersAndCancelledSwipe() throws {
        var settings = KeyboardHarness.testSettings
        settings.stickyShift = true
        settings.stickyNumbers = true
        let harness = try KeyboardHarness(settings: settings)
        let view = harness.controller.keyboardView
        view.shiftState = .off

        try harness.touchTap(.shift, time: 0.0)
        #expect(view.shiftState == .once)
        try harness.touchTap(.shift, time: 1.0)
        #expect(view.shiftState == .locked)
        try harness.touchTap(.shift, time: 2.0)
        #expect(view.shiftState == .off)

        try harness.touchTap(.switchLayer(.numbers), time: 3.0)
        #expect(view.currentLayer == .numbers)
        #expect(harness.controller.isOneShotNumbers)
        try harness.touchTap(.switchLayer(.symbols), time: 3.2)
        #expect(view.currentLayer == .symbols)
        try harness.touchTap(.character("#"), time: 3.4)
        #expect(view.currentLayer == .letters)
        #expect(harness.text == "#")

        let keyA = view.letterKey("a")
        let keyD = view.letterKey("d")
        let swipeTouch = harness.beginTouch(at: keyA.center, time: 4.0)
        harness.moveTouch(swipeTouch, to: keyD.center, time: 4.05)
        harness.cancelTouch(swipeTouch)
        #expect(view.swipeTracking == nil)
        #expect(harness.text == "#")
    }
}
