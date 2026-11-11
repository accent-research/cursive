import Foundation

/// Timing for a held backspace: one character on press, then repeating characters after
/// `keyRepeatDelay`, then (if enabled) whole words once characters have repeated for
/// `wordDeleteDelay`. The word rate starts at `wordDeleteStartRate` and rises by
/// `wordDeleteAcceleration` per second up to `wordDeleteMaxRate`.
///
/// Lives in `Shared/` so the test targets can reach it; only the keyboard uses it at runtime.
public nonisolated struct BackspaceRepeat: Sendable {
    public enum Unit: Equatable {
        case character
        case word
    }

    public var settings: KeyboardSettings

    public init(settings: KeyboardSettings) {
        self.settings = settings
    }

    /// Seconds after the press until the first repeat.
    public var firstTick: TimeInterval {
        settings.keyRepeatDelay
    }

    /// What one tick deletes when the key has been held for `held` seconds, and how long
    /// until the next tick.
    public func tick(held: TimeInterval) -> (unit: Unit, next: TimeInterval) {
        let repeating = max(0, held - settings.keyRepeatDelay)
        guard settings.wordDeleteEnabled, repeating >= settings.wordDeleteDelay else {
            return (.character, 1 / settings.keyRepeatRate)
        }
        let inWordMode = repeating - settings.wordDeleteDelay
        let start = settings.wordDeleteStartRate
        let cap = max(settings.wordDeleteMaxRate, start)
        let rate = min(start + settings.wordDeleteAcceleration * inWordMode, cap)
        return (.word, 1 / rate)
    }

    /// What a hold of `duration` seconds should delete, by replaying the tick schedule:
    /// one character on press, then every tick until release. Used by tests to compare
    /// what the keyboard actually did against what the settings ask for.
    public func expectedDeletions(holding duration: TimeInterval) -> (characters: Int, words: Int) {
        var characters = 1
        var words = 0
        var time = firstTick
        while time <= duration {
            let tick = tick(held: time)
            switch tick.unit {
            case .character: characters += 1
            case .word: words += 1
            }
            time += tick.next
        }
        return (characters, words)
    }

    /// How many characters to delete to remove the word before the cursor: any trailing
    /// whitespace, then either a run of word characters or a run of punctuation.
    public static func wordDeleteLength(before text: String) -> Int {
        var remaining = Substring(text)
        var count = 0
        while let last = remaining.last, last.isWhitespace {
            remaining.removeLast()
            count += 1
        }
        guard let last = remaining.last else { return max(count, 1) }
        let matchesRun: (Character) -> Bool = if isWordCharacter(last) {
            isWordCharacter
        } else {
            { !isWordCharacter($0) && !$0.isWhitespace }
        }
        while let char = remaining.last, matchesRun(char) {
            remaining.removeLast()
            count += 1
        }
        return count
    }

    /// What the last word delete saw and did, to check the next report against.
    public struct WordDeleteRecord: Equatable, Sendable {
        /// The context the app reported.
        public var reported: String
        /// The text we measured, minus what we deleted.
        public var expected: String
        /// What we deleted.
        public var deleted: String

        public init(reported: String, expected: String, deleted: String) {
            self.reported = reported
            self.expected = expected
            self.deleted = deleted
        }
    }

    /// The text to measure the next word delete against. At high word rates the app's report
    /// of the text before the cursor can lag behind our deletes (still showing some of what
    /// we deleted), or come back empty; then our own record is right. Apps may report only
    /// the last part of the text, and how much varies between calls, so everything here
    /// compares the *ends* of the texts.
    public static func wordDeleteBase(reported: String, last: WordDeleteRecord?) -> String {
        guard let last else { return reported }
        if reported.isEmpty || reported == last.reported {
            return last.expected
        }
        // Partly caught up: ends with what should remain plus some of what we deleted.
        let tail = String(last.expected.suffix(16))
        if !tail.isEmpty, !last.deleted.isEmpty {
            for length in 1 ... last.deleted.count where reported.hasSuffix(tail + last.deleted.prefix(length)) {
                return last.expected
            }
        }
        return reported
    }

    private static func isWordCharacter(_ char: Character) -> Bool {
        char.isLetter || char.isNumber || char == "'" || char == "’"
    }
}
