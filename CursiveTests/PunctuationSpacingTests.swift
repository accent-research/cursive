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
}
