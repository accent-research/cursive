@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Retunes the word search's constants for the keyboard as it ships: our encoder (the bundled
/// Core ML model), the template term and the n-gram table, all as `SwipeDecoderEngine` scores
/// them (user, 2026-11-22). The 2026-11-14 retune used the Python search, which has no template
/// term, and its dev gain didn't hold on the test sets.
///
/// Skipped unless the test runner gets `CURSIVE_TUNE_DIR` (`training/data/eval`):
///
///     TEST_RUNNER_CURSIVE_TUNE_DIR=$PWD/training/data/eval xcodebuild test … \
///         -only-testing:CursiveTests/SwipeSearchTuningTests
///
/// Coordinate search: each round scales every constant up and down by `step`; a change is kept
/// only if it raises top-1 on the first half of swipe-1 dev by at least `minGain` points and
/// doesn't lower it on the second half (the 2026-11-14 lesson: dev noise). The step halves when a
/// round keeps nothing. Then the test sets (swipe-1 test, KASROZ, ClearFlow) are scored once,
/// shipped constants against tuned. Printed as `TUNE` lines; written to
/// `<dir>/results/tune-<UTC time>.json`. `CURSIVE_TUNE_ROUNDS` (default 6), `CURSIVE_TUNE_LIMIT`
/// (first N swipes of each set, for a quick try).
struct SwipeSearchTuningTests {
    nonisolated static let directory = ProcessInfo.processInfo.environment["CURSIVE_TUNE_DIR"]
    nonisolated static let rounds = ProcessInfo.processInfo.environment["CURSIVE_TUNE_ROUNDS"].flatMap { Int($0) } ?? 6
    nonisolated static let limit = ProcessInfo.processInfo.environment["CURSIVE_TUNE_LIMIT"].flatMap { Int($0) }
    static let minGain = 0.05

    /// Everything the search's score depends on.
    struct Knobs: Codable, Equatable, Sendable {
        var gamma: Double
        var lambda: Double
        var beta: Double
        var alpha: Double
        var gammaPrune: Double
        var betaPrune: Double
        var double: Double
        var capitalized: Double
        /// Scales the template term (`SwipeTemplate`'s weights).
        var template: Double

        static let shipped: Knobs = {
            let shipped = CTCBeamSearch.Parameters.withContextModel
            return Knobs(
                gamma: shipped.gamma, lambda: shipped.lambda, beta: shipped.beta, alpha: shipped.alpha,
                gammaPrune: shipped.gammaPrune, betaPrune: shipped.betaPrune,
                double: Double(shipped.doubleLetterPenalty ?? 0), capitalized: shipped.capitalizedPenalty, template: 1
            )
        }()

        static let names = [
            \Knobs.gamma, \.lambda, \.beta, \.alpha, \.gammaPrune, \.betaPrune, \.double, \.capitalized, \.template,
        ]
        static let labels = [
            "gamma", "lambda", "beta", "alpha", "gammaPrune", "betaPrune", "double", "capitalized", "template",
        ]

        var parameters: CTCBeamSearch.Parameters {
            var parameters = CTCBeamSearch.Parameters(
                gamma: gamma, lambda: lambda, beta: beta, alpha: alpha, gammaPrune: gammaPrune, betaPrune: betaPrune
            )
            parameters.doubleLetterPenalty = Float(double)
            parameters.capitalizedPenalty = capitalized
            return parameters
        }
    }

    /// One set, encoded once.
    struct Prepared: Sendable {
        let name: String
        let emissions: [[Float]]
        let targets: [[UInt8]]
        let contexts: [[String]]
        let geometries: [SwipeTemplate.Geometry?]
        let searcher: Searcher

        func slice(_ range: Range<Int>, name: String) -> Prepared {
            Prepared(
                name: name, emissions: Array(emissions[range]), targets: Array(targets[range]),
                contexts: Array(contexts[range]), geometries: Array(geometries[range]),
                searcher: Searcher(
                    lexicon: searcher.lexicon, extra: searcher.extra, letterClass: searcher.letterClass,
                    targets: Array(targets[range])
                )
            )
        }
    }

