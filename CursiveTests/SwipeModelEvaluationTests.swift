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
///
/// Every set's target words are searchable, as in the paper: words the app's lexicon lacks go
/// into an extra lexicon (frequency 0), searched alongside it like the personal dictionary.
/// Search settings are the keyboard's own without context (`.encoderOnly`, FUTO's tuning).
@MainActor
struct SwipeModelEvaluationTests {
    nonisolated static let directory = ProcessInfo.processInfo.environment["CURSIVE_EVAL_DIR"]
    nonisolated static let limit = ProcessInfo.processInfo.environment["CURSIVE_EVAL_LIMIT"].flatMap { Int($0) }
    /// `plain`: FUTO's search as published (strict CTC, no capitalised-word cost) instead of the
    /// keyboard's tweaks, to compare with the paper.
    nonisolated static let plainSearch = ProcessInfo.processInfo.environment["CURSIVE_EVAL_SEARCH"] == "plain"
    nonisolated static let models = ProcessInfo.processInfo.environment["CURSIVE_EVAL_MODELS"]
        .map { Set($0.split(separator: ",").map(String.init)) }

    nonisolated static let steps = 32
    nonisolated static let classes = FUTOSwipeDecoder.maxKeys + 1
    nonisolated static let ranksKept = 10

    struct Score: Codable {
        var set: String
        var model: String
        var swipes: Int
        var top1: Double
        var top3: Double
        var top10: Double
        /// Top-1 over the swipes whose word the app's lexicon has, and over the rest.
        var top1KnownWords: Double
        var top1AddedWords: Double
        var addedWordSwipes: Int
        var encodeMillisecondsPerSwipe: Double?
        var searchMillisecondsPerSwipe: Double
    }

    @Test(.enabled(if: directory != nil))
    func modelsThroughTheAppsBeamSearch() throws {
        let root = try URL(fileURLWithPath: #require(Self.directory))
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let futo = try #require(FUTOSwipeDecoder(
            encoderPath: appex.appending(path: "honorable_sturgeon_fp32.pte").path, lexicon: lexicon, contextModel: nil
        ))
        var scores: [Score] = []
        let sets = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { FileManager.default.fileExists(atPath: root.appending(path: "\($0)/meta.json").path) }
            .sorted()
        #expect(!sets.isEmpty, "no evaluation sets: run `python -m cursive_train.evalset export`")
        for name in sets {
            scores += try evaluate(set: root.appending(path: name), name: name, lexicon: lexicon, futo: futo)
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

    private func evaluate(set folder: URL, name: String, lexicon: Lexicon, futo: FUTOSwipeDecoder) throws -> [Score] {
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

        var scores: [Score] = []
        if Self.models?.contains("futo") ?? true {
            scores.append(try futoScore(folder: folder, name: name, count: count, letterClass: letterClass,
                                        futo: futo, searcher: searcher, added: added))
        }
        let emissionFiles = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("emissions-") && $0.hasSuffix(".f32") }.sorted()
        for file in emissionFiles {
            let model = String(file.dropFirst("emissions-".count).dropLast(".f32".count))
            guard Self.models?.contains(model) ?? true else { continue }
            let data = try Data(contentsOf: folder.appending(path: file), options: .alwaysMapped)
            let size = Self.steps * Self.classes
            #expect(data.count >= count * size * 4, "\(file) is shorter than the set")
            let start = ProcessInfo.processInfo.systemUptime
            let ranks = searcher.ranks(count: count) { index in
                data.withUnsafeBytes { raw in
                    Array(raw.bindMemory(to: Float.self)[(index * size) ..< ((index + 1) * size)])
                }
            }
            let seconds = ProcessInfo.processInfo.systemUptime - start
            scores.append(score(set: name, model: model, ranks: ranks, added: added, encode: nil, search: seconds))
        }
        return scores
    }

    private func futoScore(
        folder: URL, name: String, count: Int, letterClass: [Int?], futo: FUTOSwipeDecoder, searcher: Searcher,
        added: [Bool]
    ) throws -> Score {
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
        let searchStart = ProcessInfo.processInfo.systemUptime
        let encoded = emissions
        let ranks = searcher.ranks(count: count) { encoded[$0] }
        let searchSeconds = ProcessInfo.processInfo.systemUptime - searchStart
        return score(set: name, model: "futo", ranks: ranks, added: added, encode: encodeSeconds, search: searchSeconds)
    }

    private func score(
        set: String, model: String, ranks: [Int], added: [Bool], encode: Double?, search: Double
    ) -> Score {
        let count = Double(max(ranks.count, 1))
        func top(_ k: Int) -> Double {
            Double(ranks.count { $0 < k }) / count * 100
        }
        func top1(added wanted: Bool) -> Double {
            let picked = zip(ranks, added).filter { $0.1 == wanted }
            return Double(picked.count { $0.0 == 0 }) / Double(max(picked.count, 1)) * 100
        }
        let score = Score(
            set: set, model: model, swipes: ranks.count, top1: top(1), top3: top(3), top10: top(10),
            top1KnownWords: top1(added: false), top1AddedWords: top1(added: true), addedWordSwipes: added.count { $0 },
            encodeMillisecondsPerSwipe: encode.map { $0 * 1000 / count }, searchMillisecondsPerSwipe: search * 1000 / count
        )
        print(String(
            format: "EVAL %@ %@: %d swipes, top-1 %.2f %%, top-3 %.2f %%, top-10 %.2f %%; top-1 known words %.2f %%, "
                + "added words %.2f %% (%d swipes)%@, search %.2f ms/swipe (wall, parallel)",
            set, model, ranks.count, score.top1, score.top3, score.top10, score.top1KnownWords, score.top1AddedWords,
            score.addedWordSwipes,
            encode.map { String(format: ", encoder %.2f ms/swipe", $0 * 1000 / count) } ?? "", score.searchMillisecondsPerSwipe
        ))
        return score
    }
}

/// Runs the keyboard's encoder-only beam search over many swipes in parallel and reports where
/// each target lands (0 = top choice, `ranksKept` = not in the top 10).
private nonisolated struct Searcher: Sendable {
    let lexicon: Lexicon
    let extra: Lexicon?
    let letterClass: [Int?]
    let targets: [[UInt8]]

    func ranks(count: Int, emissions: @escaping @Sendable (Int) -> [Float]) -> [Int] {
        let box = RankBox(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            box.set(index, rank(emissions(index), target: targets[index]))
        }
        return box.ranks
    }

    func rank(_ logProbs: [Float], target: [UInt8]) -> Int {
        var parameters = CTCBeamSearch.Parameters.encoderOnly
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
        // Spellings that type the same ("Hill", "hill"; "don't", "dont") count once.
        var seen: [[UInt8]] = []
        for candidate in candidates {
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

private final nonisolated class RankBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var ranks: [Int]

    init(count: Int) {
        ranks = [Int](repeating: SwipeModelEvaluationTests.ranksKept, count: count)
    }

    func set(_ index: Int, _ rank: Int) {
        lock.withLock { ranks[index] = rank }
    }
}
