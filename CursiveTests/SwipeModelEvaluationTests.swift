@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The binding model comparison (phase 1 of `docs/training-plan.md`): swipes from FUTO's public
/// test sets go through the app's own beam search and lexicon, decoded once with FUTO's encoder
/// (ExecuTorch, as in the keyboard) and once from each of our models' emissions, written by
/// `training/cursive_train/evalset.py`. Skipped unless the test runner gets `CURSIVE_EVAL_DIR`:
///
///     TEST_RUNNER_CURSIVE_EVAL_DIR=$PWD/training/data/eval xcodebuild test … \
///         -only-testing:CursiveTests/SwipeModelEvaluationTests
///
/// Optional: `CURSIVE_EVAL_LIMIT` (first N swipes of each set), `CURSIVE_EVAL_MODELS`
/// (comma-separated: `futo` and/or emission names; default all). Results are printed as
/// `EVAL` lines and written to `<dir>/results/<UTC time>.json`. `CURSIVE_EVAL_SEARCH=plain`
/// searches as FUTO published it, without the keyboard's double-letter and capitals tweaks.
/// `CURSIVE_EVAL_LEXICON=<word<TAB>count file>` searches that word list instead of the app's.
///
/// Every set's target words are searchable, as in the paper: words the app's lexicon lacks go
/// into an extra lexicon (frequency 0), searched alongside it like the personal dictionary.
/// Each model is scored twice. `isolated`: the keyboard's search without context
/// (`.encoderOnly`, FUTO's tuning), comparable with the paper and the binding encoder comparison.
/// `context`: as the keyboard runs, with the words before the target from FUTO's prompt sentence
/// (`context.txt`, read with `SwipeContext` like the text before the cursor) and the bundled
/// context model: `.withContextModel` settings and reranking when the model can use the context,
/// the encoder-only search otherwise (sentence starts). `CURSIVE_EVAL_CONTEXT=off` skips it.
@MainActor
struct SwipeModelEvaluationTests {
    nonisolated static let directory = ProcessInfo.processInfo.environment["CURSIVE_EVAL_DIR"]
    nonisolated static let limit = ProcessInfo.processInfo.environment["CURSIVE_EVAL_LIMIT"].flatMap { Int($0) }
    /// `plain`: FUTO's search as published (strict CTC, no capitalised-word cost) instead of the
    /// keyboard's tweaks, to compare with the paper.
    nonisolated static let plainSearch = ProcessInfo.processInfo.environment["CURSIVE_EVAL_SEARCH"] == "plain"
    /// A word list (`word<TAB>count` per line) to search instead of the app's lexicon, e.g. one
    /// the size of the paper's (162K words) to check the harness against its numbers.
    nonisolated static let lexiconFile = ProcessInfo.processInfo.environment["CURSIVE_EVAL_LEXICON"]
    /// Comma-separated words: print the candidates for the first few swipes of each (debugging).
    nonisolated static let shown = Set(
        (ProcessInfo.processInfo.environment["CURSIVE_EVAL_SHOW"] ?? "").split(separator: ",")
            .compactMap { LexiconFormat.key(for: String($0)) }
    )
    /// An n-gram table (`cursive_train.ngrams build`) to score context with instead of FUTO's model.
    nonisolated static let ngramFile = ProcessInfo.processInfo.environment["CURSIVE_EVAL_NGRAM"]
    /// The context term's weight (default: FUTO's tuned `alpha`).
    nonisolated static let alpha = ProcessInfo.processInfo.environment["CURSIVE_EVAL_ALPHA"].flatMap { Double($0) }
    /// `encoder`: search swipes with context using the encoder-only settings (plus the context term),
    /// not FUTO's settings tuned for its context model.
    nonisolated static let contextSearchSettings = ProcessInfo.processInfo.environment["CURSIVE_EVAL_CONTEXT_SEARCH"]
    /// Comma-separated set names (default: all but `swipe1-dev`, which is for tuning).
    nonisolated static let sets = ProcessInfo.processInfo.environment["CURSIVE_EVAL_SETS"]
        .map { Set($0.split(separator: ",").map(String.init)) }
    nonisolated static let scoresContext = ProcessInfo.processInfo.environment["CURSIVE_EVAL_CONTEXT"] != "off"
    nonisolated static let models = ProcessInfo.processInfo.environment["CURSIVE_EVAL_MODELS"]
        .map { Set($0.split(separator: ",").map(String.init)) }

    nonisolated static let steps = 32
    nonisolated static let classes = FUTOSwipeDecoder.maxKeys + 1
    nonisolated static let ranksKept = 10

