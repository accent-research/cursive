import Foundation

/// Automatic demotion: words the user turned down for something else (a swiped word swapped
/// for an alternative, deleted and swiped again into another word, an autocorrection undone,
/// the best prediction passed over). Each rejection adds to a per-word count that halves
/// every week without one and drops by one for each use the user keeps, so one slip never
/// buries a word. The count becomes a ranking penalty capped at the manual "Suggest less"
/// one. Callers record nothing with learning off, in private mode or in sensitive fields.
public nonisolated extension LearnedWords {
    /// A word's rejection count as of `date` (it decays from there).
    struct Rejection: Codable, Equatable, Sendable {
        public var score: Double
        public var date: Date

        /// The count at `now`: halved for every `rejectionHalfLife` since `date`.
        func score(at now: Date) -> Double {
            let elapsed = max(0, now.timeIntervalSince(date))
            return score * pow(0.5, elapsed / LearnedWords.rejectionHalfLife)
        }
    }

    static let rejectionHalfLife: TimeInterval = 7 * 24 * 60 * 60
    /// Penalty per rejection, in decoder score units (log-likelihood): one rejection is
    /// about a factor of e, three reach the cap.
    static let penaltyPerRejection = 1.0
    /// The cap, the same as the manual "Suggest less" (`SwipeDecoderEngine.demotedPenalty`).
    static let maxRejectionPenalty = 3.0
    /// Counts stop growing here, so a word rejected many times recovers within weeks.
    static let maxRejectionCount = 4.0
    /// From this count a word is listed under "Suggested less" and treated like a manually
    /// demoted word outside swiping (no predictions or autocorrections, typing suggestions
    /// last). Two rejections, not one.
    static let autoDemotedCount = 2.0
    /// Below this the entry is dropped (about five weeks after the last rejection at most).
    static let forgottenRejectionCount = 0.1
    static let maxRejections = 1000
    /// Weight of a weak signal (the best prediction or typing suggestion passed over).
    static let weakRejection = 0.25

    /// Records that the user turned `word` down for another word. Saved at once. Words
    /// added with the bar's Add button are exempt; personal-dictionary words aren't (user,
    /// 2026-11-11: a word list imported wholesale should be tuned by real use).
    func reject(_ word: String, weight: Double = 1, now: Date = Date()) {
        guard weight > 0, Self.isLearnable(word), !added.contains(word) else {
            return
        }
        let count = (rejections[word]?.score(at: now) ?? 0) + weight
        rejections[word] = Rejection(score: min(count, Self.maxRejectionCount), date: now)
        if rejections.count > Self.maxRejections {
            expireRejections(now: now)
            let excess = rejections.count - Self.maxRejections
            for victim in rejections.sorted(by: { $0.value.score(at: now) < $1.value.score(at: now) }).prefix(excess) {
                rejections[victim.key] = nil
            }
        }
        markDirtyAndSave()
    }

    /// A use of `word` the user kept: takes back that many rejections.
    func noteKept(_ word: String, weight: Int, now: Date = Date()) {
        guard let rejection = rejections[word] else { return }
        let count = rejection.score(at: now) - Double(weight)
        rejections[word] = count < Self.forgottenRejectionCount ? nil : Rejection(score: count, date: now)
        markDirty()
    }

    /// Drops rejections that have decayed to nothing.
    func expireRejections(now: Date) {
        let before = rejections.count
        rejections = rejections.filter { $0.value.score(at: now) >= Self.forgottenRejectionCount }
        if rejections.count != before {
            markDirty()
        }
    }

    /// The decoder penalty for each rejected word (not for manually demoted ones).
    func rejectionPenalties(now: Date = Date()) -> [String: Double] {
        rejections.compactMapValues { rejection in
            let penalty = min(Self.maxRejectionPenalty, Self.penaltyPerRejection * rejection.score(at: now))
            return penalty > 0 ? penalty : nil
        }
    }

    /// Words rejected often enough to count as "suggested less".
    func autoDemoted(now: Date = Date()) -> Set<String> {
        Set(rejections.filter { $0.value.score(at: now) >= Self.autoDemotedCount }.keys)
    }

    /// Every word ranked lower in swiping: manually demoted, or with any rejection penalty
    /// left (listed under "Suggested less" so none is hidden; user, 2026-11-11).
    func rankedLower(now: Date = Date()) -> Set<String> {
        demoted.union(rejections.filter { $0.value.score(at: now) >= Self.forgottenRejectionCount }.keys)
    }

    /// Manually demoted words, plus auto-demoted ones when `includingAutomatic`.
    func suggestedLess(includingAutomatic: Bool, now: Date = Date()) -> Set<String> {
        includingAutomatic ? demoted.union(autoDemoted(now: now)) : demoted
    }
}
