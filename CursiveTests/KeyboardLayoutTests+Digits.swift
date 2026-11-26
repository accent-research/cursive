@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The number pad for number and decimal fields (user, 2026-11-26).
extension KeyboardLayoutTests {
    @Test func numberPadHasDigitsAndASideColumn() {
        let rows = KeyboardLayout.rows(for: .digits, showGlobe: false)
        #expect(rows.count == 4)
        #expect(rows.map { $0.reduce(0) { $0 + $1.width } } == [10, 10, 10, 10])
        #expect(rows.map(\.last?.action) == [.backspace, .space, .switchLayer(.letters), .returnKey])
        #expect(rows[0].prefix(3).map(\.action) == ["1", "2", "3"].map { .character($0) })
        #expect(rows[3].first?.action == .character("0"))
    }

    @Test func decimalPadAddsTheSeparatorAndGlobe() {
        let rows = KeyboardLayout.rows(for: .digits, showGlobe: true, decimal: ",")
        #expect(rows[3].map(\.action) == [.nextKeyboard, .character(","), .character("0"), .returnKey])
        #expect(rows[3].reduce(0) { $0 + $1.width } == 10)
    }

    @Test func leftHandPutsTheColumnOnTheLeft() {
        let rows = KeyboardLayout.rows(for: .digits, showGlobe: false, mirrored: true)
        #expect(rows.map(\.first?.action) == [.backspace, .space, .switchLayer(.letters), .returnKey])
        #expect(rows[0].dropFirst().map(\.action) == ["1", "2", "3"].map { .character($0) })
    }
}