    @Test(.enabled(if: directory != nil), .timeLimit(.minutes(600)))
    func retuneTheSearch() throws {
        let root = try URL(fileURLWithPath: #require(Self.directory))
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let model = try #require(NGramModel(contentsOf: appex.appending(path: "en-US.ngram"), lexicon: lexicon))
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let dev = try prepare("swipe1-dev", root: root, lexicon: lexicon, model: model, engine: engine)
        let half = dev.emissions.count / 2
        let tune = dev.slice(0 ..< half, name: "dev-a")
        let check = dev.slice(half ..< dev.emissions.count, name: "dev-b")

        let search = coordinateSearch(tune: tune, check: check, model: model)
        let (best, bestA, bestB, history) = (search.best, search.devA, search.devB, search.history)
        print("TUNE best: \(best)")

        // The test sets, once: shipped against tuned.
        var report: [String: [String: Double]] = [:]
        for name in ["swipe1-test", "kasroz", "clearflow"] {
            let set = try prepare(name, root: root, lexicon: lexicon, model: model, engine: engine)
            let shipped = top1(set, .shipped, model: model)
            let tuned = top1(set, best, model: model)
            report[name] = ["shipped": shipped, "tuned": tuned]
            let line = "TUNE test %@: shipped %.2f %%, tuned %.2f %% (%+.2f)"
            print(String(format: line, name, shipped, tuned, tuned - shipped))
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let out: [String: Any] = [
            "best": try JSONSerialization.jsonObject(with: JSONEncoder().encode(best)),
            "shipped": try JSONSerialization.jsonObject(with: JSONEncoder().encode(Knobs.shipped)),
            "dev": ["a": bestA, "b": bestB], "test": report, "history": history,
        ]
        let results = root.appending(path: "results")
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
            .write(to: results.appending(path: "tune-\(stamp).json"))
    }

    /// The coordinate search (see the type's comment): the best knobs, their two dev scores and
    /// a line per trial.
    struct SearchResult {
        var best: Knobs
        var devA: Double
        var devB: Double
        var history: [[String: String]]
    }

    func coordinateSearch(tune: Prepared, check: Prepared, model: NGramModel) -> SearchResult {
        var best = Knobs.shipped
        var bestA = top1(tune, best, model: model)
        var bestB = top1(check, best, model: model)
        print(String(format: "TUNE start: dev-a %.2f %%, dev-b %.2f %%", bestA, bestB))
        var step = 0.25
        var history: [[String: String]] = []
        for round in 0 ..< Self.rounds {
            var kept = false
            for (path, label) in zip(Knobs.names, Knobs.labels) {
                for factor in [1 + step, 1 - step] {
                    var trial = best
                    trial[keyPath: path] *= factor
                    let a = top1(tune, trial, model: model)
                    let value = trial[keyPath: path]
                    var line = String(format: "TUNE round %d %@ %.4f: dev-a %.2f %%", round, label, value, a)
                    var keep = false
                    if a >= bestA + Self.minGain {
                        let b = top1(check, trial, model: model)
                        line += String(format: ", dev-b %.2f %%", b)
                        keep = b >= bestB
                        if keep {
                            (best, bestA, bestB) = (trial, a, b)
                            line += " kept"
                        }
                    }
                    print(line)
                    history.append(["round": "\(round)", "knob": label, "line": line])
                    if keep {
                        kept = true
                        break
                    }
                }
            }
            if !kept {
                step /= 2
            }
        }
        return SearchResult(best: best, devA: bestA, devB: bestB, history: history)
    }

    /// Top-1 in context, scored as `SwipeDecoderEngine.run` does: the search, the template term,
    /// then the context model's term.
    func top1(_ set: Prepared, _ knobs: Knobs, model: NGramModel) -> Double {
        let parameters = knobs.parameters
        let count = set.emissions.count
        let box = ResultBox<[CTCBeamSearch.Candidate]>(count: count, initial: [])
        DispatchQueue.concurrentPerform(iterations: count) { index in
            var found = search(set.emissions[index], searcher: set.searcher, parameters: parameters)
            if let geometry = set.geometries[index] {
                for slot in found.indices {
                    found[slot].score += knobs.template * (geometry.term(for: found[slot].spelling) ?? 0)
                }
            }
            box.set(index, found)
        }
        // The context model isn't thread-safe: its term is added serially.
        var right = 0
        for index in 0 ..< count {
            var found = box.values[index]
            if !found.isEmpty, let logProbs = model.scores(of: found.map(\.spelling), after: set.contexts[index]) {
                for slot in found.indices {
                    found[slot].score += knobs.alpha * ContextScore.swipeScore(Double(logProbs[slot]))
                }
            }
            right += set.searcher.rank(found, target: set.targets[index]) == 0 ? 1 : 0
        }
        return Double(right) / Double(max(count, 1)) * 100
    }

    func search(
        _ logProbs: [Float], searcher: Searcher, parameters: CTCBeamSearch.Parameters
    ) -> [CTCBeamSearch.Candidate] {
        let steps = SwipeModelEvaluationTests.steps, classes = SwipeModelEvaluationTests.classes
        let output = EncoderOutput(logProbs: logProbs, steps: steps, classes: classes)
        var found = CTCBeamSearch(lexicon: searcher.lexicon, parameters: parameters).search(
            output, letterClass: searcher.letterClass, blankClass: classes - 1, limit: SwipeDecoderEngine.searchLimit
        )
        if let extra = searcher.extra {
            found += CTCBeamSearch(lexicon: extra, parameters: parameters).search(
                output, letterClass: searcher.letterClass, blankClass: classes - 1,
                limit: SwipeDecoderEngine.searchLimit
            )
        }
        found.sort { $0.score > $1.score }
        return Array(found.prefix(SwipeDecoderEngine.searchLimit))
    }

    func prepare(
        _ name: String, root: URL, lexicon: Lexicon, model: NGramModel, engine: SwipeDecoderEngine
    ) throws -> Prepared {
        let folder = root.appending(path: name)
        let meta = try JSONDecoder().decode(
            SwipeModelEvaluationTests.Meta.self, from: Data(contentsOf: folder.appending(path: "meta.json"))
        )
        let count = min(meta.count, Self.limit ?? meta.count)
        let words = try String(contentsOf: folder.appending(path: "words.txt"), encoding: .utf8)
            .split(separator: "\n").prefix(count).map(String.init)
        let targets = try words.map { try #require(LexiconFormat.key(for: $0)) }
        let missing = Set(words.filter { lexicon.lookup($0).isEmpty })
        let extra = missing.isEmpty ? nil : try Lexicon(data: LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) }, fixedFrequency: 0
        ))
        let letterClass = SwipeModelEvaluationTests.letterClasses(meta.letters)
        let contexts = try SwipeModelEvaluationTests.contexts(folder: folder, name: name, count: count, model: model)
        let geometries = try SwipeModelEvaluationTests.geometries(
            folder: folder, count: count, letterClass: letterClass
        )

        // The bundled encoder, as the keyboard runs it (serially: one encoder).
        let points = try Data(contentsOf: folder.appending(path: "points.f32"), options: .alwaysMapped)
        let centres = try Data(contentsOf: folder.appending(path: "keys.f32")).withUnsafeBytes {
            Array($0.bindMemory(to: Float.self))
        }
        let mask = try Data(contentsOf: folder.appending(path: "mask.u8")).map { $0 != 0 }
        let inputs = SwipeDecoderEngine.KeyInputs(centres: centres, mask: mask, letterClass: letterClass)
        let pointFloats = 2 * SwipeDecoderEngine.pointCount
        var emissions: [[Float]] = []
        emissions.reserveCapacity(count)
        for index in 0 ..< count {
            let features = points.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self)[(index * pointFloats) ..< ((index + 1) * pointFloats)])
            }
            let output = try #require(engine.encoderLock.withLock { engine.runEncoder(features, inputs) })
            emissions.append(output.logProbs)
        }
        print("TUNE \(name): \(count) swipes encoded, \(missing.count) words added to the lexicon")
        return Prepared(
            name: name, emissions: emissions, targets: targets, contexts: contexts, geometries: geometries,
            searcher: Searcher(lexicon: lexicon, extra: extra, letterClass: letterClass, targets: targets)
        )
    }
}
