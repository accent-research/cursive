@testable import CursiveKeyboardKit
import Testing

/// The word the cursor is in or touching, after a tap into earlier text.
struct WordAtCursorTests {
    @Test func atTheStartMiddleAndEndOfAWord() {
        #expect(WordAtCursor(before: "go there ", after: "tomorrow")?.word == "tomorrow")
        #expect(WordAtCursor(before: "go there ", after: "tomorrow")?.head == "")
        let middle = WordAtCursor(before: "go there tom", after: "orrow ok")
        #expect(middle?.word == "tomorrow")
        #expect(middle?.tail == "orrow")
        #expect(WordAtCursor(before: "go there", after: " tomorrow")?.word == "there")
        #expect(WordAtCursor(before: "don'", after: "t")?.word == "don't")
    }

    @Test func notBetweenWordsOrNextToDigits() {
        #expect(WordAtCursor(before: "go there ", after: " tomorrow") == nil)
        #expect(WordAtCursor(before: "", after: "") == nil)
        #expect(WordAtCursor(before: "room 12", after: "") == nil)
        #expect(WordAtCursor(before: "well-", after: "") == nil)
    }

    @Test func startsWord() {
        #expect(WordAtCursor.startsWord("tomorrow"))
        #expect(!WordAtCursor.startsWord(" tomorrow"))
        #expect(!WordAtCursor.startsWord(""))
    }
}
