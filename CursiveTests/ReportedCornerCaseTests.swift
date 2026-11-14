@testable import CursiveKeyboardKit
import CoreML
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

    /// 2026-11-14: keeping a lowercase "i" taught the keyboard the word "i", which then beat "I".
    @Test func keepingALowercaseILearnsNothing() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.pick("i")
        keyboard.type("we went home ")
        keyboard.close()
        #expect(keyboard.uses("i") == 0)
        #expect(!LearnedWords.isLearnable("i") && !LearnedWords.isLearnable("i'm"))
    }

    /// 2026-11-14: "builtin" became "built in" and "buiktin" wasn't corrected; the dictionary
    /// has "built-in". "abd" wasn't corrected to "and" (the dictionary has the acronym "ABD").
    @Test func compoundsKeepTheirHyphenAndAcronymsDontBlockCorrections() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for (typed, context, expected) in [
            ("builtin", ["a"], "built-in"), ("builtin", [], "Built-in"), ("buiktin", ["a"], "built-in"),
            ("abd", ["salt"], "and"), ("abd", ["you"], "and"),
        ] as [(String, [String], String)] {
            let out = Autocorrection.correction(
                for: context.isEmpty ? typed.capitalized : typed, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
            #expect(out == expected, "\(typed) after \(context): \(out ?? "nil")")
        }
    }
}
