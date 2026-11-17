import Foundation

/// What the keyboard has learned from the user's typing: words and how often they were
/// used or turned down, nothing else (no phrases, no order). Times are kept only for trials
/// (`nearMissWindow`) and rejections (`LearnedWords+Rejections.swift`). See `docs/privacy.md`.
///
/// Lives only in the keyboard's own container (Application Support/Learning), which the
/// container app can't read, and is excluded from iOS backups unless the user opts in.
/// Callers must not record anything in sensitive fields, in private mode, or with learning
/// off.
public final nonisolated class LearnedWords: @unchecked Sendable {
    /// Words kept; the least used go first when it's full. Pruning waits until the store is
    /// 10% over, then cuts back to this, so a full store doesn't sort on every word.
    public static let capacity = 5000
    static let pruneThreshold = capacity + capacity / 10
    /// Uses before a word the dictionary doesn't know becomes a swipe candidate (so a
    /// one-off typo isn't learned).
    public static let newWordThreshold = 2
    static let maxWordLength = 40
    /// A new word one edit away from a common word ("spaxr" for "space") is probably a typo.
    /// It's learned only if it's used `nearMissUses` times (the user's setting; this is the
    /// default) within `nearMissWindow` of its first use; otherwise the trial starts over. A
    /// slip made twice a day never gets in.
    public static let nearMissUses = 4
    public static let nearMissWindow: TimeInterval = 24 * 60 * 60
    /// What counts as a common word for that test (0–255 scale: "space" is 195, "yet" ~200).
    static let commonFrequency: UInt8 = 150
    static let maxTrials = 500

    /// A typo-like word on trial: when its window started and its uses since.
    public struct Trial: Codable, Equatable, Sendable {
        public var start: Date
        public var uses: Int
    }

    private struct Snapshot: Codable {
        var version = 4
        var counts: [String: Int]
        var trials: [String: Trial]?
        var added: [String]?
        var demoted: [String]?
        var rejections: [String: Rejection]?
        var keptCasings: [String: Int]?
        var personalWordsSeen: [String]?
    }

    public let fileURL: URL
    public private(set) var counts: [String: Int] = [:]
    public private(set) var trials: [String: Trial] = [:]
    /// Words the user added on purpose (the bar's Add button): swipeable at once, never on
    /// trial, never pruned.
    public private(set) var added: Set<String> = []
    /// Dictionary words the user asked to see less of (long-press → Suggest less): ranked
    /// below others when swiping and typing, never an autocorrection or a prediction.
    public internal(set) var demoted: Set<String> = []
    /// Words turned down for another (decaying; see `LearnedWords+Rejections.swift`).
    public internal(set) var rejections: [String: Rejection] = [:]
    /// How many times the user put a capital back down on purpose ("I" → "i"), per spelling.
    /// Only these, not ordinary uses, make the keyboard leave that casing alone (user report,
    /// 2026-11-14: a lowercase "i" typed where "I" isn't fixed was learned, and "I" stopped
    /// being capitalised everywhere).
    public private(set) var keptCasings: [String: Int] = [:]
    /// Uses within the window a typo-like word needs (the app's setting).
    public var requiredTrialUses = LearnedWords.nearMissUses
    /// The personal dictionary's words (see `PersonalDictionary`): known words, like the
    /// main lexicon's, so they're never on trial or offered for adding, and the learned
    /// lexicon doesn't repeat them.
    public var personalWords: Set<String> = []
    /// The personal dictionary as the keyboard last read it, to notice words the user
    /// deleted in the app (`notePersonalWords`); nil until the first read.
    public private(set) var personalWordsSeen: Set<String>?
    private var isDirty = false

    /// For changes made in extensions (`LearnedWords+Preferences.swift`).
    func markDirtyAndSave() {
        isDirty = true
        save()
    }

    /// For changes made in extensions that are saved with the next batch.
    func markDirty() {
        isDirty = true
    }

    /// Whether iOS backups may include the learned data (the user's opt-in; off by default).
    /// Applied to the folder now and whenever it's recreated.
    public var includedInBackups = false {
        didSet { applyBackupSetting() }
    }

    /// `directory` is for tests; the keyboard uses its own Application Support folder.
    public init(directory: URL? = nil, now: Date = Date()) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = base.appending(path: "Learning/words.json")
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        {
            counts = snapshot.counts.filter { Self.isLearnable($0.key) && $0.value > 0 }
            trials = (snapshot.trials ?? [:]).filter { Self.isLearnable($0.key) && $0.value.uses > 0 }
            added = Set((snapshot.added ?? []).filter { Self.isLearnable($0) && snapshot.counts[$0] != nil })
            demoted = Set((snapshot.demoted ?? []).filter(Self.isLearnable))
            rejections = (snapshot.rejections ?? [:]).filter { Self.isLearnable($0.key) && $0.value.score > 0 }
            keptCasings = (snapshot.keptCasings ?? [:]).filter { Self.isLearnable($0.key) && $0.value > 0 }
            personalWordsSeen = snapshot.personalWordsSeen.map(Set.init)
            expireTrials(now: now)
            expireRejections(now: now)
        }
    }

    /// Words that can be learned: something a swipe can spell (letters, plus apostrophes,
    /// hyphens, periods and accents), at most 40 characters.
    public static func isLearnable(_ word: String) -> Bool {
        word.count <= maxWordLength && LexiconFormat.key(for: word) != nil
    }

    public func count(of word: String) -> Int {
        counts[word] ?? 0
    }

    /// Whether anything is stored for the word (a count, a trial, or an Add).
    public func knows(_ word: String) -> Bool {
        counts[word] != nil || trials[word] != nil
    }

    /// Whether swiping can produce the word: it's in the dictionary, or learned enough.
    public func isSwipeable(_ word: String, lexicon: Lexicon?) -> Bool {
        isKnownWord(word, lexicon: lexicon) || added.contains(word) || count(of: word) >= Self.newWordThreshold
    }

    /// Adds a word on purpose: swipeable straight away and kept until forgotten.
    public func addDeliberately(_ word: String) {
        guard Self.isLearnable(word) else { return }
        trials[word] = nil
        added.insert(word)
        counts[word] = max(counts[word] ?? 0, Self.newWordThreshold)
        isDirty = true
        save()
    }

    /// Words used most, then alphabetically.
    public var wordsByUse: [(word: String, count: Int)] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (word: $0.key, count: $0.value) }
    }

    /// Learned words that aren't in `lexicon` and have been used often enough to suggest.
    public func newWords(notIn lexicon: Lexicon?) -> [String] {
        counts.filter { word, count in
            count >= Self.newWordThreshold && !isKnownWord(word, lexicon: lexicon)
        }.keys.sorted()
    }

    /// Words split by whether they affect swiping yet: `learned` (known words, and new words
    /// used enough) and `notYetSwipeable` (new words seen once, typo-like words on trial).
    public func wordsByStatus(lexicon: Lexicon?) -> (
        learned: [(word: String, count: Int)], notYetSwipeable: [(word: String, count: Int)]
    ) {
        let newWords = Set(newWords(notIn: lexicon))
        var learned: [(word: String, count: Int)] = []
        var waiting: [(word: String, count: Int)] = trials.map { (word: $0.key, count: $0.value.uses) }
        for entry in wordsByUse {
            if newWords.contains(entry.word) || isKnownWord(entry.word, lexicon: lexicon) {
                learned.append(entry)
            } else {
                waiting.append(entry)
            }
        }
        waiting.sort { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
        return (learned, waiting)
    }

    public static func isKnown(_ word: String, in lexicon: Lexicon?) -> Bool {
        lexicon?.lookup(word).contains { $0.spelling == word } == true
    }

    /// Whether `word` is a likely typo of a common word: the same letters with different
    /// punctuation ("dont" for "don't"); one letter added, missing, changed or swapped; or
    /// two letters each replaced by a neighbouring key ("spaxr" for "space").
    /// Only lowercase dictionary words count, so names don't make words look like typos.
    public static func isNearMiss(_ word: String, lexicon: Lexicon) -> Bool {
        guard let key = LexiconFormat.key(for: word) else { return false }
        func isCommon(_ candidate: [UInt8]) -> Bool {
            guard let node = lexicon.node(forKey: candidate),
                  lexicon.bestFrequency(below: node) >= commonFrequency
            else { return false }
            return lexicon.entries(of: node).contains {
                $0.frequency >= commonFrequency && $0.spelling == $0.spelling.lowercased() && $0.spelling != word
            }
        }
        if isCommon(key) {
            return true
        }
        // Two slips onto neighbouring keys.
        for first in key.indices {
            for firstLetter in Self.neighbours[Int(key[first])] {
                var once = key
                once[first] = firstLetter
                for second in key.indices where second > first {
                    for secondLetter in Self.neighbours[Int(key[second])] {
                        var twice = once
                        twice[second] = secondLetter
                        if isCommon(twice) {
                            return true
                        }
                    }
                }
            }
        }
        for index in 0 ... key.count {
            if index < key.count {
                var deleted = key
                deleted.remove(at: index)
                if !deleted.isEmpty, isCommon(deleted) {
                    return true
                }
            }
            if index + 1 < key.count, key[index] != key[index + 1] {
                var swapped = key
                swapped.swapAt(index, index + 1)
                if isCommon(swapped) {
                    return true
                }
            }
            for letter in UInt8(0) ..< 26 {
                if index < key.count, letter != key[index] {
                    var changed = key
                    changed[index] = letter
                    if isCommon(changed) {
                        return true
                    }
                }
                var inserted = key
                inserted.insert(letter, at: index)
                if isCommon(inserted) {
                    return true
                }
            }
        }
        return false
    }

    /// Each letter's neighbouring keys on the layout in use (letters as 0–25; see
    /// `TypingLayout`).
    static var neighbours: [[UInt8]] {
        TypingLayout.neighbours
    }

    /// Records a use. With a `lexicon`, a new word that looks like a typo of a common word
    /// goes on trial instead (see `nearMissUses`).
    public func record(_ word: String, weight: Int = 1, lexicon: Lexicon? = nil, now: Date = Date()) {
        guard weight > 0, Self.isLearnable(word) else { return }
        // Words already swipeable (or known) skip the test; a typo-like word seen before
        // this rule existed goes on trial afresh.
        if let lexicon, count(of: word) < Self.newWordThreshold, !isKnownWord(word, lexicon: lexicon),
           Self.isNearMiss(word, lexicon: lexicon)
        {
            if counts.removeValue(forKey: word) != nil {
                isDirty = true
            }
            recordTrial(word, weight: weight, now: now)
            return
        }
        add(word, weight: weight)
    }

    private func recordTrial(_ word: String, weight: Int, now: Date) {
        var trial = trials[word] ?? Trial(start: now, uses: 0)
        if now.timeIntervalSince(trial.start) > Self.nearMissWindow || now < trial.start {
            trial = Trial(start: now, uses: 0)
        }
        trial.uses += weight
        isDirty = true
        if trial.uses >= max(requiredTrialUses, Self.newWordThreshold) {
            trials[word] = nil
            add(word, weight: trial.uses)
            return
        }
        trials[word] = trial
        if trials.count > Self.maxTrials {
            expireTrials(now: now)
            let excess = trials.count - Self.maxTrials
            for victim in trials.sorted(by: { $0.value.start < $1.value.start }).prefix(excess) {
                trials[victim.key] = nil
            }
        }
    }

    /// Drops trials whose window has passed (so no time is kept for more than a day).
    private func expireTrials(now: Date) {
        let before = trials.count
        trials = trials.filter { now.timeIntervalSince($0.value.start) <= Self.nearMissWindow }
        if trials.count != before {
            isDirty = true
        }
    }

    private func add(_ word: String, weight: Int) {
        counts[word, default: 0] += weight
        noteKept(word, weight: weight)
        if counts.count > Self.pruneThreshold {
            // Drop the least used (ties: alphabetical), keeping the word just recorded.
            let excess = counts.count - Self.capacity
            let victims = counts.filter { $0.key != word && !added.contains($0.key) }
                .sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
                .prefix(excess)
            for victim in victims {
                counts[victim.key] = nil
            }
        }
        isDirty = true
    }

    /// Takes back uses (a swiped word the user later corrected). Added words are left alone.
    public func unlearn(_ word: String, weight: Int = 1) {
        guard weight > 0, !added.contains(word), let count = counts[word] else { return }
        counts[word] = count > weight ? count - weight : nil
        isDirty = true
    }

    /// The user put the capital of `word` back down on purpose.
    public func noteKeptCasing(_ word: String) {
        guard Self.isLearnable(word) else { return }
        keptCasings[word, default: 0] += 1
        isDirty = true
    }

    public func forget(_ word: String) {
        added.remove(word)
        let removedCount = counts.removeValue(forKey: word) != nil
        let removedTrial = trials.removeValue(forKey: word) != nil
        let removedRejection = rejections.removeValue(forKey: word) != nil
        let removedCasing = keptCasings.removeValue(forKey: word) != nil
        guard removedCount || removedTrial || removedRejection || removedCasing else { return }
        isDirty = true
        save()
    }

    /// The app's personal dictionary was read: words that were in it last time and aren't now
    /// were deleted by the user, and are forgotten here too, from every list (user,
    /// 2026-11-17: "uo" stayed under "Not swipeable yet" after deleting it in the app).
    /// Returns them (the caller forgets their pairs). The first read only notes the list.
    @discardableResult
    public func notePersonalWords(_ words: [String]) -> [String] {
        let now = Set(words)
        guard now != personalWordsSeen else { return [] }
        let removed = personalWordsSeen.map { $0.subtracting(now).sorted() } ?? []
        personalWordsSeen = now
        for word in removed {
            forget(word)
        }
        isDirty = true
        save()
        return removed
    }

    /// Deletes everything learned, in memory and on disk.
    public func wipe() {
        counts = [:]
        trials = [:]
        added = []
        demoted = []
        rejections = [:]
        keptCasings = [:]
        personalWordsSeen = nil
        isDirty = false
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// Writes changes, if any. Errors are swallowed: learning must never get in the way of
    /// typing.
    public func save(now: Date = Date()) {
        expireTrials(now: now)
        expireRejections(now: now)
        guard isDirty else { return }
        let folder = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            applyBackupSetting()
            let data = try JSONEncoder().encode(Snapshot(
                counts: counts, trials: trials, added: added.sorted(), demoted: demoted.sorted(),
                rejections: rejections, keptCasings: keptCasings.isEmpty ? nil : keptCasings,
                personalWordsSeen: personalWordsSeen?.sorted()
            ))
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            isDirty = false
        } catch {
            return
        }
    }

    private func applyBackupSetting() {
        var folder = fileURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = !includedInBackups
        try? folder.setResourceValues(values)
    }

    /// Whether the folder is currently excluded from backups (tests, diagnostics).
    var isExcludedFromBackup: Bool? {
        let folder = fileURL.deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup
    }

    /// The spelling to learn for a finished word. A capital that only comes from shift at a
    /// sentence start ("The") is dropped when the word is known in lowercase, so it's
    /// learned as "the"; names and mid-sentence capitals are kept as typed.
    public func spellingToLearn(_ word: String, capitalizedByShift: Bool, lexicon: Lexicon?) -> String {
        guard capitalizedByShift, let first = word.first, first.isUppercase,
              word.dropFirst() == word.dropFirst().lowercased()
        else { return word }
        let lower = word.lowercased()
        let knowsLower = isKnownWord(lower, lexicon: lexicon) || counts[lower] != nil
        let knowsAsTyped = isKnownWord(word, lexicon: lexicon) || counts[word] != nil
        return knowsLower || !knowsAsTyped ? lower : word
    }
}
