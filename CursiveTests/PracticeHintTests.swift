@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The practice game's hint on the real keys (user, 2026-11-25; `PracticeHint`): the app writes
/// the current word's letters, the keyboard tints them.
@MainActor
@Suite(.serialized)
struct PracticeHintTests {
    func withHintFile(_ body: (KeyboardHarness) throws -> Void) throws {
        let saved = PracticeHint.url
        let url = FileManager.default.temporaryDirectory.appending(path: "practice-hint-\(UUID().uuidString).json")
        PracticeHint.url = url
        defer {
            try? FileManager.default.removeItem(at: url)
            PracticeHint.url = saved
        }
        try body(KeyboardHarness())
    }

    @Test func theWordsKeysAreTintedAndTheStartKeySolid() throws {
        try withHintFile { keyboard in
            PracticeHint.write(PracticeHint(keys: "aht", start: "t"))
            keyboard.controller.checkPracticeHint()
            #expect(keyboard.controller.keyboardView.practiceMarks == ["t": .start, "h": .word, "a": .word])
            PracticeHint.write(PracticeHint(keys: "aht", start: nil))
            keyboard.controller.practiceHintDate = nil // a write within the file date's resolution
            keyboard.controller.checkPracticeHint()
            #expect(keyboard.controller.keyboardView.practiceMarks == ["t": .word, "h": .word, "a": .word])
            PracticeHint.write(nil)
            keyboard.controller.checkPracticeHint()
            #expect(keyboard.controller.keyboardView.practiceMarks.isEmpty, "removed when the round ends")
        }
    }

    @Test func aHintTheAppLeftBehindGoesStale() throws {
        try withHintFile { keyboard in
            PracticeHint.write(PracticeHint(keys: "of", start: "o", written: Date().addingTimeInterval(-400)))
            keyboard.controller.checkPracticeHint()
            #expect(keyboard.controller.keyboardView.practiceMarks.isEmpty)
        }
    }

    @Test func theTintStaysAcrossLayers() throws {
        try withHintFile { keyboard in
            PracticeHint.write(PracticeHint(keys: "of", start: "o"))
            keyboard.controller.checkPracticeHint()
            keyboard.controller.keyboardView.setLayer(.numbers)
            keyboard.controller.keyboardView.setLayer(.letters)
            #expect(keyboard.controller.keyboardView.practiceMarks == ["o": .start, "f": .word])
        }
    }
}