    struct Score: Codable {
        var set: String
        var model: String
        /// `isolated` or `context`.
        var mode: String
        var swipes: Int
        var top1: Double
        var top3: Double
        var top10: Double
        /// Top-1 over the swipes whose word the app's lexicon has, and over the rest.
        var top1KnownWords: Double
        var top1AddedWords: Double
        var addedWordSwipes: Int
        /// Error breakdown: swipes per rank of the target (0 = top choice … 9; 10 = not in the
        /// top 10). Ranks 1–2 are ranking or ambiguity misses, which context can fix; 10 means
        /// the encoder (or the lexicon) lost the word.
        var rankCounts: [Int]
        /// Top-1 by target length in letters (1…12, 13 = longer), and the swipes per length.
        var top1ByLength: [Double]
        var swipesByLength: [Int]
        var encodeMillisecondsPerSwipe: Double?
        var searchMillisecondsPerSwipe: Double
    }

    @Test(.enabled(if: directory != nil))
    func modelsThroughTheAppsBeamSearch() throws {
        let root = try URL(fileURLWithPath: #require(Self.directory))
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try Self.lexiconFile.map { path in
            let words = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t")
                return fields.count >= 2 ? Double(fields[1]).map { LexiconBuilder.Word(spelling: String(fields[0]), count: $0) } : nil
            }
            print("EVAL lexicon: \(words.count) words from \(path)")
            return try #require(Lexicon(data: LexiconBuilder.build(words)))
        } ?? #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let futo = try #require(FUTOSwipeDecoder(
            encoderPath: appex.appending(path: "honorable_sturgeon_fp32.pte").path, lexicon: lexicon, contextModel: nil
        ))
        let contextModel: (any ContextScorer)? = try Self.scoresContext ? Self.ngramFile.map { path in
            let model = try #require(NGramModel(contentsOf: URL(fileURLWithPath: path), lexicon: lexicon))
            print("EVAL context model: n-grams from \(path), \(model.vocabularySize) words")
            return model
        } ?? #require(ContextLanguageModel(
            modelPath: appex.appending(path: "chosen_planarian_context_lm.pte").path,
            vocabularyPath: appex.appending(path: "chosen_planarian_vocab.txt").path
        )) : nil
        var scores: [Score] = []
        let sets = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { FileManager.default.fileExists(atPath: root.appending(path: "\($0)/meta.json").path) }
            .filter { Self.sets?.contains($0) ?? ($0 != "swipe1-dev") }
            .sorted()
        #expect(!sets.isEmpty, "no evaluation sets: run `python -m cursive_train.evalset export`")
        for name in sets {
            scores += try evaluate(
                set: root.appending(path: name), name: name, lexicon: lexicon, futo: futo, contextModel: contextModel
            )
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let results = root.appending(path: "results")
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(scores).write(to: results.appending(path: "\(stamp).json"))
    }

    private struct Meta: Decodable {
        var count: Int
        var letters: String
    }

    private func evaluate(
        set folder: URL, name: String, lexicon: Lexicon, futo: FUTOSwipeDecoder, contextModel: (any ContextScorer)?
    ) throws -> [Score] {
        let meta = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: folder.appending(path: "meta.json")))
        let count = min(meta.count, Self.limit ?? meta.count)
        let words = try String(contentsOf: folder.appending(path: "words.txt"), encoding: .utf8)
            .split(separator: "\n").prefix(count).map(String.init)
        let targets = try words.map { try #require(LexiconFormat.key(for: $0)) }

        // Targets the lexicon lacks become searchable through an extra lexicon.
        let missing = Set(words.filter { lexicon.lookup($0).isEmpty })
        let extra = missing.isEmpty ? nil : try Lexicon(data: LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) }, fixedFrequency: 0
        ))
        print("EVAL \(name): \(count) swipes, \(Set(words).count) distinct words, \(missing.count) added to the lexicon")

        // Key slot k is letters[k]; the beam search needs each a–z letter's slot.
        var letterClass = [Int?](repeating: nil, count: LexiconFormat.alphabetSize)
        for (slot, letter) in meta.letters.enumerated() {
            if let key = LexiconFormat.key(for: String(letter)), key.count == 1 {
                letterClass[Int(key[0])] = slot
            }
        }
        let searcher = Searcher(lexicon: lexicon, extra: extra, letterClass: letterClass, targets: targets)
        let added = words.map { missing.contains($0) }

        // The words before each target, as the keyboard would read them before the cursor.
        var context: (any ContextScorer, [[String]])?
        if let contextModel {
            let lines = try String(contentsOf: folder.appending(path: "context.txt"), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false).prefix(count)
            #expect(lines.count == count, "context.txt is shorter than the set: export it again")
            let contexts = lines.map { SwipeContext.words(before: $0.isEmpty ? "" : $0 + " ") }
            let usable = contexts.count { contextModel.canUse($0) }
            print("EVAL \(name): context usable by the context model for \(usable) of \(count) swipes")
            context = (contextModel, contexts)
        }

        var scores: [Score] = []
        if Self.models?.contains("futo") ?? true {
            scores += try futoScores(folder: folder, name: name, count: count, letterClass: letterClass,
                                     futo: futo, searcher: searcher, added: added, context: context)
        }
        let emissionFiles = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("emissions-") && $0.hasSuffix(".f32") }.sorted()
        for file in emissionFiles {
            let model = String(file.dropFirst("emissions-".count).dropLast(".f32".count))
            guard Self.models?.contains(model) ?? true else { continue }
            let data = try Data(contentsOf: folder.appending(path: file), options: .alwaysMapped)
            let size = Self.steps * Self.classes
            #expect(data.count >= count * size * 4, "\(file) is shorter than the set")
            scores += modeScores(set: name, model: model, count: count, searcher: searcher, added: added,
                                 context: context, encode: nil) { index in
                data.withUnsafeBytes { raw in
                    Array(raw.bindMemory(to: Float.self)[(index * size) ..< ((index + 1) * size)])
                }
            }
        }
        return scores
    }

    private func futoScores(
        folder: URL, name: String, count: Int, letterClass: [Int?], futo: FUTOSwipeDecoder, searcher: Searcher,
        added: [Bool], context: (any ContextScorer, [[String]])?
    ) throws -> [Score] {
        let points = try Data(contentsOf: folder.appending(path: "points.f32"), options: .alwaysMapped)
        let keyData = try Data(contentsOf: folder.appending(path: "keys.f32"))
        let maskData = try Data(contentsOf: folder.appending(path: "mask.u8"))
        let centres = keyData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let mask = maskData.map { $0 != 0 }
        let inputs = FUTOSwipeDecoder.KeyInputs(
            centres: centres, mask: mask, letterClass: letterClass,
            letterCentres: [SIMD2<Double>?](repeating: nil, count: LexiconFormat.alphabetSize)
        )
        let pointFloats = 2 * FUTOSwipeDecoder.pointCount

        // Encode serially (ExecuTorch's module isn't thread-safe), then search in parallel.
        var emissions: [[Float]] = []
        emissions.reserveCapacity(count)
        let encodeStart = ProcessInfo.processInfo.systemUptime
        for index in 0 ..< count {
            let features = points.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self)[(index * pointFloats) ..< ((index + 1) * pointFloats)])
            }
            let output = try #require(futo.encoderLock.withLock { futo.runEncoder(features, inputs) })
            #expect(output.steps == Self.steps && output.classes == Self.classes)
            emissions.append(output.logProbs)
        }
        let encodeSeconds = ProcessInfo.processInfo.systemUptime - encodeStart
        let encoded = emissions
        return modeScores(set: name, model: "futo", count: count, searcher: searcher, added: added,
                          context: context, encode: encodeSeconds) { encoded[$0] }
    }

    /// Isolated, then (with a context model) in context, from the same emissions.
    private func modeScores(
        set: String, model: String, count: Int, searcher: Searcher, added: [Bool],
        context: (any ContextScorer, [[String]])?, encode: Double?,
        emissions: @escaping @Sendable (Int) -> [Float]
    ) -> [Score] {
        var start = ProcessInfo.processInfo.systemUptime
        let isolated = searcher.candidates(count: count, usesContext: nil, emissions: emissions)
        let ranks = isolated.indices.map { searcher.rank(isolated[$0], target: searcher.targets[$0]) }
        var shownCount: [[UInt8]: Int] = [:]
        for index in isolated.indices where Self.shown.contains(searcher.targets[index]) {
            let target = searcher.targets[index]
            guard shownCount[target, default: 0] < 3 else { continue }
            shownCount[target, default: 0] += 1
            let top = isolated[index].sorted { $0.score > $1.score }.prefix(5)
                .map { String(format: "%@ %.2f (ctc %.2f, f %d)", $0.spelling, $0.score, $0.ctcLogProb, Int($0.frequency)) }
            print("EVAL show \(set) \(model) #\(index) rank \(ranks[index]): \(top.joined(separator: ", "))")
        }
        var scores = [score(set: set, model: model, mode: "isolated", ranks: ranks, added: added, encode: encode,
                            search: ProcessInfo.processInfo.systemUptime - start,
                            lengths: searcher.targets.map(\.count))]
        guard let (contextModel, contexts) = context else { return scores }

        // As `FUTOSwipeDecoder.decode`: context settings only where the model can use the
        // context, then the context model's term added and the candidates re-sorted (serially:
        // the model isn't thread-safe).
        start = ProcessInfo.processInfo.systemUptime
        let usesContext = contexts.map { contextModel.canUse($0) }
        var found = searcher.candidates(count: count, usesContext: usesContext, emissions: emissions)
        let alpha = Self.alpha ?? CTCBeamSearch.Parameters.withContextModel.alpha
        for index in found.indices where usesContext[index] && !found[index].isEmpty {
            guard let logProbs = contextModel.scores(
                of: found[index].map(\.spelling), after: contexts[index]
            ) else { continue }
            for slot in found[index].indices {
                found[index][slot].score += alpha * ContextLanguageModel.swipeScore(Double(logProbs[slot]))
            }
        }
        let contextRanks = found.indices.map { searcher.rank(found[$0], target: searcher.targets[$0]) }
        scores.append(score(set: set, model: model, mode: "context", ranks: contextRanks, added: added, encode: nil,
                            search: ProcessInfo.processInfo.systemUptime - start, lengths: searcher.targets.map(\.count)))
        return scores
    }

    private func score(
        set: String, model: String, mode: String, ranks: [Int], added: [Bool], encode: Double?, search: Double,
        lengths: [Int]
    ) -> Score {
        let count = Double(max(ranks.count, 1))
        func top(_ k: Int) -> Double {
            Double(ranks.count { $0 < k }) / count * 100
        }
        func top1(added wanted: Bool) -> Double {
            let picked = zip(ranks, added).filter { $0.1 == wanted }
            return Double(picked.count { $0.0 == 0 }) / Double(max(picked.count, 1)) * 100
        }
        // Per-swipe ranks for analysis in Python (`cursive_train.errors`): one byte each.
        if let directory = Self.directory {
            let file = URL(fileURLWithPath: directory).appending(path: "\(set)/ranks-\(model)-\(mode).u8")
            try? Data(ranks.map { UInt8(min($0, Self.ranksKept)) }).write(to: file)
        }
        var rankCounts = [Int](repeating: 0, count: Self.ranksKept + 1)
        for rank in ranks {
            rankCounts[min(rank, Self.ranksKept)] += 1
        }
        var byLength = [Int](repeating: 0, count: 14)
        var rightByLength = [Int](repeating: 0, count: 14)
        for (rank, length) in zip(ranks, lengths) {
            let bucket = min(length, 13)
            byLength[bucket] += 1
            rightByLength[bucket] += rank == 0 ? 1 : 0
        }
        let top1ByLength = (1 ... 13).map { Double(rightByLength[$0]) / Double(max(byLength[$0], 1)) * 100 }
        let score = Score(
            set: set, model: model, mode: mode, swipes: ranks.count, top1: top(1), top3: top(3), top10: top(10),
            top1KnownWords: top1(added: false), top1AddedWords: top1(added: true), addedWordSwipes: added.count { $0 },
            rankCounts: rankCounts, top1ByLength: top1ByLength, swipesByLength: Array(byLength[1...]),
            encodeMillisecondsPerSwipe: encode.map { $0 * 1000 / count }, searchMillisecondsPerSwipe: search * 1000 / count
        )
        print(String(
            format: "EVAL %@ %@ %@: %d swipes, top-1 %.2f %%, top-3 %.2f %%, top-10 %.2f %%; top-1 known words %.2f %%, "
                + "added words %.2f %% (%d swipes)%@, search %.2f ms/swipe (wall, parallel)",
            set, model, mode, ranks.count, score.top1, score.top3, score.top10, score.top1KnownWords, score.top1AddedWords,
            score.addedWordSwipes,
            encode.map { String(format: ", encoder %.2f ms/swipe", $0 * 1000 / count) } ?? "", score.searchMillisecondsPerSwipe
        ))
        let misses = Double(max(ranks.count - rankCounts[0], 1))
        print(String(
            format: "EVAL %@ %@ %@ misses: %d; ranked 2–3 %.1f %%, 4–10 %.1f %%, not in top 10 %.1f %%",
            set, model, mode, ranks.count - rankCounts[0], Double(rankCounts[1] + rankCounts[2]) / misses * 100,
            Double(rankCounts[3 ..< Self.ranksKept].reduce(0, +)) / misses * 100,
            Double(rankCounts[Self.ranksKept]) / misses * 100
        ))
        return score
    }
}

