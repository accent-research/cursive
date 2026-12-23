@testable import CursiveKeyboardKit
import Testing

struct PunctuationSpacingTests {
    @Test func straightQuotesAlternateWithinAParagraph() {
        #expect(PunctuationSpacing.role(of: "\"", after: "the name") == .opening)
        #expect(PunctuationSpacing.role(of: "\"", after: "the name \"cursive") == .closing)
        #expect(PunctuationSpacing.role(of: "\"", after: "\"a\" and") == .opening)
        // A new paragraph starts over.
        #expect(PunctuationSpacing.role(of: "\"", after: "he said \"hi\nthen") == .opening)
    }

    @Test func bracketsAndCurlyQuotes() {
        #expect(PunctuationSpacing.role(of: "(", after: "word") == .opening)
        #expect(PunctuationSpacing.role(of: ")", after: "(word") == .closing)
        #expect(PunctuationSpacing.role(of: "“", after: "") == .opening)
        #expect(PunctuationSpacing.role(of: "”", after: "“word") == .closing)
        #expect(PunctuationSpacing.role(of: "'", after: "name") == .other)
        #expect(PunctuationSpacing.role(of: ",", after: "name") == .other)
    }

    @Test func swipedWordsGetASpaceAfterWordsAndClosingPunctuation() {
        for text in ["name", "name,", "end.", "really?", "list:", "\"cursive\"", "(aside)", "4"] {
            #expect(PunctuationSpacing.needsSpaceBeforeWord(after: text), "\(text)")
        }
        for text in ["", "name ", "the name \"", "(", "“", "it's-", "name'"] {
            #expect(!PunctuationSpacing.needsSpaceBeforeWord(after: text), "\(text)")
        }
    }

    @Test func curlyQuotesCountForOpeningAndClosing() {
        #expect(PunctuationSpacing.role(of: "\"", after: "the name “cursive") == .closing)
        #expect(PunctuationSpacing.needsSpaceBeforeWord(after: "the name “cursive”"))
        #expect(!PunctuationSpacing.needsSpaceBeforeWord(after: "the name “"))
    }

    @Test func sentenceEndsBeforeClosingQuotes() {
        for text in ["really?", "done.", "wow!", "\"done.\"", "(really?)", "“yes!”"] {
            #expect(PunctuationSpacing.endsSentence(text), "\(text)")
        }
        for text in ["name", "name,", "list:", "\"name\"", ""] {
            #expect(!PunctuationSpacing.endsSentence(text), "\(text)")
        }
    }

    @Test func smartPunctuation() {
        func smart(_ char: String, _ text: String) -> String? {
            PunctuationSpacing.smartReplacement(for: char, after: text, dashes: true, quotes: true)
                .map { String(text.dropLast($0.deleteCount)) + $0.insert }
        }
        #expect(smart("-", "a-") == "a—")
        #expect(smart("-", "a") == nil)
        #expect(smart("-", "a--") == nil)
        #expect(smart(".", "wait..") == "wait…")
        #expect(smart(".", "wait.") == nil)
        #expect(smart("\"", "the name ") == "the name “")
        #expect(smart("\"", "the name “cursive") == "the name “cursive”")
        #expect(smart("'", "don") == "don’")
        #expect(smart("'", "she said ") == "she said ‘")
        #expect(smart("'", "") == "‘")
        #expect(PunctuationSpacing.smartReplacement(for: "\"", after: "a ", dashes: true, quotes: false) == nil)
        #expect(PunctuationSpacing.smartReplacement(for: "-", after: "a-", dashes: false, quotes: true) == nil)
    }

    @Test func popupDelimitersAndStartsNewToken() {
        for char in ["«", "„", "⟨", "¡", "¿"] {
            #expect(PunctuationSpacing.role(of: char, after: "word") == .opening, "\(char)")
        }
        for char in ["»", "⟩"] {
            #expect(PunctuationSpacing.role(of: char, after: "word") == .closing, "\(char)")
        }
        for char in ["§", "№", "$", "€", "@", "#", "&", "«", "¡", "¿", "‘", "ß", "é"] {
            #expect(PunctuationSpacing.startsNewToken(char, after: "See"), "\(char)")
        }
        for char in [".", ",", "%", "°", "…", "-", "»", "⟩", "'", "’"] {
            #expect(!PunctuationSpacing.startsNewToken(char, after: "See"), "\(char)")
        }
    }
}
