@testable import CursiveKeyboardKit
import Foundation
import os
import Testing

@MainActor
@Suite(.serialized)
struct PerformanceAuditSoakedTests {
    private struct UnigramStats: Sendable {
        var unigramCalls = 0
        var unigramWords = 0
    }

    private nonisolated final class CountingPriorModel: ContextModel, @unchecked Sendable {
        private let priors: [String: Float]
        private let lock = OSAllocatedUnfairLock<UnigramStats>(initialState: UnigramStats())

        init(priors: [String: Float]) {
            self.priors = priors
        }

        var stats: UnigramStats { lock.withLock { $0 } }
        func reset() { lock.withLock { $0 = UnigramStats() } }

        func logProbabilities(of candidates: [String], after _: [String]) -> [Float] {
            candidates.map { _ in -5.0 }
        }

        func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
            logProbabilities(of: candidates, after: context)
        }

        func unigramLogProbabilities(of candidates: [String]) -> [Float?] {
            lock.withLock {
                $0.unigramCalls += 1
                $0.unigramWords += candidates.count
            }
            return candidates.map { priors[$0.lowercased()] }
        }

        func predictions(after _: [String], limit _: Int) -> [String] { [] }
    }

    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz")

    private static func word(for index: Int) -> String {
        let first = alphabet[index % 26]
        let second = alphabet[(index / 26) % 26]
        let third = alphabet[(index / 676) % 26]
        return "z\(first)\(second)\(third)w"
    }

    @Test func soakedUnigramPredictionsChunkAndCacheAcrossCalls() throws {
        var counts: [String: Int] = ["the": 9000, "and": 8000, "for": 7000]
        var priors: [String: Float] = ["the": -3.0, "and": -3.5, "for": -4.0]
        for idx in 0 ..< 2000 {
            let token = Self.word(for: idx)
            counts[token] = 2 + (idx % 500)
            if idx % 3 == 0 {
                priors[token] = -10.5
            }
        }
        let lex = try #require(Lexicon(data: try LexiconBuilder.build([
            .init(spelling: "the", count: 1000),
            .init(spelling: "and", count: 900),
            .init(spelling: "for", count: 800),
        ])))
        let table = UserUnigramTable(learnedCounts: counts, lexicon: lex)
        let chunkModel = CountingPriorModel(priors: priors)
        let chunked = table.predictions(unigramLogProbabilities: chunkModel.unigramLogProbabilities(of:), limit: 12)
        #expect(chunked.count == 12)
        #expect(!chunked.contains("the"))
        #expect(
            chunkModel.stats.unigramWords < 200,
            "queried \(chunkModel.stats.unigramWords) words instead of chunking"
        )

        let expected = counts
            .filter { $0.value >= LearnedWords.newWordThreshold && (priors[$0.key] ?? -99) < -6.2146 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .map(\.key)
        #expect(chunked == expected)

        guard let encoder = TestModels.encoder() else { return }
        let engineModel = CountingPriorModel(priors: priors)
        let engine = SwipeDecoderEngine(encoder: encoder, lexicon: lex, contextModel: engineModel)
        engine.unigramTable = table
        _ = engine.personalizedPredictions(after: ["i", "think"], demoted: [], limit: 3)
        let firstWords = engineModel.stats.unigramWords
        engineModel.reset()
        _ = engine.personalizedPredictions(after: ["we", "will"], demoted: [], limit: 3)
        let secondStats = engineModel.stats
        #expect(secondStats.unigramWords <= 12 && secondStats.unigramWords < firstWords)
        #expect(secondStats.unigramCalls <= 1)

        engine.updateLearnedCount(for: "newcacheword", to: 9999)
        engine.flush()
        let updated = engine.personalizedPredictions(after: ["we", "will"], demoted: [], limit: 3)
        #expect(updated.contains("newcacheword"))
    }

    @Test func learnedPhrasesIncrementalPairCountAndTableMatchFreshRebuild() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "phrases-inc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let phrases = LearnedPhrases(directory: dir, loadFromDisk: false)
        for _ in 0 ..< 4 { phrases.record("morning", after: "good") }
        for _ in 0 ..< 2 { phrases.record("night", after: "good") }
        phrases.record("world", after: "hello")
        #expect(phrases.pairCount == 3)
        #expect(phrases.table.hasPairs(after: "good"))
        #expect(!phrases.table.hasPairs(after: "hello"))

        phrases.record("night", after: "good")
        #expect(phrases.pairCount == 3)
        phrases.unrecord("world", after: "hello")
        #expect(phrases.pairCount == 2)
        phrases.unrecord("night", after: "good")
        phrases.forget("morning")
        #expect(phrases.pairCount == 1)

        for idx in 0 ..< LearnedPhrases.capacity + 25 {
            phrases.record(Self.word(for: idx), after: "prev")
        }
        phrases.save(inBackground: false)
        let reloaded = LearnedPhrases(directory: dir, loadFromDisk: true)
        #expect(phrases.pairCount == reloaded.pairCount)
        #expect(phrases.table == reloaded.table)
    }

    @Test func ctcBeamSearchFlatTracePreservesLatinDoubleLettersAndExplicitKeys() throws {
        let lexicon = try #require(Lexicon(data: try LexiconBuilder.build([
            .init(spelling: "hello", count: 500),
            .init(spelling: "letter", count: 500),
            .init(spelling: "你好", count: 500, explicitKey: "nihao"),
        ])))
        let letterClass: [Int?] = (0 ..< 26).map { $0 }
        let blankClass = 26
        let search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)

        func emissions(for letters: [Int]) -> EncoderOutput {
            let classes = 27
            let steps = letters.count * 2
            var probs = [Float](repeating: -20, count: steps * classes)
            for (idx, letter) in letters.enumerated() {
                probs[(idx * 2) * classes + blankClass] = -0.05
                probs[(idx * 2 + 1) * classes + letter] = -0.05
            }
            return EncoderOutput(logProbs: probs, steps: steps, classes: classes)
        }

        // Single 'l' emission still recovers double-letter "hello" via doubleLetterPenalty + trace chain.
        let helloKey: [UInt8] = [7, 4, 11, 11, 14]
        let helloEmissions = emissions(for: [7, 4, 11, 14])
        let helloOut = search.search(helloEmissions, letterClass: letterClass, blankClass: blankClass, limit: 3)
        let hello = try #require(helloOut.first { $0.spelling == "hello" })
        #expect(hello.key == helloKey)

        // Single 't' emission recovers "letter" with exact 6-byte key.
        let letterKey: [UInt8] = [11, 4, 19, 19, 4, 17]
        let letterEmissions = emissions(for: [11, 4, 19, 4, 17])
        let letterOut = search.search(letterEmissions, letterClass: letterClass, blankClass: blankClass, limit: 3)
        let letter = try #require(letterOut.first { $0.spelling == "letter" })
        #expect(letter.key == letterKey)

        // Explicit-key Hanzi entry keeps Latin trie key bytes.
        let nihaoKey: [UInt8] = [13, 8, 7, 0, 14]
        let nihaoEmissions = emissions(for: [13, 8, 7, 0, 14])
        let nihaoOut = search.search(nihaoEmissions, letterClass: letterClass, blankClass: blankClass, limit: 3)
        let nihao = try #require(nihaoOut.first { $0.spelling == "你好" })
        #expect(nihao.key == nihaoKey)
    }

    @Test func monotonicResampleMatchesPointwiseInterpolate() {
        let points: [SwipePoint] = [
            SwipePoint(x: 0.0, y: 0.0, time: 0.000),
            SwipePoint(x: 0.1, y: 0.2, time: 0.008),
            SwipePoint(x: 0.2, y: 0.4, time: 0.008), // duplicate timestamp
            SwipePoint(x: 0.5, y: 0.3, time: 0.041),
            SwipePoint(x: 0.9, y: 0.8, time: 0.123),
            SwipePoint(x: 1.0, y: 1.0, time: 0.190),
        ]
        let fast = SwipeDecoderEngine.resample(points)
        let first = points[0], last = points[points.count - 1]
        let duration = (last.time - first.time) * 1000
        let count = max(2, Int((duration / (1000.0 / 60.0)).rounded()) + 1)
        let series = (0 ..< count).map { idx in
            let time = first.time + (last.time - first.time) * Double(idx) / Double(count - 1)
            return SwipeDecoderEngine.interpolate(points, at: time)
        }
        let expected = (0 ..< SwipeDecoderEngine.pointCount).map { idx -> SwipePoint in
            let position = Double(series.count - 1) * Double(idx) / Double(SwipeDecoderEngine.pointCount - 1)
            let lower = Int(position)
            let upper = min(lower + 1, series.count - 1)
            let fraction = position - Double(lower)
            return SwipePoint(
                x: series[lower].x + (series[upper].x - series[lower].x) * fraction,
                y: series[lower].y + (series[upper].y - series[lower].y) * fraction,
                time: 0
            )
        }
        #expect(fast.count == expected.count)
        for (lhs, rhs) in zip(fast, expected) {
            #expect(abs(lhs.x - rhs.x) < 1e-12)
            #expect(abs(lhs.y - rhs.y) < 1e-12)
        }
    }
}
