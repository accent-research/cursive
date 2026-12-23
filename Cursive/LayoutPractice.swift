import CursiveKeyboardKit
import Foundation

/// Learning the KASROZ and ClearFlow grids (user, 2026-11-25: "a KASROZ / ClearFlow tutorial /
/// explainer and gamified training mode"). Five levels per layout, each a short round of words
/// (or sentences) to swipe into a practice field: the middle two rows, the 25 and 100 commonest
/// words, words with the outer letters, then sentences. The words are the bundled dictionary's
/// commonest by its own frequencies, without the offensive-word list. Only scores are kept
/// (`PracticeRecords`); nothing typed is stored.
nonisolated struct PracticeLevel: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        // The first level's stored name stays "middleRows" (scores already earned are kept under it).
        case busiestKeys = "middleRows", top25, top100, outerLetters, sentences
    }

    let kind: Kind
    let items: [String]

    var id: Kind {
        kind
    }

    var title: String {
        switch kind {
        case .busiestKeys: String(localized: "The busiest keys", bundle: AppStrings.bundle)
        case .top25: String(localized: "The 25 commonest words", bundle: AppStrings.bundle)
        case .top100: String(localized: "The 100 commonest words", bundle: AppStrings.bundle)
        case .outerLetters: String(localized: "The other keys", bundle: AppStrings.bundle)
        case .sentences: String(localized: "Sentences", bundle: AppStrings.bundle)
        }
    }

    var detail: String {
        switch kind {
        case .busiestKeys:
            String(
                localized: "Words made only from the ten letters used most, where most swipes happen.",
                bundle: AppStrings.bundle
            )
        case .top25: String(
            localized: "About a third of everyday text. Learn their shapes first.",
            bundle: AppStrings.bundle
        )
        case .top100: String(localized: "About half of everything you write.", bundle: AppStrings.bundle)
        case .outerLetters: String(localized: "Common words that reach the less-used keys.", bundle: AppStrings.bundle)
        case .sentences: String(
            localized: "Whole sentences, word by word, without stopping.",
            bundle: AppStrings.bundle
        )
        }
    }

    /// Items in one round.
    var rounds: Int {
        kind == .sentences ? 5 : 20
    }
}

