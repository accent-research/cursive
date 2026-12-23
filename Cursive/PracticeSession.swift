import CursiveKeyboardKit
import Foundation

// Moved out of `LayoutPractice.swift` for SwiftLint's size limits (2026-11-28).

/// One round of a level, played against the clock (user, 2026-11-25: "a timer ... so it's not
/// just a check on being able to figure it out but also how much the layout is internalized").
/// Each word has a time limit from when it shows until it lands (the app can't see a swipe start,
/// only the word it gives); running out counts as a miss. The limit is the one for the next star
/// on this level, so it shortens as stars are earned; a round with 90 % right earns that star.
nonisolated struct PracticeSession {
    /// Seconds a word for each star; a sentence gets the same per word, plus a second.
    /// Per difficulty (Easy, Medium, Hard); Easy is generous to newcomers (user, 2026-11-25).
    static let limits: [TimeInterval] = [8, 3.5, 2.5]
    static let difficultyNames = ["Easy", "Medium", "Hard"]

    static func difficultyTitle(_ tier: Int) -> String {
        switch tier {
        case 0: String(localized: "Easy", bundle: AppStrings.bundle)
        case 1: String(localized: "Medium", bundle: AppStrings.bundle)
        default: String(localized: "Hard", bundle: AppStrings.bundle)
        }
    }
    static let passingAccuracy = 0.9

    let level: PracticeLevel
    let items: [String]
    let started: Date
    /// Which star this round plays for (0–2): the limit it's timed at.
    let tier: Int
    /// When the current item showed.
    private(set) var itemStarted: Date
    private(set) var timeouts = 0
    /// The last word ran out of time and stays up until something lands (a swipe finishing just
    /// late), which only moves on (play-testing, 2026-11-25: it was judged as the next word).
    private(set) var isWaitingAfterTimeout = false
    private(set) var results: [Bool] = []
    /// Each prompted word's try, for the results table (user, 2026-11-25). Kept only for the round.
    struct Entry: Equatable {
        var word: String
        /// What came out, as compared ("" when time ran out).
        var typed: String
        var seconds: TimeInterval
        var isRight: Bool
        var timedOut: Bool
    }

    private(set) var entries: [Entry] = []
    private(set) var streak = 0
    private(set) var bestStreak = 0
    /// Letters (and spaces) of the items got right, for the speed.
    private(set) var characters = 0
    private(set) var finished: Date?

    init(level: PracticeLevel, stars: Int = 0, now: Date = Date(), using generator: inout some RandomNumberGenerator) {
        self.level = level
        tier = min(max(stars, 0), Self.limits.count - 1)
        itemStarted = now
        var items: [String] = []
        while items.count < level.rounds, !level.items.isEmpty {
            items += level.items.shuffled(using: &generator)
        }
        self.items = Array(items.prefix(level.rounds))
        started = now
    }

    init(level: PracticeLevel, stars: Int = 0, now: Date = Date()) {
        var generator = SystemRandomNumberGenerator()
        self.init(level: level, stars: stars, now: now, using: &generator)
    }

    /// The current item's time limit.
    var timeLimit: TimeInterval {
        let words = Double(target?.split(separator: " ").count ?? 1)
        return Self.limits[tier] * words + (words > 1 ? 1 : 0)
    }

    /// Seconds left for the current item.
    func timeLeft(now: Date = Date()) -> TimeInterval {
        isWaitingAfterTimeout ? 0 : max(0, timeLimit - now.timeIntervalSince(itemStarted))
    }

    /// The current item ran out of time: a miss. It stays up (`isWaitingAfterTimeout`) unless it
    /// was the last.
    mutating func timeOut(now: Date = Date()) {
        guard target != nil, !isWaitingAfterTimeout else { return }
        timeouts += 1
        submit("", now: now)
        if let last = entries.indices.last {
            entries[last].timedOut = true
        }
        isWaitingAfterTimeout = !isFinished
    }

    var target: String? {
        results.count < items.count ? items[results.count] : nil
    }

    /// The word on screen: the missed one while waiting after a timeout, else the target.
    var shown: String? {
        isWaitingAfterTimeout ? items[results.count - 1] : target
    }

    var isFinished: Bool {
        target == nil
    }

    var correct: Int {
        results.count { $0 }
    }

    /// Checks what was typed against the target and moves on. Returns whether it was right.
    @discardableResult
    mutating func submit(_ typed: String, now: Date = Date()) -> Bool {
        if isWaitingAfterTimeout {
            // Whatever landed was for the missed word: kept for the results table (user,
            // 2026-11-25), not judged; the next one starts now.
            if let last = entries.indices.last {
                entries[last].typed = LayoutPractice.normalised(typed)
            }
            isWaitingAfterTimeout = false
            itemStarted = now
            return false
        }
        guard let target else { return false }
        let isRight = !typed.isEmpty && LayoutPractice.sameShape(typed, target)
        results.append(isRight)
        entries.append(Entry(
            word: target, typed: LayoutPractice.normalised(typed), seconds: now.timeIntervalSince(itemStarted),
            isRight: isRight, timedOut: false
        ))
        if isRight {
            streak += 1
            bestStreak = max(bestStreak, streak)
            characters += target.count + 1
        } else {
            streak = 0
        }
        itemStarted = now
        if isFinished {
            finished = now
        }
        return isRight
    }

    var accuracy: Double {
        results.isEmpty ? 0 : Double(correct) / Double(results.count)
    }

    /// Words a minute, counting five characters (with the space) as a word, as typing tests do.
    func wordsPerMinute(now: Date = Date()) -> Double {
        let minutes = (finished ?? now).timeIntervalSince(started) / 60
        return minutes > 0 ? Double(characters) / 5 / minutes : 0
    }

    /// The star played for, if 90 % were right in time (and so every star below it); else none.
    var stars: Int {
        isFinished && accuracy >= Self.passingAccuracy ? tier + 1 : 0
    }
}
