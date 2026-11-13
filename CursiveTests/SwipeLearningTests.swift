@testable import CursiveKeyboardKit
import Foundation
import Testing

struct SwipeLearningTests {
    // MARK: - Samples

    private func candidate(_ spelling: String, length: Int, ctc: Double, frequency: UInt8 = 100)
        -> SwipeSample.Candidate
    {
        SwipeSample.Candidate(
            spelling: spelling, frequency: frequency, keyLength: length, ctcLogProb: ctc, adjustment: 0,
            contextLogProb: nil
        )
    }

    private func sample(_ candidates: [SwipeSample.Candidate], label: Int, at seconds: Double) -> SwipeSample {
        SwipeSample(
            date: Date(timeIntervalSince1970: seconds), usedContext: false, candidates: candidates, label: label,
            emissions: SwipeSample.pack([-1, -2]), steps: 1, points: SwipeSample.pack([0.5, 0.25])
        )
    }

    @Test func floatsPackAsHalfPrecision() {
        let values: [Float] = [0, -1.5, 0.25, -.infinity, -14.0625]
        #expect(SwipeSample.pack(values).count == 10)
        #expect(SwipeSample.unpack(SwipeSample.pack(values)) == values)
    }

    @Test func replayedScoreMatchesTheBeamSearch() throws {
        let words: [(String, Double)] = [("cat", 100), ("cart", 50), ("car", 80)]
        let data = try LexiconBuilder.build(words.map { LexiconBuilder.Word(spelling: $0.0, count: $0.1) })
        let lexicon = try #require(Lexicon(data: data))
        var logProbs: [Float] = []
        for label in "c_a_r_t" {
            var row = [Float](repeating: log(0.01), count: 27)
            row[label == "_" ? 26 : Int((label.asciiValue ?? 97) - 97)] = log(0.9)
            logProbs += row
        }
        for parameters in [CTCBeamSearch.Parameters.encoderOnly, .withContextModel] {
            let found = CTCBeamSearch(lexicon: lexicon, parameters: parameters).search(
                logProbs: logProbs, steps: 7, classes: 27, letterClass: Array(0 ..< 26), blankClass: 26, limit: 5
            )
            #expect(!found.isEmpty)
            for result in found {
                let replay = SwipeSample.Candidate(
                    spelling: result.spelling, frequency: result.frequency, keyLength: result.keyLength,
                    ctcLogProb: result.ctcLogProb, adjustment: 0, contextLogProb: nil
                )
                let score = replay.score(with: SwipeWeights(parameters), usingContext: false)
                #expect(abs(score - result.score) < 1e-9, "\(result.spelling)")
            }
        }
    }

    @Test func deletedSwipeIsFoundByItsPosition() {
        let position = SwipeSample.position(before: "The quick ")
        #expect(position == "The quick")
        #expect(SwipeSample.text("The quick ", endsAt: position)) // "Brian" deleted
        #expect(SwipeSample.text("The quick", endsAt: position)) // and the space
        #expect(!SwipeSample.text("The quick Bri", endsAt: position)) // only partly
        #expect(!SwipeSample.text("The qui", endsAt: position)) // deleted past it
        // At the start of the field.
        let start = SwipeSample.position(before: "")
        #expect(SwipeSample.text("", endsAt: start))
        #expect(!SwipeSample.text("Bri", endsAt: start))
        #expect(SwipeSample.position(before: String(repeating: "a", count: 40) + " ").count == 24)
    }

    @Test func contextTermCountsOnlyWithContext() {
        var word = candidate("the", length: 3, ctc: -2)
        word.contextLogProb = -4
        let weights = SwipeWeights.withContextModel
        let without = word.score(with: weights, usingContext: false)
        #expect(abs(word.score(with: weights, usingContext: true) - (without - 4 * weights.alpha)) < 1e-12)
    }

    // MARK: - Tuning

    /// Long words the user meant that FUTO's weights lose to a short one, mixed with short
    /// words that weighting length too much would lose.
    private func lengthBiasedSamples(count: Int) -> [SwipeSample] {
        (0 ..< count).map { index in
            if index.isMultiple(of: 2) {
                sample(
                    [candidate("short", length: 4, ctc: -5), candidate("longer", length: 6, ctc: -12)],
                    label: 1,
                    at: Double(index)
                )
            } else {
                sample(
                    [candidate("tiny", length: 4, ctc: -5), candidate("lengthy", length: 6, ctc: -16)],
                    label: 0,
                    at: Double(index)
                )
            }
        }
    }

    @Test func tuningFixesASystematicMistake() throws {
        let samples = lengthBiasedSamples(count: 150)
        // FUTO's weights get only the short words right.
        #expect(samples.count(where: { $0.best(with: .encoderOnly) == $0.label }) == 75)

        let result = SwipeTuner.tune(samples)
        #expect(result.withContext == nil)
        #expect(result.encoderOnlyCount == 150)
        #expect(result.withContextCount == 0)
        let outcome = try #require(result.encoderOnly)
        #expect(outcome.trainingCount == 120)
        #expect(outcome.heldOutCount == 30)
        #expect(outcome.heldOutCorrectBefore == 15)
        #expect(outcome.heldOutCorrectAfter == 30)
        let weights = try #require(result.weights(usingContext: false))
        #expect(samples.allSatisfy { $0.best(with: weights) == $0.label })
        #expect(result.weights(usingContext: true) == nil)
    }

