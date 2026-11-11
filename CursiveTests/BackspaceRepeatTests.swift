@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The backspace timing schedule at the settings' extremes. These check the math only; the
/// UI tests (`CursiveUITests`) measure what the real keyboard achieves.
@MainActor
struct BackspaceRepeatTests {
    private func settings(_ configure: (inout KeyboardSettings) -> Void) -> KeyboardSettings {
        var settings = KeyboardSettings()
        configure(&settings)
        return settings
    }

    @Test(arguments: [5.0, 25, 40])
    func characterIntervalMatchesRate(rate: Double) {
        let repeater = BackspaceRepeat(settings: settings { $0.keyRepeatRate = rate })
        let tick = repeater.tick(held: repeater.firstTick)
        #expect(tick.unit == .character)
        #expect(abs(tick.next - 1 / rate) < 1e-12)
    }

    @Test(arguments: [0.1, 1.0])
    func firstRepeatWaitsForDelay(delay: Double) {
        let repeater = BackspaceRepeat(settings: settings { $0.keyRepeatDelay = delay })
        #expect(repeater.firstTick == delay)
    }

    @Test(arguments: [0.2, 3.0])
    func switchesToWordsAfterWordDelay(wordDelay: Double) {
        let repeater = BackspaceRepeat(settings: settings {
            $0.keyRepeatDelay = 0.1
            $0.wordDeleteDelay = wordDelay
        })
        #expect(repeater.tick(held: 0.1 + wordDelay - 0.001).unit == .character)
        #expect(repeater.tick(held: 0.1 + wordDelay).unit == .word)
    }

    @Test func disabledNeverDeletesWords() {
        let repeater = BackspaceRepeat(settings: settings { $0.wordDeleteEnabled = false })
        #expect(repeater.tick(held: 100).unit == .character)
        #expect(repeater.expectedDeletions(holding: 10).words == 0)
    }

    @Test func wordRateRampsFromStartToCap() {
        let repeater = BackspaceRepeat(settings: settings {
            $0.keyRepeatDelay = 0.1
            $0.wordDeleteDelay = 0.2
            $0.wordDeleteStartRate = 2
            $0.wordDeleteAcceleration = 4
            $0.wordDeleteMaxRate = 10
        })
        let start = 0.1 + 0.2
        #expect(abs(repeater.tick(held: start).next - 1.0 / 2) < 1e-9)
        #expect(abs(repeater.tick(held: start + 1).next - 1.0 / 6) < 1e-9)
        #expect(abs(repeater.tick(held: start + 2).next - 1.0 / 10) < 1e-9)
        #expect(abs(repeater.tick(held: start + 60).next - 1.0 / 10) < 1e-9)
    }

    @Test func zeroAccelerationHoldsStartRate() {
        let repeater = BackspaceRepeat(settings: settings {
            $0.wordDeleteStartRate = 7
            $0.wordDeleteAcceleration = 0
        })
        #expect(abs(repeater.tick(held: 60).next - 1.0 / 7) < 1e-9)
    }

    @Test func topRateBelowStartUsesStart() {
        let repeater = BackspaceRepeat(settings: settings {
            $0.wordDeleteStartRate = 20
            $0.wordDeleteMaxRate = 1
        })
        #expect(abs(repeater.tick(held: 60).next - 1.0 / 20) < 1e-9)
    }

    @Test func fastestWordRateIsThirtyPerSecond() {
        var fastest = KeyboardSettings()
        fastest.wordDeleteStartRate = KeyboardSettings.wordDeleteStartRateSpec.range.upperBound
        fastest.wordDeleteAcceleration = KeyboardSettings.wordDeleteAccelerationSpec.range.upperBound
        fastest.wordDeleteMaxRate = KeyboardSettings.wordDeleteMaxRateSpec.range.upperBound
        let tick = BackspaceRepeat(settings: fastest).tick(held: 60)
        #expect(abs(tick.next - 1.0 / 30) < 1e-9)
    }

    @Test func expectedDeletionsForDefaults() {
        // 0.2 s delay, 25/s, words after 1.0 s of letters: a 1.0 s hold is letters only.
        let repeater = BackspaceRepeat(settings: .defaults)
        // (Durations sit between tick times so float rounding can't flip a count.)
        let short = repeater.expectedDeletions(holding: 1.01)
        #expect(short.words == 0)
        #expect(short.characters == 1 + 21) // press + ticks at 0.2, 0.24 … 1.0
        let long = repeater.expectedDeletions(holding: 3.0)
        #expect((26 ... 27).contains(long.characters)) // letters stop at 1.2 s
        #expect(long.words > 0)
    }

    @Test(arguments: [
        ("hello world", 5),
        ("hello world  ", 7),
        ("don't stop", 4),
        ("end.", 1),
        ("wait...", 3),
        ("a, b", 1),
        ("", 1),
        ("   ", 3),
        ("one", 3),
        ("café olé", 3),
    ])
    func wordDeleteLength(text: String, expected: Int) {
        #expect(BackspaceRepeat.wordDeleteLength(before: text) == expected)
    }

    @Test func wordDeleteBaseTrustsOurRecordWhenTheProxyLagsOrGoesBlank() {
        let last = BackspaceRepeat.WordDeleteRecord(
            reported: "one two three", expected: "one two ", deleted: "three"
        )
        // Up to date.
        #expect(BackspaceRepeat.wordDeleteBase(reported: "one two ", last: last) == "one two ")
        // Stale, or only partly updated.
        #expect(BackspaceRepeat.wordDeleteBase(reported: "one two three", last: last) == "one two ")
        #expect(BackspaceRepeat.wordDeleteBase(reported: "one two th", last: last) == "one two ")
        // Blank while the host catches up: still delete a word, not one character.
        #expect(BackspaceRepeat.wordDeleteBase(reported: "", last: last) == "one two ")
        // First tick.
        #expect(BackspaceRepeat.wordDeleteBase(reported: "hi", last: nil) == "hi")
    }

    /// Device bug: after one empty report, "expected" was empty, every report counted as
    /// lagging (everything starts with ""), and word delete stuck on single characters.
    @Test func anEmptyRecordDoesNotHideLaterReports() {
        let last = BackspaceRepeat.WordDeleteRecord(reported: "", expected: "", deleted: "")
        let text = "the best information about the future of"
        #expect(BackspaceRepeat.wordDeleteBase(reported: text, last: last) == text)
        #expect(BackspaceRepeat.wordDeleteLength(before: text) == 2)
    }

    /// Apps may report a shorter or longer window of text from one call to the next.
    @Test func aDifferentWindowOfTheSameTextIsFresh() {
        let last = BackspaceRepeat.WordDeleteRecord(
            reported: "future of the world", expected: "future of the ", deleted: "world"
        )
        let longer = "about the future of the world and the future of the "
        #expect(BackspaceRepeat.wordDeleteBase(reported: longer, last: last) == longer)
        // A longer window that still shows part of the deleted word is lagging.
        #expect(BackspaceRepeat.wordDeleteBase(reported: "about the future of the wor", last: last) == "future of the ")
    }
}