/// Runs the keyboard's beam search over many swipes in parallel; `rank` reports where each
/// target lands (0 = top choice, `ranksKept` = not in the top 10).
private nonisolated struct Searcher: Sendable {
    let lexicon: Lexicon
    let extra: Lexicon?
    let letterClass: [Int?]
    let targets: [[UInt8]]

    /// Per swipe, the keyboard's candidates before the context model's term (best
    /// `FUTOSwipeDecoder.searchLimit`). `usesContext[i]`: search with the context settings.
    func candidates(
        count: Int, usesContext: [Bool]?, emissions: @escaping @Sendable (Int) -> [Float]
    ) -> [[CTCBeamSearch.Candidate]] {
        let box = ResultBox<[CTCBeamSearch.Candidate]>(count: count, initial: [])
        DispatchQueue.concurrentPerform(iterations: count) { index in
            box.set(index, candidates(emissions(index), context: usesContext?[index] ?? false))
        }
        return box.values
    }

    func candidates(_ logProbs: [Float], context: Bool) -> [CTCBeamSearch.Candidate] {
        // As `FUTOSwipeDecoder.decode`: the context settings keep the keyboard's tweaks.
        var parameters: CTCBeamSearch.Parameters =
            context && SwipeModelEvaluationTests.contextSearchSettings != "encoder" ? .withContextModel : .encoderOnly
        parameters.doubleLetterPenalty = CTCBeamSearch.Parameters.encoderOnly.doubleLetterPenalty
        parameters.capitalizedPenalty = CTCBeamSearch.Parameters.encoderOnly.capitalizedPenalty
        if SwipeModelEvaluationTests.plainSearch {
            parameters.doubleLetterPenalty = nil
            parameters.capitalizedPenalty = 0
        }
        let steps = SwipeModelEvaluationTests.steps
        let classes = SwipeModelEvaluationTests.classes
        var candidates = CTCBeamSearch(lexicon: lexicon, parameters: parameters).search(
            logProbs: logProbs, steps: steps, classes: classes, letterClass: letterClass,
            blankClass: classes - 1, limit: FUTOSwipeDecoder.searchLimit
        )
        if let extra {
            candidates += CTCBeamSearch(lexicon: extra, parameters: parameters).search(
                logProbs: logProbs, steps: steps, classes: classes, letterClass: letterClass,
                blankClass: classes - 1, limit: FUTOSwipeDecoder.searchLimit
            )
        }
        candidates.sort { $0.score > $1.score }
        return Array(candidates.prefix(FUTOSwipeDecoder.searchLimit))
    }

    func rank(_ candidates: [CTCBeamSearch.Candidate], target: [UInt8]) -> Int {
        // Spellings that type the same ("Hill", "hill"; "don't", "dont") count once.
        var seen: [[UInt8]] = []
        for candidate in candidates.sorted(by: { $0.score > $1.score }) {
            guard let key = LexiconFormat.key(for: candidate.spelling), !seen.contains(key) else { continue }
            if key == target {
                return seen.count
            }
            seen.append(key)
            if seen.count == SwipeModelEvaluationTests.ranksKept {
                break
            }
        }
        return SwipeModelEvaluationTests.ranksKept
    }
}

private final nonisolated class ResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var values: [Value]

    init(count: Int, initial: Value) {
        values = [Value](repeating: initial, count: count)
    }

    func set(_ index: Int, _ value: Value) {
        lock.withLock { values[index] = value }
    }
}

/// A context model the harness can score with: FUTO's, or our n-gram table.
protocol ContextScorer {
    /// Whether the model can use this context (the keyboard falls back to encoder-only otherwise).
    func canUse(_ context: [String]) -> Bool
    func scores(of candidates: [String], after context: [String]) -> [Float]?
}

extension ContextLanguageModel: ContextScorer {
    func canUse(_ context: [String]) -> Bool {
        !tokens(for: context).isEmpty
    }

    func scores(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }
}

extension NGramModel: ContextScorer {
    /// Every context, a sentence start included (`<s>`). `CURSIVE_EVAL_NGRAM_START=off`: like
    /// FUTO's, only with at least one word before.
    func canUse(_ context: [String]) -> Bool {
        ProcessInfo.processInfo.environment["CURSIVE_EVAL_NGRAM_START"] != "off" || !context.isEmpty
    }

    func scores(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }
}
