import CoreML
@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Cases the user reported that had no test of their own (audit, 2026-11-14). Each names the
/// report; the rest of the reported cases are covered where their feature is tested
/// (`docs/decisions.md` lists them).
@MainActor
struct ReportedCornerCaseTests {
    /// 2026-11-13: the swipe model gave garbage on the phone ("hello" → "hexastyle") because
    /// Core ML returned rows padded for alignment and they were read as packed.
    @Test(arguments: [MLMultiArrayDataType.float32, .float16])
    func paddedModelOutputIsReadByStrides(_ type: MLMultiArrayDataType) throws {
        let steps = 3, classes = 5, padded = 8
        let size = type == .float32 ? 4 : 2
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: steps * padded * size, alignment: 16)
        for step in 0 ..< steps {
            for cls in 0 ..< padded {
                let value: Float = cls < classes ? Float(step * 10 + cls) : -999 // padding
                if type == .float32 {
                    pointer.storeBytes(of: value, toByteOffset: (step * padded + cls) * 4, as: Float.self)
                } else {
                    pointer.storeBytes(of: Float16(value), toByteOffset: (step * padded + cls) * 2, as: Float16.self)
                }
            }
        }
        let array = try MLMultiArray(
            dataPointer: pointer, shape: [1, NSNumber(value: steps), NSNumber(value: classes)], dataType: type,
            strides: [NSNumber(value: steps * padded), NSNumber(value: padded), 1]
        ) { $0.deallocate() }
        let read = CoreMLSwipeEncoder.read(array)
        #expect(read.steps == steps && read.classes == classes)
        #expect(read.logProbs == (0 ..< steps).flatMap { step in (0 ..< classes).map { Float(step * 10 + $0) } })
    }

    /// 2026-11-14: "how do I know that the center suggestion is a real word?" A word the
    /// dictionaries don't know is shown in quotes while it's typed; a real word plainly.
    @Test func aTypedNonWordIsQuotedAndARealWordIsNot() throws {
        let keyboard = try KeyboardHarness()
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("helo")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("“helo”"))
        keyboard.type("x")
        keyboard.backspace(2)
        keyboard.type("lo")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("hello"))
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains("“hello”"))
    }

    /// 2026-11-14: "i" wasn't capitalised in Safari (search fields and many web fields turn
    /// capitalisation off but keep correction on, and Apple's keyboard still fixes "i" there).
    @Test func iIsCapitalisedInASearchFieldWithoutAutocapitalisation() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.keyboardType = .webSearch
        keyboard.field.autocapitalizationType = .none
        keyboard.type("so i ")
        #expect(keyboard.text == "so I ")
    }

    @Test func iStaysLowercaseInAddressAndCorrectionFreeFields() throws {
        let url = try KeyboardHarness()
        url.field.keyboardType = .URL
        url.type("i ")
        #expect(url.text == "i ")
        let plain = try KeyboardHarness()
        plain.field.autocorrectionType = .no
        plain.type("i ")
        #expect(plain.text == "i ")
    }

    /// 2026-11-14: "i" before punctuation is capitalised too ("so i," → "so I,").
    @Test(arguments: [",", ".", "?", "!"])
    func iBeforePunctuationIsCapitalised(_ mark: String) throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i")
        keyboard.tap(.character(mark))
        #expect(keyboard.text.hasPrefix("so I\(mark)"), "got \(keyboard.text)")
    }

    /// 2026-11-14: keeping a lowercase "i" is for that one "i": tapping "i" in the bar, or
    /// backspace right after, puts it back, and the next "i" is capitalised again.
    @Test func tappingIInTheBarKeepsThisOneLowercase() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        #expect(keyboard.text == "so I ")
        keyboard.pick("i")
        #expect(keyboard.text == "so i ")
        keyboard.type("and i ")
        #expect(keyboard.text == "so i and I ")
    }

    @Test func backspaceRightAfterKeepsThisOneLowercase() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.backspace()
        #expect(keyboard.text == "so i")
        keyboard.type(" and i ")
        #expect(keyboard.text == "so i and I ")
    }

    /// 2026-11-14: one kept lowercase "i" became a learned word that beat "I". Now one keep
    /// teaches only an ordinary use; keeping it lowercase again makes it stick, and then the
    /// keyboard stops capitalising it (user: no rule should override what the user wants).
    @Test func keepingALowercaseIAgainMakesItStick() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.pick("i")
        keyboard.type("went ")
        #expect(keyboard.uses("i") < LearnedWords.newWordThreshold)
        keyboard.type("and i ")
        #expect(keyboard.text == "so i went and I ", "one keep doesn't stick")
        keyboard.pick("i")
        keyboard.type("left ")
        #expect(keyboard.learned.keptCasings["i"] == 2)
        keyboard.type("so i ")
        #expect(keyboard.text == "so i went and i left so i ")
    }

    @Test func accidentalSpaceAndBackspaceAfterIDoesNotDisableCapitalization() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        for _ in 0 ..< 4 {
            keyboard.type("so i ")
            #expect(keyboard.text.hasSuffix("so I "))
            keyboard.tap(.backspace)
            #expect(keyboard.text.hasSuffix("so i"))
            keyboard.type("n ")
            #expect(keyboard.text.hasSuffix("so in "))
        }
        keyboard.type("now i ")
        #expect(keyboard.learned.keptCasings["i"] == nil)
        #expect(keyboard.text.hasSuffix("now I "))
    }

    @Test func backspaceUndoThenSpaceAndNextWordConfirmsKeptLowercaseI() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "so i")
        keyboard.type(" went ")
        #expect(keyboard.learned.keptCasings["i"] == 1)
    }

    @Test func keptCasingsAppearInLearnedWordsAndSelfHealFromV4Snapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "kept-casings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory.appending(path: "Learning"), withIntermediateDirectories: true
        )
        let poisoned = """
        {"version":4,"counts":{},"keptCasings":{"i":2}}
        """
        let wordsURL = directory.appending(path: "Learning/words.json")
        try Data(poisoned.utf8).write(to: wordsURL)
        let healed = LearnedWords(directory: directory)
        #expect(healed.keptCasings["i"] == nil)
        #expect(!healed.knows("i"))

        let legitimate = """
        {"version":4,"counts":{"i":2},"keptCasings":{"i":2,"monday":1}}
        """
        try Data(legitimate.utf8).write(to: wordsURL)
        let kept = LearnedWords(directory: directory)
        #expect(kept.keptCasings["i"] == 2)
        #expect(kept.keptCasings["monday"] == 1)
        let status = kept.wordsByStatus(lexicon: nil)
        #expect(status.learned.contains { $0.word == "i" && $0.count == 2 })
        #expect(status.notYetSwipeable.contains { $0.word == "monday" && $0.count == 1 })
        #expect(kept.knows("monday"))
        kept.forget("monday")
        #expect(!kept.knows("monday"))
    }

    /// User report, 2026-11-19 (Slack): "worth a rev." got no capital after it. "rev.", "gen."
    /// and "col." are ordinary words that end sentences (revision, generation, column) more
    /// often than titles, so they're off the mid-sentence list; real titles still are.
    @Test(arguments: ["It's worth a rev. ", "That's the next gen. ", "Add a col. "])
    func aSentenceEndingInRevGenOrColCapitalisesTheNext(_ text: String) throws {
        let keyboard = try KeyboardHarness(text: text)
        keyboard.field.autocapitalizationType = .sentences
        keyboard.controller.textDidChange(nil)
        #expect(keyboard.controller.keyboardView.shiftState == .once)
    }

    /// Titles take a capital after them, a name follows (user, 2026-11-20); "e.g." still doesn't.
    @Test func titlesCapitaliseTheNameAfterThem() throws {
        for (text, shift) in [("Ask Dr. ", ShiftState.once), ("fruit, e.g. ", .off)] {
            let keyboard = try KeyboardHarness(text: text)
            keyboard.field.autocapitalizationType = .sentences
            keyboard.controller.textDidChange(nil)
            #expect(keyboard.controller.keyboardView.shiftState == shift, "\(text)")
        }
    }
}