nonisolated enum LayoutPractice {
    /// QWERTY too (user, 2026-11-25): for learning to swipe, and as a personal benchmark against
    /// the other layouts.
    static let layouts: [LetterLayout] = [.qwerty, .kasroz, .clearflow]

    /// The ten letters used most in running English text (the usual ranking, e t a o i n s h r d):
    /// the busiest keys on any layout (2026-11-25). Not the middle rows: KASROZ has about 65 % of
    /// letters typed there, but ClearFlow spreads them over its middle three rows (about 27 / 29 /
    /// 29 %), with s, i and n in the fourth.
    static let busiestLetters = Set("etaoinshrd")

    static func otherLetters(of layout: LetterLayout) -> Set<Character> {
        Set(layout.rowStrings.joined()).subtracting(busiestLetters)
    }

    /// The two-letter words practice uses: everyday English ones only (user, 2026-11-25:
    /// "questionable two letter words like et and de", from Latin and French phrases); no
    /// one-letter words at all (user, 2026-11-25).
    static let everydayShortWords: Set<String> = [
        "am", "an", "as", "at", "be", "by", "do", "go", "he", "hi", "if", "in", "is", "it", "me",
        "my", "no", "of", "oh", "ok", "on", "or", "so", "to", "up", "us", "we",
    ]

    /// The dictionary's commonest plain words, commonest first: lowercase letters only, two
    /// letters or more (and the everyday short words), none in `excluding`.
    static func commonWords(from lexicon: Lexicon, excluding: Set<String>, limit: Int) -> [String] {
        let entries = lexicon.allEntries().filter { entry in
            let word = entry.spelling
            return (word.count >= 3 || everydayShortWords.contains(word))
                && word.allSatisfy { $0.isASCII && $0.isLowercase }
                && !excluding.contains(word)
        }
        var seen = Set<String>()
        return entries.sorted { $0.frequency != $1.frequency ? $0.frequency > $1.frequency : $0.spelling < $1.spelling }
            .map(\.spelling).filter { seen.insert($0).inserted }.prefix(limit).map(\.self)
    }

    /// The five levels for `layout`, from `common` (commonest first; a few thousand words).
    static func levels(for layout: LetterLayout, common: [String]) -> [PracticeLevel] {
        let busiest = busiestLetters
        let outer = otherLetters(of: layout)
        let busiestWords = common.filter { $0.count >= 2 && Set($0).isSubset(of: busiest) }.prefix(60)
        let outerWords = common.prefix(1500).filter { $0.count >= 3 && $0.contains(where: outer.contains) }.prefix(60)
        return [
            PracticeLevel(kind: .busiestKeys, items: Array(busiestWords)),
            PracticeLevel(kind: .top25, items: Array(common.prefix(25))),
            PracticeLevel(kind: .top100, items: Array(common.prefix(100))),
            PracticeLevel(kind: .outerLetters, items: Array(outerWords)),
            PracticeLevel(kind: .sentences, items: sentences),
        ]
    }

    // What the explainer says about each layout (sources, 2026-11-25: FUTO's post "KASROZ: An
    // Optimal Keyboard for Swipe", June 2026; clearflowkeyboard.github.io; Smith, Bi and Zhai,
    // "Optimizing Touchscreen Keyboards for Gesture Typing", CHI 2015). Claims are attributed;
    // nothing here is our own measurement.

    static func origin(of layout: LetterLayout) -> String {
        switch layout {
        case .qwerty:
            String(localized: """
                QWERTY comes from the typewriters Christopher Latham Sholes and his colleagues built in the \
                1870s, and has been the standard since. It was arranged for typing on mechanical keys, \
                long before anyone swiped.
                """, bundle: AppStrings.bundle)
        case .clearflow:
            String(localized: """
                ClearFlow comes from research on keyboards for gesture typing (Smith, Bi and Zhai, 2015). \
                Letters were arranged so that each word's swipe makes a shape unlike other words' \
                shapes, while keeping swipes short.
                """, bundle: AppStrings.bundle)
        default:
            String(localized: """
                FUTO searched about 800,000 arrangements of the letters on this five-row grid, swapping \
                keys and keeping each swap that helped. Each arrangement was scored by how surely \
                FUTO's swipe-reading neural network recognised ideal swipes of about 160,000 English \
                words, weighted by how common each word is, with a quarter of the score for how long \
                the swipes take. KASROZ scored best; it's named after its second row.
                """, bundle: AppStrings.bundle)
        }
    }

    static func credit(of layout: LetterLayout) -> String {
        switch layout {
        case .qwerty: String(
            localized: "The layout on nearly every keyboard, physical or on screen.",
            bundle: AppStrings.bundle
        )
        case .clearflow: String(
            localized: "ClearFlow is in the public domain; it's also in Gboard and FUTO Keyboard.",
            bundle: AppStrings.bundle
        )
        default: String(localized: "KASROZ is FUTO's, from its FUTO Keyboard.", bundle: AppStrings.bundle)
        }
    }

    /// What sets each apart (user, 2026-11-25: "there should be unique characteristics"). Swipe
    /// length isn't one: measured over the 2,000 commonest words (key-centre paths, frequency
    /// weighted), KASROZ 8.6 keys, ClearFlow 8.7, QWERTY 14.3.
    static func benefits(of layout: LetterLayout) -> [String] {
        switch layout {
        case .qwerty:
            [
                String(localized: """
                    Nothing new to learn: you already know where every key is, so practice here is about \
                    swiping itself, the place to start.
                    """, bundle: AppStrings.bundle),
                String(localized: """
                    A benchmark: play the same levels here and on KASROZ or ClearFlow to compare your own \
                    speed and accuracy (Your bests).
                    """, bundle: AppStrings.bundle),
            ]
        case .clearflow:
            [
                String(localized: """
                    Shapes you can tell apart by eye: it was designed so words that trace almost the same \
                    path on QWERTY make clearly different shapes, like “bit” and “but”, “our” and “or”, \
                    or “there” and “three”. That helps whatever reads the swipe.
                    """, bundle: AppStrings.bundle),
                String(localized: """
                    Tested with people: its authors report 37.5 % fewer backspace corrections and 41.6 % less \
                    finger travel than QWERTY.
                    """, bundle: AppStrings.bundle),
                String(
                    localized: "Learn it once: it's also in Gboard and FUTO Keyboard, so the skill goes with you.",
                    bundle: AppStrings.bundle
                ),
            ]
        default:
            [
                String(localized: """
                    Tuned to how a neural network reads swipes: it was chosen by how surely a swipe reader \
                    like Cursive's own recognises each word, so it pulls apart letter sequences that \
                    trip such readers on QWERTY, like “stream” and “steam”.
                    """, bundle: AppStrings.bundle),
                String(
                    localized: "The newest of the two (2026), searched from about 800,000 candidate layouts.",
                    bundle: AppStrings.bundle
                ),
            ]
        }
    }

    /// Swipe length (Cursive's own measure, 2026-11-25; `LayoutMisreadTests`): the grids cross about
    /// 40 % fewer keys than QWERTY, but on Cursive their keys are about 70 % wider (six columns, not
    /// ten), so the finger travels about as far (611 against 615 points a word).
    static func travelNote(of layout: LetterLayout) -> String {
        layout == .qwerty
            ? String(localized: """
                Everyday words cross about 14 keys on QWERTY and about 9 on KASROZ and ClearFlow, whose \
                larger keys make the finger travel about as far.
                """, bundle: AppStrings.bundle)
            : String(localized: """
                Both KASROZ and ClearFlow cross about 40 % fewer keys than QWERTY for everyday words. On \
                Cursive their keys are larger, so your finger travels about as far, but each key is a \
                bigger target.
                """, bundle: AppStrings.bundle)
    }

    /// The keys a round's drawing highlights for `word` at a difficulty (user, 2026-11-25): Easy
    /// its keys and its first key, Medium its keys only, Hard none.
    static func hint(for word: String, difficulty: Int) -> (keys: Set<Character>, start: Character?) {
        let letters = word.lowercased().filter(\.isLetter)
        switch difficulty {
        case 0: return (Set(letters), letters.first)
        case 1: return (Set(letters), nil)
        default: return ([], nil)
        }
    }

    /// The word of `target` to swipe next, given what's in the field (a sentence goes word by word;
    /// each swipe lands a whole word).
    static func nextWord(of target: String, after typed: String) -> String {
        let words = target.split(separator: " ").map(String.init)
        let done = normalised(typed).split(separator: " ").count
        return words.indices.contains(done) ? words[done] : words.last ?? target
    }

    /// How well Cursive reads real swipes on the layout (FUTO's public swipe sets, the context
    /// model as shipped, 2026-11-25; `docs/decisions.md`).
    static func realSwipes(of layout: LetterLayout) -> String {
        let qwerty = String(localized: "QWERTY, 49,208 swipes: 96.0 %", bundle: AppStrings.bundle)
        switch layout {
        case .qwerty:
            return String(localized: """
                On 49,208 real QWERTY swipes from FUTO's public data, Cursive reads 96.0 % right first time.
                """, bundle: AppStrings.bundle)
        case .clearflow:
            return String(localized: """
                On 11,514 real ClearFlow swipes from FUTO's public data, Cursive reads 98.4 % right \
                first time (\(qwerty)).
                """, bundle: AppStrings.bundle)
        default:
            return String(localized: """
                On 1,047 real KASROZ swipes from FUTO's public data, Cursive reads 98.9 % right first \
                time (\(qwerty)).
                """, bundle: AppStrings.bundle)
        }
    }

    /// Short sentences of everyday words that between them use every letter.
    static let sentences = [
        "see you at home tonight",
        "the quick brown fox jumps over the lazy dog",
        "can we meet for lunch next week",
        "thanks for the help this morning",
        "call me when you get there",
        "let me know what you think",
        "my phone is almost out of battery",
        "we should leave before the traffic gets bad",
        "the weather looks great for walking",
        "just one quick question about the plan",
        "have fun this weekend and enjoy the trip",
        "the box of jam was very heavy",
    ]

    /// A letter tapped rather than swiped (one letter added at the end), which practice drops
    /// (user, 2026-11-25: a swipe game). Practice has no one-letter words (user, 2026-11-25), so
    /// a single letter is never an answer.
    static func isTappedLetter(old: String, new: String) -> Bool {
        new.count == old.count + 1 && new.hasPrefix(old) && new.last?.isLetter == true
    }

    /// The same swipe: equal once runs of a doubled letter count as one and apostrophes are left
    /// out ("of" and "off", "its" and "it's": neither leaves a trace in the path; play-testing,
    /// 2026-11-25).
    static func sameShape(_ first: String, _ second: String) -> Bool {
        func shape(_ text: String) -> String {
            var out = ""
            for char in normalised(text) where char != "'" && char != out.last {
                out.append(char)
            }
            return out
        }
        return shape(first) == shape(second)
    }

    /// What was typed, made comparable: lowercase, curly apostrophes straightened, punctuation
    /// and extra spaces dropped.
    static func normalised(_ text: String) -> String {
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .filter { $0.isLetter || $0 == "'" || $0.isWhitespace }
        return plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The best scores per layout and level: the only thing practice keeps (in the app's own
/// settings, not shared with the keyboard; `docs/privacy.md`).
nonisolated struct PracticeRecords: Codable, Equatable {
    struct Record: Codable, Equatable {
        var stars = 0
        var bestAccuracy = 0.0
        var bestWordsPerMinute = 0.0
        var bestStreak = 0
    }

    static let key = "practiceRecords"
    /// A star on a level opens the next one.
    static let starsToUnlock = 1

    /// "Next level" after a round: only one that passed (play-testing, 2026-11-25), and only if the
    /// next level is open.
    /// "Next difficulty" after a round: one that passed, when a harder one is open on the level
    /// (user, 2026-11-25).
    func offersNextDifficulty(after session: PracticeSession, layout: LetterLayout) -> Bool {
        session.stars > 0 && session.tier + 1 < PracticeSession.limits.count
            && difficulties(layout, session.level.kind).upperBound > session.tier
    }

    func offersNextLevel(after session: PracticeSession, layout: LetterLayout) -> Bool {
        let kinds = PracticeLevel.Kind.allCases
        guard session.stars > 0, let index = kinds.firstIndex(of: session.level.kind), index + 1 < kinds.count
        else { return false }
        return isUnlocked(layout, kinds[index + 1])
    }

    /// The difficulties open on a level: Easy always, each next one with a star at the one
    /// before (user, 2026-11-25: "select their difficulty level as they get unlocked").
    func difficulties(_ layout: LetterLayout, _ kind: PracticeLevel.Kind) -> ClosedRange<Int> {
        0 ... min(record(layout, kind).stars, PracticeSession.limits.count - 1)
    }
    private(set) var records: [String: Record] = [:]

    static func load(from defaults: UserDefaults = .standard) -> PracticeRecords {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PracticeRecords.self, from: $0) } ?? .init()
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    private static func name(_ layout: LetterLayout, _ kind: PracticeLevel.Kind) -> String {
        "\(layout.rawValue).\(kind.rawValue)"
    }

    /// Any round finished on any layout.
    var hasAny: Bool {
        records.values.contains { $0.bestWordsPerMinute > 0 || $0.bestAccuracy > 0 }
    }

    func record(_ layout: LetterLayout, _ kind: PracticeLevel.Kind) -> Record {
        records[Self.name(layout, kind)] ?? Record()
    }

    /// The first level is always open; each next one after `starsToUnlock` on the one before.
    func isUnlocked(_ layout: LetterLayout, _ kind: PracticeLevel.Kind) -> Bool {
        let kinds = PracticeLevel.Kind.allCases
        guard let index = kinds.firstIndex(of: kind), index > 0 else { return true }
        return record(layout, kinds[index - 1]).stars >= Self.starsToUnlock
    }

    /// What a finished round changed.
    enum Change: Equatable {
        /// A star earned for the first time.
        case newStar
        /// No new star, but a better accuracy, speed or streak.
        case newBest
        case nothing
    }

    /// Keeps a finished round's bests.
    @discardableResult
    mutating func note(_ session: PracticeSession, layout: LetterLayout) -> Change {
        guard session.isFinished else { return .nothing }
        let old = record(layout, session.level.kind)
        var new = old
        new.stars = max(old.stars, session.stars)
        new.bestAccuracy = max(old.bestAccuracy, session.accuracy)
        new.bestWordsPerMinute = max(old.bestWordsPerMinute, session.wordsPerMinute())
        new.bestStreak = max(old.bestStreak, session.bestStreak)
        records[Self.name(layout, session.level.kind)] = new
        return new.stars > old.stars ? .newStar : new != old ? .newBest : .nothing
    }
}
