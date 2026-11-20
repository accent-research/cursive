@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Abbreviations in three groups (user, 2026-11-20): titles (capital next, the sentence goes
/// on), mid-sentence ones (no capital, the sentence goes on), and the rest (end a sentence).
struct AbbreviationTests {
    @Test func everyAbbreviationIsInOneGroup() {
        let table = PunctuationSpacing.abbreviations
        #expect(table["mr."] == .title && table["dr."] == .title)
        #expect(table["e.g."] == .midSentence && table["a.m."] == .midSentence)
        // Everyday words more than titles, and ones that often end a sentence: not in the table.
        for word in ["rev.", "gen.", "col.", "etc.", "jr.", "inc."] {
            #expect(table[word] == nil, "\(word)")
            #expect(PunctuationSpacing.endsSentence("it's worth a \(word)"), "\(word)")
        }
        #expect(table.keys.allSatisfy { $0 == $0.lowercased() && $0.hasSuffix(".") })
    }

    @Test func midSentenceAbbreviationsDontEndASentence() {
        for text in [
            "such as e.g.",
            "that is, i.e.",
            "ask Dr.",
            "talk to Mr.",
            "red vs.",
            "(e.g.",
            "see cf.",
            "at 5 P.M.",
            "by 9 a.m.",
        ] {
            #expect(!PunctuationSpacing.endsSentence(text), "\(text)")
        }
        for text in ["apples, pears, etc.", "Smith Jr.", "Acme Inc.", "Done.", "really?"] {
            #expect(PunctuationSpacing.endsSentence(text), "\(text)")
        }
    }

    @Test func theSentenceStartsAfterARealEndOnly() {
        #expect(SwipeContext.words(before: "We like fruit, e.g. apples and ") == [
            "We",
            "like",
            "fruit",
            "e",
            "g",
            "apples",
            "and",
        ])
        #expect(SwipeContext.words(before: "Done. Then Dr. Smith said ") == ["Then", "Dr", "Smith", "said"])
        #expect(SwipeContext.words(before: "It costs 5 etc. Now ") == ["Now"])
    }

    @Test func aWordAfterAnAbbreviationIsNotAtASentenceStart() throws {
        #expect(try #require(FinishedWord(textBeforeCursor: "Ask Dr. smith")).atSentenceStart == false)
        #expect(try #require(FinishedWord(textBeforeCursor: "Done. smith")).atSentenceStart)
    }
}

extension KeyboardBehaviorTests {
    @Test func noAutomaticCapitalAfterAMidSentenceAbbreviation() throws {
        // A title takes a capital after it: a name follows (user, 2026-11-20).
        for (text, shifted) in [
            ("fruit, e.g. ", false), ("red vs. ", false), ("by 9 a.m. ", false), ("ask Dr. ", true),
            ("talk to mrs. ", true), ("apples etc. ", true), ("done. ", true),
        ] {
            let keyboard = try KeyboardHarness()
            keyboard.field.autocapitalizationType = .sentences
            keyboard.controller.textDidChange(nil)
            keyboard.type(text)
            #expect((keyboard.controller.keyboardView.shiftState == .once) == shifted, "\(text)")
        }
    }

    @Test func aWordSwipedAfterAnAbbreviationIsNotCapitalised() throws {
        let keyboard = try KeyboardHarness(text: "fruit, ")
        keyboard.field.autocapitalizationType = .sentences
        keyboard.controller.textDidChange(nil)
        keyboard.swipe("e.g.", "eg")
        keyboard.swipe("apples")
        #expect(keyboard.text == "fruit, e.g. apples")
    }

    /// User, 2026-11-20: "Shouldn't all of the mr. Mrs. etc have capitalization after auto
    /// space since they usually have a proper noun follow?" A name the dictionary doesn't know
    /// comes out capitalised after a title, and the title still doesn't end the sentence.
    @Test func aWordSwipedAfterATitleIsCapitalised() throws {
        let keyboard = try KeyboardHarness(text: "We met ")
        keyboard.field.autocapitalizationType = .sentences
        keyboard.controller.textDidChange(nil)
        keyboard.swipe("Mr.", "Mr")
        keyboard.swipe("zorbly")
        #expect(keyboard.text == "We met Mr. Zorbly")
        #expect(SwipeContext.words(before: "We met Mr. Zorbly ") == ["We", "met", "Mr", "Zorbly"])
    }
}
