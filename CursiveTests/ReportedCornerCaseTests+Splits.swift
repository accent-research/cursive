import CoreML
@testable import CursiveKeyboardKit
import Testing
import UIKit

// Corrections a split reading or a turned-down word used to block. Moved out of
// `ReportedCornerCaseTests+Corrections.swift` for SwiftLint's size limits (2026-11-28).

extension ReportedCornerCaseTests {
    /// 2026-11-25 (Claude app, Balanced): "tofay" became "to fay", a typo of "normal" became
    /// "not mal", and "proxess" stayed. Each word of a split got its own learned-use bonus, so
    /// a much-used "to" or "not" carried the split past "today" and "normal"; now a reading gets
    /// the bonus of its least-used word. Checked as the keyboard runs: the n-gram table alone and
    /// blended with the bundled neural model, with and without much-used short words. On a device
    /// the keyboard's own tables are used.
    @Test func aSplitIntoAMuchUsedWordDoesntBeatTheSlip() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        let base = FileManager.default.fileExists(atPath: source.path) ? source : (ContextModelTests.appex ?? source)
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        var models: [(String, any ContextModel)] = [("n-gram", ngram)]
        if let appex = ContextModelTests.appex, ContextModelTests.bundled != nil,
           let neural = NeuralContextModel(
               compiledModelURL: appex.appending(path: "CursiveContext.mlmodelc"),
               vocabularyURL: appex.appending(path: "CursiveContext-vocab.txt")
           ) {
            models.append(("blended", BlendedContextModel(
                ngram: ngram, neural: neural, weight: KeyboardViewController.neuralContextWeight
            )))
        }
        let cases: [(typed: String, expected: String)] = [
            ("tofay ", "today "), ("see you tofay ", "see you today "),
            ("What are you doing tofay? ", "What are you doing today? "),
            ("Tofay is fine. ", "Today is fine. "), ("this is notmal ", "this is normal "),
            ("that’s not notmal ", "that’s not normal "),
            ("Maybe this should be made as a proxess flow ", "Maybe this should be made as a process flow "),
        ]
        for (name, model) in models {
            for heavyUse in [false, true] {
                for item in cases {
                    var settings = KeyboardHarness.testSettings
                    settings.autocorrectEnabled = true
                    let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
                    keyboard.controller.decoderEngine = SwipeDecoderEngine(
                        encoder: encoder, lexicon: lexicon, contextModel: model
                    )
                    if heavyUse {
                        for word in ["to", "not", "a", "the", "as", "is", "this"] {
                            keyboard.learned.record(word, weight: 300)
                        }
                    }
                    keyboard.type(item.typed)
                    #expect(keyboard.text == item.expected, "\(name), much-used \(heavyUse): \(keyboard.text)")
                }
            }
        }
    }
}

extension ReportedCornerCaseTests {
    /// 2026-11-25, after the split fix: "notmal" still stayed as typed on the phone. The
    /// keyboard's own data (copied off the phone with the user's permission) had learned "mal"
    /// (3 uses) and the pair "not mal" (3) from the earlier wrong "not mal" corrections, with
    /// "not" used 142 times. Reproduced here with those counts.
    @Test func aSplitTheKeyboardMadeAndLearnedDoesntBlockTheCorrection() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: source.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: source.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.learnPhrases = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        keyboard.learned.record("not", weight: 142)
        keyboard.learned.record("normal", weight: 8)
        keyboard.learned.record("mal", weight: 3)
        for _ in 0 ..< 3 {
            keyboard.controller.learnedPhrases.record("mal", after: "not")
        }
        keyboard.controller.learnedPhrases.record("normal", after: "not")
        keyboard.controller.updatePersonalization()
        keyboard.controller.decoderEngine?.flush()
        keyboard.type("this is notmal ")
        #expect(keyboard.text == "this is normal ")
    }
}

extension ReportedCornerCaseTests {
    /// 2026-11-25: "proxess" wasn't corrected while "process" had been turned down automatically
    /// (deleted after swipes, score 2: the automatic "suggest less"). Such a word is now only
    /// less likely as a correction; one the user demoted on purpose is still never one.
    @Test func aWordTurnedDownAutomaticallyIsStillACorrection() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: source.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: source.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        func typed(_ text: String, demote: (LearnedWords) -> Void) throws -> String {
            var settings = KeyboardHarness.testSettings
            settings.autocorrectEnabled = true
            let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
            keyboard.controller.decoderEngine = SwipeDecoderEngine(
                encoder: encoder, lexicon: lexicon, contextModel: ngram
            )
            demote(keyboard.learned)
            keyboard.type(text)
            return keyboard.text
        }
        #expect(try typed("made as a proxess ") { $0.reject("process", weight: 2) } == "made as a process ")
        #expect(try typed("made as a proxess ") { $0.demote("process") } != "made as a process ")
    }
}
