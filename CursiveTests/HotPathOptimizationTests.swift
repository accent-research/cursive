import CoreGraphics
import CoreML
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit tests verifying correctness and equivalence of the §3.2 hot-path optimizations:
/// ASCII `LexiconFormat.key`, sorted `Lexicon.child` & UTF-8 `entryIndex`, `TrieEditWalker`,
/// upper-bound neural LM pruning, incremental `UserUnigramTable`, stride/float16 `MLMultiArray`
/// reading, and incremental `SwipeTrailView` Catmull–Rom caching.
struct HotPathOptimizationTests {
    // MARK: - LexiconFormat.key & Lexicon fast paths

    @Test func asciiAndUnicodeLexiconKeysMatchExpected() {
        #expect(LexiconFormat.key(for: "hello") == [7, 4, 11, 11, 14])
        #expect(LexiconFormat.key(for: "HeLLo") == [7, 4, 11, 11, 14])
        #expect(LexiconFormat.key(for: "don't") == [3, 14, 13, 19])
        #expect(LexiconFormat.key(for: "don’t") == [3, 14, 13, 19])
        #expect(LexiconFormat.key(for: "built-in") == [1, 20, 8, 11, 19, 8, 13])
        #expect(LexiconFormat.key(for: "U.S.A.") == [20, 18, 0])
        #expect(LexiconFormat.key(for: "") == nil)
        #expect(LexiconFormat.key(for: "'-.") == nil)
        #expect(LexiconFormat.key(for: "abc123") == nil)
        #expect(LexiconFormat.key(for: "hello world") == nil)
        #expect(LexiconFormat.key(for: "café") == [2, 0, 5, 4])
        #expect(LexiconFormat.key(for: "Straße") == [18, 19, 17, 0, 18, 18, 4])
        #expect(LexiconFormat.key(for: "æther") == [0, 4, 19, 7, 4, 17])
        #expect(LexiconFormat.key(for: "œuvre") == [14, 4, 20, 21, 17, 4])
    }

