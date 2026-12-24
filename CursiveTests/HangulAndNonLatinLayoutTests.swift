@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing
import UIKit

@MainActor
struct HangulAndNonLatinLayoutTests {
    @Test func all59LanguagesHaveConsistentMetadataAndLayouts() {
        #expect(KeyboardLanguage.allCases.count == 59)
        let scopes = Set(KeyboardLanguage.allLearningScopes)
        for language in KeyboardLanguage.allCases {
            #expect(!language.nativeTitle.isEmpty, "\(language) missing nativeTitle")
            #expect(!language.spaceKeyLabel.isEmpty, "\(language) missing spaceKeyLabel")
            #expect(!language.returnKeyLabel.isEmpty, "\(language) missing returnKeyLabel")
            #expect(language.currencySymbol.count == 1, "\(language) currencySymbol must be 1 Character")
            #expect(!language.allowedLayouts.isEmpty, "\(language) missing allowedLayouts")
            #expect(
                language.defaultLayout.script == language.script,
                "\(language) defaultLayout script mismatch"
            )
            #expect(scopes.contains(language.learningScopeID), "\(language) missing learning scope")
            if language == .enUS {
                #expect(language.assetPackID == nil)
            } else {
                #expect(language.assetPackID == "lang-\(language.rawValue.lowercased())")
            }
        }
    }

    @Test func hangulComposerBuildsSyllablesLiaisonAndDecomposes() {
        func type(_ jamos: String) -> String {
            var out = ""
            for jamo in jamos {
                let step = HangulComposer.compose(jamo: jamo, after: out.last)
                if step.deletePrevious { out.removeLast() }
                out += step.insert
            }
            return out
        }

        #expect(type("ㅎㅏㄴㄱㅜㄱㅇㅓ") == "한국어")
        #expect(type("ㅇㅏㄴㄴㅕㅇㅎㅏㅅㅔㅇㅛ") == "안녕하세요")
        #expect(type("ㄲㅗㅊ") == "꽃")
        #expect(type("ㄱㅘㅇㅣㄹ") == "과일")
        #expect(type("ㅎㅏㄴㅏ") == "하나")
        #expect(type("ㄷㅏㄹㄱㅏ") == "달가")
        #expect(type("ㄷㅏㄹㄱ") == "닭")
        #expect(type("ㅎㅗㅏ") == "화")

        #expect(HangulComposer.decomposeOnBackspace("닭") == "달")
        #expect(HangulComposer.decomposeOnBackspace("달") == "다")
        #expect(HangulComposer.decomposeOnBackspace("다") == "ㄷ")
        #expect(HangulComposer.decomposeOnBackspace("ㄷ") == nil)
        #expect(HangulComposer.decomposeOnBackspace("화") == "호")
        #expect(HangulComposer.decomposeOnBackspace("호") == "ㅎ")
        #expect(HangulComposer.decomposeOnBackspace("ㅎ") == nil)
        #expect(HangulComposer.decomposeOnBackspace("ㅘ") == "ㅗ")
    }

    @Test func koreanHarnessComposesShiftsAndBackspacesByJamo() throws {
        var settings = KeyboardSettings()
        settings.primaryLanguage = .ko
        settings.enabledLanguages = [.ko]
        let harness = try KeyboardHarness(text: "", settings: settings)
        harness.controller.activeLanguage = .ko
        harness.controller.keyboardView.language = .ko
        harness.controller.keyboardView.letterLayout = .korean2Beolsik
        harness.controller.updateAutoShift()

        #expect(harness.controller.keyboardView.shiftState == .off)

        harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .shift)
        harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .character("ㄱ"))
        #expect(harness.text == "ㄲ")
        #expect(harness.controller.keyboardView.shiftState == .off)

        for jamo in ["ㅗ", "ㅊ"] {
            harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .character(jamo))
        }
        #expect(harness.text == "꽃")

        harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .backspace)
        #expect(harness.text == "꼬")
        harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .backspace)
        #expect(harness.text == "ㄲ")
        harness.controller.keyboardView(harness.controller.keyboardView, didTrigger: .backspace)
        #expect(harness.text.isEmpty)
    }

    @Test func unicameralLanguagesDisableAutoShiftAndSwipeUpWhileKeepingManualShift() throws {
        for language in [KeyboardLanguage.ar, .he, .ka, .ko] {
            var settings = KeyboardSettings()
            settings.primaryLanguage = language
            settings.enabledLanguages = [language]
            let harness = try KeyboardHarness(text: "", settings: settings)
            let view = harness.controller.keyboardView
            harness.controller.activeLanguage = language
            view.language = language
            view.letterLayout = language.defaultLayout
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 260)
            view.layoutIfNeeded()
            harness.controller.updateAutoShift()
            #expect(view.shiftState == .off, "\(language) should not auto-capitalize")

            let origin = try #require(view.keyViews.first?.first)
            view.beginSwipeTracking(id: ObjectIdentifier(origin), at: origin.center, time: 0, on: origin)
            _ = view.trackSwipe([(CGPoint(x: origin.center.x, y: -30), 0.1)])
            #expect(!view.isCurrentSwipeCapitalized, "\(language) should not trigger swipe-up cap")
        }

        // Georgian 26-key keeps manual Shift for secondary letters (e.g. ტ → თ).
        let kaHarness = try KeyboardHarness(text: "")
        kaHarness.controller.activeLanguage = .ka
        kaHarness.controller.keyboardView.language = .ka
        kaHarness.controller.keyboardView.letterLayout = .georgian
        kaHarness.controller.keyboardView.shiftState = .once
        kaHarness.controller.keyboardView(kaHarness.controller.keyboardView, didTrigger: .character("ტ"))
        #expect(kaHarness.text == "თ")
        #expect(kaHarness.controller.keyboardView.shiftState == .off)

        // Truly unicameral shiftless layouts replace Shift with #+=.
        for layout in [LetterLayout.arabic, .persian, .urdu, .hebrew, .georgianFull] {
            #expect(!layout.hasShiftKey, "\(layout) should not show Shift")
            let rows = KeyboardLayout.rows(for: .letters, showGlobe: false, letters: layout)
            #expect(rows.last.map { _ in true } == true)
            let shiftRow = rows[rows.count - 2]
            #expect(shiftRow.first?.action == .switchLayer(.symbols), "\(layout) should put #+= on shift row")
        }
    }

    @Test func nonLatinPunctuationEndsSentencesAndTriggersDeferredSpace() throws {
        #expect(PunctuationSpacing.endsSentence("مرحبا؟"))
        #expect(PunctuationSpacing.endsSentence("پاکستان۔"))
        #expect(PunctuationSpacing.endsSentence("բարև։"))
        #expect(PunctuationSpacing.needsSpaceBeforeWord(after: "مرحبا،"))
        #expect(PunctuationSpacing.needsSpaceBeforeWord(after: "γεια·"))

        let arHarness = try KeyboardHarness(text: "مرحبا")
        arHarness.controller.activeLanguage = .ar
        arHarness.controller.keyboardView.language = .ar
        arHarness.controller.keyboardView.letterLayout = .arabic
        arHarness.controller.keyboardView(arHarness.controller.keyboardView, didTrigger: .character("؟"))
        #expect(arHarness.text == "مرحبا؟")
        #expect(arHarness.controller.isAfterPendingPunctuationSpace)
    }

    private struct LayoutSwipeCase {
        var layout: LetterLayout
        var target: String
        var distractors: [String]
    }

    private static let layoutSwipeCases: [LayoutSwipeCase] = [
        .init(layout: .georgian, target: "საქართველო", distractors: ["გამარჯობა", "მადლობა", "თბილისი"]),
        .init(layout: .armenian, target: "բարև", distractors: ["հայաստան", "աշխարհ", "ջուր"]),
        .init(layout: .arabic, target: "مرحبا", distractors: ["سلام", "كتاب", "بيت"]),
        .init(layout: .arabic, target: "ذهب", distractors: ["قلم", "نور", "سماء"]),
        .init(layout: .persian, target: "سلام", distractors: ["ایران", "کتاب", "دوست"]),
        .init(layout: .urdu, target: "پاکستان", distractors: ["سلام", "کتاب", "دوست"]),
        .init(layout: .ukrainianJcuken, target: "Україна", distractors: ["привіт", "світ", "дім"]),
        .init(layout: .serbianCyrillic, target: "Љубљана", distractors: ["здраво", "кућа", "град"]),
        .init(layout: .kazakhCyrillic, target: "Қазақстан", distractors: ["сәлем", "қала", "дос"]),
        .init(layout: .jcuken, target: "Қазақстан", distractors: ["сәлем", "қала", "дос"]),
    ]

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func realEncoderDecodesWordsOnShippedNonLatinKeyboardViews() throws {
        for item in Self.layoutSwipeCases {
            let script = item.layout.script
            let words = ([item.target] + item.distractors).map { LexiconBuilder.Word(spelling: $0, count: 200) }
            let lexData = try LexiconBuilder.build(words, script: script)
            let lexicon = try #require(Lexicon(data: lexData))
            let engine = try #require(TestModels.engine(lexicon: lexicon))

            let view = KeyboardView(theme: .light)
            view.showGlobe = false
            view.letterLayout = item.layout
            let height = KeyboardView.preferredHeight(isLandscape: false, layout: item.layout)
                - KeyboardView.topBarHeight
            view.frame = CGRect(x: 0, y: 0, width: 430, height: height)
            view.layoutIfNeeded()
            let keys = view.swipeKeys()

            let targetKey = try #require(LexiconFormat.key(for: item.target, script: script))
            let centres = keyCentres(for: targetKey, script: script, keys: keys)
            #expect(centres.count == targetKey.count, "\(item.layout) missing key for \(item.target)")
            let path = minimumJerkPath(
                centres: centres, width: Double(view.bounds.width), height: Double(view.bounds.height)
            )
            let decoded = engine.decode(path, keys: keys, context: [])
            #expect(decoded.first == item.target, "\(item.layout): expected \(item.target), got \(decoded)")
        }
    }

    private func keyCentres(for key: [UInt8], script: ScriptAlphabet, keys: [SwipeKey]) -> [CGPoint] {
        let georgianBases: [String: String] = [
            "ჭ": "წ", "ღ": "რ", "თ": "ტ", "შ": "ს", "ჟ": "ჯ", "ძ": "ზ", "ჩ": "ც",
        ]
        return key.compactMap { index in
            let label = String(script.primaryScalars[Int(index)])
            if let direct = keys.first(where: { $0.label == label }) {
                return direct.center
            }
            if let folded = keys.first(where: {
                LexiconFormat.key(for: $0.label, script: script) == [index]
            }) {
                return folded.center
            }
            if script == .georgian, let base = georgianBases[label] {
                return keys.first(where: { $0.label == base })?.center
            }
            return nil
        }
    }

    private func minimumJerkPath(centres: [CGPoint], width: Double, height: Double) -> SwipePath {
        var points: [SwipePoint] = []
        var time = 0.0
        for (start, end) in zip(centres, centres.dropFirst()) {
            for step in 0 ..< 8 {
                let tau = Double(step) / 8
                let blend = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * blend,
                    y: start.y + (end.y - start.y) * blend,
                    time: time
                ))
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        return SwipePath(points: points, width: width, height: height)
    }
}