    @Test func defaultsStayWhenTuningDoesNotHelp() throws {
        // Every swipe already right with FUTO's weights.
        let samples = (0 ..< 120).map { index in
            sample(
                [candidate("good", length: 4, ctc: -2), candidate("bad", length: 3, ctc: -9)],
                label: 0,
                at: Double(index)
            )
        }
        let outcome = try #require(SwipeTuner.tune(samples).encoderOnly)
        #expect(outcome.weights == nil)
        #expect(outcome.heldOutCorrectBefore == outcome.heldOutCount)
    }

    @Test func noTuningUntilEnoughSwipes() {
        let result = SwipeTuner.tune(lengthBiasedSamples(count: SwipeTuner.minimumSamples - 1))
        #expect(result.encoderOnly == nil)
        #expect(result.withContext == nil)
        #expect(result.sampleCount == SwipeTuner.minimumSamples - 1)
    }

    @Test func personalWeightsReplaceOnlyTheRankingWeights() {
        let weights = SwipeWeights(gamma: 0.1, lambda: 0.02, beta: 2, alpha: 0.5)
        let applied = weights.applied(to: .withContextModel)
        #expect(SwipeWeights(applied) == weights)
        #expect(applied.gammaPrune == CTCBeamSearch.Parameters.withContextModel.gammaPrune)
        #expect(applied.betaPrune == CTCBeamSearch.Parameters.withContextModel.betaPrune)
        #expect(applied.beamWidth == CTCBeamSearch.Parameters.withContextModel.beamWidth)
    }

    // MARK: - Store

    // swiftlint:disable:next large_tuple
    private func makeStore() throws -> (SwipeSampleStore, URL, UserDefaults) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwipeLearningTests-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: "SwipeLearningTests-\(UUID())"))
        return (SwipeSampleStore(directory: folder, defaults: defaults), folder, defaults)
    }

    @Test func storeRoundTripsAndDeletes() throws {
        let (store, folder, _) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = sample([candidate("a", length: 1, ctc: -1)], label: 0, at: 1_000_000)
        let second = sample(
            [candidate("b", length: 1, ctc: -2), candidate("c", length: 1, ctc: -3)],
            label: 1,
            at: 2_000_000
        )
        #expect(store.append(first) == 1)
        #expect(store.append(second, count: 1) == 2)
        #expect(store.samples() == [first, second])
        #expect(store.lineCount() == 2)
        #expect(store.samples().last?.labelSpelling == "c")

        let tuning = SwipeTuner.Result(
            date: Date(timeIntervalSince1970: 3_000_000),
            sampleCount: 2,
            encoderOnly: nil,
            withContext: nil
        )
        store.saveTuning(tuning)
        #expect(store.tuning() == tuning)

        let excluded = try store.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        store.deleteAll()
        #expect(store.samples().isEmpty)
        #expect(store.tuning() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.samplesURL.path))
    }

    /// Each letter layout keeps its own swipes and tuning (2026-11-13).
    @Test func eachLayoutKeepsItsOwnSwipes() throws {
        let (qwerty, folder, _) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kasroz = qwerty.forLayout(.kasroz)
        let one = sample([candidate("a", length: 1, ctc: -1)], label: 0, at: 1)
        qwerty.append(one)
        qwerty.append(one)
        kasroz.append(one)
        #expect(qwerty.lineCount() == 2)
        #expect(kasroz.lineCount() == 1)
        #expect(qwerty.countsByLayout() == [.qwerty: 2, .kasroz: 1])

        qwerty.deleteAll() // QWERTY's own files only
        #expect(qwerty.lineCount() == 0)
        #expect(kasroz.lineCount() == 1)

        qwerty.append(one)
        qwerty.deleteAllLayouts()
        #expect(qwerty.countsByLayout().isEmpty)
    }

    @Test func storeDropsTheOldestWhenFull() throws {
        let (store, folder, _) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        var count = 0
        for index in 0 ..< SwipeSampleStore.pruneThreshold + 1 {
            count = store.append(
                sample([candidate("w", length: 1, ctc: -1)], label: 0, at: Double(index)),
                count: count
            )
        }
        #expect(count == SwipeSampleStore.capacity)
        let kept = store.samples()
        #expect(kept.count == SwipeSampleStore.capacity)
        #expect(kept.last?.date == Date(timeIntervalSince1970: Double(SwipeSampleStore.pruneThreshold)))
    }

    @Test func oldSwipeLogIsRemoved() throws {
        let (store, folder, defaults) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appending(path: "SwipeLog")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: old.appending(path: "swipes.jsonl"))
        defaults.set(true, forKey: "swipeLoggingEnabled")
        store.removeLegacySwipeLog()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(defaults.object(forKey: "swipeLoggingEnabled") == nil)
    }
}