    @Test func lexiconChildEarlyExitAndEntryIndexUTF8FastPath() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "Hill", count: 500),
            .init(spelling: "hill", count: 400),
            .init(spelling: "don't", count: 300),
            .init(spelling: "don’t", count: 250),
            .init(spelling: "café", count: 200),
            .init(spelling: "zebra", count: 100),
            .init(spelling: "apple", count: 600),
        ])
        let lexicon = try #require(Lexicon(data: data))

        // Sorted child lookup: present and absent letters across the alphabet.
        #expect(lexicon.child(of: Lexicon.root, letter: 0) != nil) // a
        #expect(lexicon.child(of: Lexicon.root, letter: 1) == nil) // b (early exit)
        #expect(lexicon.child(of: Lexicon.root, letter: 25) != nil) // z

        // entryIndex(ofLowercased:): ASCII fast path and non-ASCII fallback.
        let hillIndex = try #require(lexicon.entryIndex(ofLowercased: "hill"))
        #expect(lexicon.entryIndex(ofLowercased: "HILL") == hillIndex)
        #expect(lexicon.spelling(atEntry: hillIndex) == "Hill")

        let dontIndex = try #require(lexicon.entryIndex(ofLowercased: "don't"))
        #expect(lexicon.entryIndex(ofLowercased: "DON’T") == dontIndex)

        let cafeIndex = try #require(lexicon.entryIndex(ofLowercased: "café"))
        #expect(lexicon.entryIndex(ofLowercased: "Café") == cafeIndex)
        #expect(lexicon.entryIndex(ofLowercased: "missing") == nil)
    }

    // MARK: - TrieEditWalker parity

    @Test func trieEditWalkerMatchesAllEditModesAndNearMiss() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "space", count: 1000),
            .init(spelling: "cadet", count: 800),
            .init(spelling: "cart", count: 700),
            .init(spelling: "carry", count: 600),
            .init(spelling: "misspellings", count: 900),
            .init(spelling: "don't", count: 950),
            .init(spelling: "the", count: 1000),
            .init(spelling: "they", count: 900),
            .init(spelling: "a", count: 1000),
            .init(spelling: "RareName", count: 1000),
        ])
        let lexicon = try #require(Lexicon(data: data))

        // Exact key (punctuation only, penalty 0).
        let dontKey = try #require(LexiconFormat.key(for: "dont"))
        let dontCandidates = TypingSuggestions.correctionCandidates(for: dontKey, lexicons: [lexicon])
        #expect(dontCandidates["don't"]?.penalty == TypingSuggestions.punctuationPenalty)

        // Two neighbour slips ("spaxr" -> "space", penalty 70).
        let spaxrKey = try #require(LexiconFormat.key(for: "spaxr"))
        let spaxrCandidates = TypingSuggestions.correctionCandidates(for: spaxrKey, lexicons: [lexicon])
        #expect(spaxrCandidates["space"]?.penalty == TypingSuggestions.twoSlipPenalty)
        #expect(LearnedWords.isNearMiss("spaxr", lexicon: lexicon))

        // slipsOnly excludes 2-slip and indels, keeps 1-slip and swap.
        #expect(TypingSuggestions.correctionCandidates(for: spaxrKey, lexicons: [lexicon], slipsOnly: true).isEmpty)
        let tehKey = try #require(LexiconFormat.key(for: "teh"))
        let tehSlips = TypingSuggestions.correctionCandidates(for: tehKey, lexicons: [lexicon], slipsOnly: true)
        #expect(tehSlips["the"]?.penalty == TypingSuggestions.neighbourSlipPenalty)

        // Single slip vs deletion vs 2-slip ranking ("cadrt" -> cadet 25, cart 50, carry 70).
        let cadrtKey = try #require(LexiconFormat.key(for: "cadrt"))
        let cadrt = TypingSuggestions.correctionCandidates(for: cadrtKey, lexicons: [lexicon])
        #expect(cadrt["cadet"]?.penalty == TypingSuggestions.neighbourSlipPenalty)
        #expect(cadrt["cart"]?.penalty == TypingSuggestions.editPenalty)
        #expect(cadrt["carry"]?.penalty == TypingSuggestions.twoSlipPenalty)

        // Edit + slip ("mispellibgs" -> "misspellings", penalty 75) only when addsSlipToEdit is true.
        let mispellibgsKey = try #require(LexiconFormat.key(for: "mispellibgs"))
        let withoutEditSlip = TypingSuggestions.correctionCandidates(
            for: mispellibgsKey, lexicons: [lexicon], addsSlipToEdit: false
        )
        #expect(withoutEditSlip["misspellings"] == nil)
        let withEditSlip = TypingSuggestions.correctionCandidates(
            for: mispellibgsKey, lexicons: [lexicon], addsSlipToEdit: true
        )
        #expect(
            withEditSlip["misspellings"]?.penalty
                == TypingSuggestions.editPenalty + TypingSuggestions.neighbourSlipPenalty
        )

        // Trailing insertion ("the" -> "they", penalty 50).
        let theKey = try #require(LexiconFormat.key(for: "the"))
        let theCandidates = TypingSuggestions.correctionCandidates(for: theKey, lexicons: [lexicon])
        #expect(theCandidates["they"]?.penalty == TypingSuggestions.editPenalty)

        // Capitalised dictionary word does not make a near-miss in LearnedWords.
        #expect(!LearnedWords.isNearMiss("RareNane", lexicon: lexicon))
    }

    // MARK: - Upper-bound neural LM pruning

    @Test func retroactiveUpperBoundPruningMatchesExactAndSkipsHopelessCandidates() throws {
        var words: [LexiconBuilder.Word] = [
            .init(spelling: "home", count: 900),
            .init(spelling: "hope", count: 850),
            .init(spelling: "hole", count: 800),
        ]
        // Add many distant 1-edit/2-slip neighbours of "hoke" with poor base scores.
        let skip: Set<Character> = ["m", "p", "l", "k"]
        for letter in "abcdefghijklmnopqrstuvwxyz" where !skip.contains(letter) {
            words.append(.init(spelling: "ho\(letter)e", count: 100))
        }
        let lexicon = try #require(Lexicon(data: try LexiconBuilder.build(words)))

        let baseScores: [String: Float] = ["home": -3.0, "hope": -5.5, "hole": -7.0]
        let nextScores: [String: Float] = ["home": -1.0, "hope": -6.0, "hole": -8.0]
        let ngramNext: [String: Float] = ["home": -2.0, "hope": -8.0, "hole": -10.0]

        let unpruned = CountingBoundedModel(
            baseScores: baseScores, nextScores: nextScores, ngramNextScores: ngramNext, useUpperBounds: false
        )
        let pruned = CountingBoundedModel(
            baseScores: baseScores, nextScores: nextScores, ngramNextScores: ngramNext, useUpperBounds: true
        )

        let exactResult = Autocorrection.retroactiveCorrection(
            for: "hoke", lexicons: [lexicon], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false }, demotionPenalty: { _ in 0 },
            learnedUses: { _ in 0 }, atSentenceStart: false,
            before: ["go"], next: "now", model: unpruned
        )
        let prunedResult = Autocorrection.retroactiveCorrection(
            for: "hoke", lexicons: [lexicon], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false }, demotionPenalty: { _ in 0 },
            learnedUses: { _ in 0 }, atSentenceStart: false,
            before: ["go"], next: "now", model: pruned
        )

        #expect(exactResult == "home")
        #expect(prunedResult == exactResult)
        #expect(pruned.followingCalls < unpruned.followingCalls)
        #expect(pruned.followingCalls <= 4)
    }

    // MARK: - Incremental UserUnigramTable

    @Test func incrementalUserUnigramTableMatchesFullRebuild() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "apple", count: 500),
            .init(spelling: "banana", count: 400),
        ])
        let lexicon = try #require(Lexicon(data: data))
        let personal: Set<String> = ["Zelda", "apple"]

        var counts: [String: Int] = ["apple": 3, "banana": 1, "Quux": 1]
        var incremental = UserUnigramTable(learnedCounts: counts, personalWords: personal, lexicon: lexicon)

        func apply(_ spelling: String, to newCount: Int) {
            if newCount > 0 {
                counts[spelling] = newCount
            } else {
                counts.removeValue(forKey: spelling)
            }
            incremental.update(
                spelling: spelling, learnedCount: newCount,
                isPersonal: personal.contains(spelling), lexicon: lexicon
            )
            let rebuilt = UserUnigramTable(learnedCounts: counts, personalWords: personal, lexicon: lexicon)
            #expect(incremental == rebuilt, "mismatch after updating \(spelling) -> \(newCount)")
        }

        // Known word increment, OOV promotion across threshold, casing variant competition, removal.
        apply("banana", to: 5)
        apply("Quux", to: LearnedWords.newWordThreshold)
        apply("quux", to: LearnedWords.newWordThreshold)
        apply("Apple", to: 10)
        apply("banana", to: 0)
        apply("Quux", to: 0)
        apply("quux", to: 0)
        apply("Zelda", to: 4)
        apply("Zelda", to: 0) // stays at personal floor
    }

    // MARK: - MLMultiArray stride / float16 safety

    @Test func readFloatsHandlesFloat32Float16DoubleAndStridedLayouts() throws {
        let expected: [Float] = [-1.5, -0.25, 0.0, 2.5, -4.0, 1.0]

        // Contiguous Float32
        let f32 = try MLMultiArray(shape: [1, 6], dataType: .float32)
        for (index, value) in expected.enumerated() {
            f32[index] = NSNumber(value: value)
        }
        #expect(NeuralContextModel.readFloats(from: f32) == expected)

        // Contiguous Float16
        let f16 = try MLMultiArray(shape: [6], dataType: .float16)
        for (index, value) in expected.enumerated() {
            f16[index] = NSNumber(value: value)
        }
        #expect(NeuralContextModel.readFloats(from: f16) == expected)

        // Contiguous Double
        let f64 = try MLMultiArray(shape: [2, 3], dataType: .double)
        for (index, value) in expected.enumerated() {
            f64[index] = NSNumber(value: value)
        }
        #expect(NeuralContextModel.readFloats(from: f64) == expected)

        // Non-contiguous strided Float32: shape [2, 3], strides [8, 2] (padded row and column strides).
        var backing = [Float](repeating: -999, count: 16)
        for row in 0 ..< 2 {
            for col in 0 ..< 3 {
                backing[row * 8 + col * 2] = expected[row * 3 + col]
            }
        }
        try backing.withUnsafeMutableBytes { raw in
            let ptr = try #require(raw.baseAddress)
            let strided = try MLMultiArray(
                dataPointer: ptr, shape: [2, 3], dataType: .float32, strides: [8, 2]
            )
            #expect(NeuralContextModel.readFloats(from: strided) == expected)
        }
    }

    // MARK: - Incremental SwipeTrailView spline caching

    @MainActor
    @Test func incrementalTrailSegmentsMatchBatchSmoothedCurve() {
        let view = SwipeTrailView(color: .yellow)
        view.fadeDuration = 1.0
        let points: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 0, y: 0), 10.0),
            (CGPoint(x: 40, y: 10), 10.05),
            (CGPoint(x: 90, y: 60), 10.10),
            (CGPoint(x: 140, y: 20), 10.15),
            (CGPoint(x: 200, y: 80), 10.20),
        ]
        // Feed points incrementally across separate `add` calls.
        view.add([points[0]], newStroke: true)
        for point in points.dropFirst() {
            view.add([point])
        }
        let now: TimeInterval = 10.25
        let incremental = view.segments(at: now)
        let smoothed = SwipeTrailView.smoothed(points, step: SwipeTrailView.curveStep)
        let expected: [SwipeTrailView.Segment] = (1 ..< smoothed.count).compactMap { index in
            let life = 1 - (now - smoothed[index].1) / view.fadeDuration
            guard life > 0 else { return nil }
            return SwipeTrailView.Segment(
                start: smoothed[index - 1].0, end: smoothed[index].0, life: CGFloat(min(life, 1))
            )
        }
        #expect(incremental == expected)
        view.clear()
    }
}

private final class CountingBoundedModel: ContextModel, @unchecked Sendable {
    let baseScores: [String: Float]
    let nextScores: [String: Float]
    let ngramNextScores: [String: Float]
    let useUpperBounds: Bool
    private let lock = NSLock()
    private var followingCallCount = 0

    init(
        baseScores: [String: Float],
        nextScores: [String: Float],
        ngramNextScores: [String: Float],
        useUpperBounds: Bool
    ) {
        self.baseScores = baseScores
        self.nextScores = nextScores
        self.ngramNextScores = ngramNextScores
        self.useUpperBounds = useUpperBounds
    }

    var followingCalls: Int {
        lock.withLock { followingCallCount }
    }

    func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        if context.count > 1, let prev = context.last {
            lock.withLock { followingCallCount += 1 }
            return candidates.map { _ in nextScores[prev] ?? -12 }
        }
        return candidates.map { baseScores[$0] ?? -10 }
    }

    func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }

    func predictions(after _: [String], limit _: Int) -> [String] { [] }

    func fastUpperBoundLogProbability(of _: String, after context: [String]) -> (upper: Float, fallback: Float)? {
        guard useUpperBounds, let prev = context.last else { return nil }
        let ngram = ngramNextScores[prev] ?? -12
        // Weight 0.7: upper bound = 0.3 * ngram (assuming neural <= 0).
        return (upper: max(ngram, 0.3 * ngram), fallback: ngram)
    }
}
