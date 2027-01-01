@testable import CursiveKeyboardKit
import Foundation
import Testing

private struct ParityFixture: Decodable {
    let beta: Double
    let cases: [ParityCase]
}

private struct ParityCandidate: Decodable {
    let word: String
    let score: Double
    let rawLM: Double?

    enum CodingKeys: String, CodingKey {
        case word, score
        case rawLM = "lm"
    }
}

private struct ParityCase: Decodable {
    let index: Int
    let letters: String
    let points: [Float]
    let keys: [Float]
    let mask: [Bool]
    let emissions: [Float]
    let candidates: [ParityCandidate]
    let pitch: Double
    let letterFeats: [Float]
    let letterMask: [Float]
    let candFeats: [Float]
    let scores: [Float]

    enum CodingKeys: String, CodingKey {
        case index, letters, points, keys, mask, emissions, candidates, pitch, scores
        case letterFeats = "letter_feats"
        case letterMask = "letter_mask"
        case candFeats = "cand_feats"
    }
}

private struct CaseResult {
    let letterDiff: Float
    let candDiff: Float
    let scoreDiff: Float
    let agreed: Bool
    let elapsedMs: Double
}

struct SwipeRerankerTests {

    @Test func forcedCTCViterbiHandlesNormalAndTooShortPaths() {
        var logProbs = [Float](repeating: -10, count: 4 * 3)
        logProbs[0 * 3 + 0] = -0.1
        logProbs[1 * 3 + 0] = -0.2
        logProbs[2 * 3 + 2] = -0.1
        logProbs[3 * 3 + 1] = -0.1
        let (spans, total) = SwipeRerankerFeatures.forcedCTCViterbi(
            logProbs: logProbs, steps: 4, classes: 3, slots: [0, 1], blank: 2
        )
        #expect(spans.count == 2)
        #expect(spans[0].peak == 0)
        #expect(spans[1].peak == 3)
        #expect(abs(total - (-0.5)) < 1e-4)

        let shortLP = [Float](repeating: -1.0, count: 2 * 3)
        let (fallbackSpans, fallbackTotal) = SwipeRerankerFeatures.forcedCTCViterbi(
            logProbs: shortLP, steps: 2, classes: 3, slots: [0, 0], blank: 2
        )
        #expect(fallbackSpans.count == 2)
        #expect(fallbackTotal == -30.0)
    }

    @Test func se2KeyPitchAndKinematicsMatchAnalyticalValues() {
        var centres = [Float](repeating: 0, count: 8)
        centres[0] = 0; centres[1] = 0
        centres[2] = 1; centres[3] = 0
        centres[4] = 0; centres[5] = 1
        centres[6] = 1; centres[7] = 1
        let pitch = SwipeRerankerFeatures.se2KeyPitch(centres: centres, mask: [true, true, true, true])
        #expect(abs(pitch - 1.0) < 1e-6)

        var feats = [Float](repeating: 0, count: 8)
        feats[0] = 0; feats[1] = 1; feats[2] = 2; feats[3] = 3
        let kin = SwipeRerankerFeatures.pathKinematics(features: feats)
        #expect(kin.relSpeed.allSatisfy { abs($0 - 1.0) < 1e-6 })
        #expect(kin.cosTurn.allSatisfy { abs($0 - 1.0) < 1e-6 })
    }

    private func evaluateCase(
        _ item: ParityCase, reranker: CoreMLSwipeReranker, beta: Double
    ) throws -> CaseResult {
        var letterClass = [Int?](repeating: nil, count: 26)
        for (slot, char) in item.letters.enumerated() {
            if let ascii = char.asciiValue, ascii >= 97, ascii <= 122 {
                letterClass[Int(ascii - 97)] = slot
            }
        }
        let pitch = SwipeRerankerFeatures.se2KeyPitch(centres: item.keys, mask: item.mask)
        #expect(abs(pitch - item.pitch) < 1e-4)
        let groups: [SwipeRerankerFeatures.CandidateInput] = item.candidates.map { cand in
            let slots = cand.word.compactMap { char -> Int? in
                guard let ascii = char.asciiValue, ascii >= 97, ascii <= 122 else { return nil }
                return letterClass[Int(ascii - 97)]
            }
            return .init(slots: slots, score: cand.score, rawLM: cand.rawLM.map(Float.init))
        }
        let start = ProcessInfo.processInfo.systemUptime
        let batch = SwipeRerankerFeatures.extractBatch(
            groups: groups, logProbs: item.emissions, steps: 32, classes: 65,
            blankClass: 64, features: item.points, centres: item.keys, mask: item.mask
        )
        let gotScores = try #require(reranker.run(
            letterFeats: batch.letterFeats, letterMask: batch.letterMask, candFeats: batch.candFeats
        ))
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - start) * 1000.0
        return compareBatch(batch, item: item, gotScores: gotScores, beta: beta, elapsedMs: elapsedMs)
    }

    private func compareBatch(
        _ batch: SwipeRerankerFeatures.ExtractedBatch,
        item: ParityCase,
        gotScores: [Float],
        beta: Double,
        elapsedMs: Double
    ) -> CaseResult {
        let count = batch.groupCount
        let letterLen = CoreMLSwipeReranker.maxLetters * CoreMLSwipeReranker.letterFeatureCount
        let candLen = CoreMLSwipeReranker.candidateFeatureCount
        var maxLetter: Float = 0
        for idx in 0 ..< (count * letterLen) {
            maxLetter = max(maxLetter, abs(batch.letterFeats[idx] - item.letterFeats[idx]))
            let maskIdx = idx / CoreMLSwipeReranker.letterFeatureCount
            #expect(batch.letterMask[maskIdx] == item.letterMask[maskIdx])
        }
        let maxCand = (0 ..< (count * candLen)).reduce(Float(0)) {
            max($0, abs(batch.candFeats[$1] - item.candFeats[$1]))
        }
        let maxScore = (0 ..< count).reduce(Float(0)) { max($0, abs(gotScores[$1] - item.scores[$1])) }
        let refBest = (0 ..< count).max {
            item.candidates[$0].score + beta * Double(item.scores[$0])
                < item.candidates[$1].score + beta * Double(item.scores[$1])
        }
        let gotBest = (0 ..< count).max {
            item.candidates[$0].score + beta * Double(gotScores[$0])
                < item.candidates[$1].score + beta * Double(gotScores[$1])
        }
        return CaseResult(
            letterDiff: maxLetter, candDiff: maxCand, scoreDiff: maxScore,
            agreed: refBest == gotBest, elapsedMs: elapsedMs
        )
    }

    @Test(.enabled(if: TestModels.rerankerURL != nil))
    func pythonToSwiftParityMatchesDumpedSwipe1Fixture() throws {
        let fixtureURL = URL(filePath: "/tmp/rerank_parity_fixture.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { return }
        let fixture = try JSONDecoder().decode(ParityFixture.self, from: Data(contentsOf: fixtureURL))
        let reranker = try #require(TestModels.sharedReranker)
        #expect(abs(reranker.beta - fixture.beta) < 1e-6)
        var maxLetterDiff: Float = 0
        var maxCandDiff: Float = 0
        var maxScoreDiff: Float = 0
        var agree = 0
        var timesMs: [Double] = []
        for item in fixture.cases {
            let res = try evaluateCase(item, reranker: reranker, beta: fixture.beta)
            maxLetterDiff = max(maxLetterDiff, res.letterDiff)
            maxCandDiff = max(maxCandDiff, res.candDiff)
            maxScoreDiff = max(maxScoreDiff, res.scoreDiff)
            if res.agreed { agree += 1 }
            timesMs.append(res.elapsedMs)
        }
        timesMs.sort()
        let p50 = timesMs[timesMs.count / 2]
        let p95 = timesMs[Int(Double(timesMs.count - 1) * 0.95)]
        let summary = String(
            format: "SwipeReranker parity (%d): letter=%.2e cand=%.2e score=%.2e agree=%d/%d p50=%.3fms p95=%.3fms",
            fixture.cases.count, maxLetterDiff, maxCandDiff, maxScoreDiff, agree, fixture.cases.count, p50, p95
        )
        print(summary)
        #expect(maxLetterDiff < 1e-3)
        #expect(maxCandDiff < 1e-3)
        #expect(maxScoreDiff < 1e-3)
        #expect(agree == fixture.cases.count)
        // Unoptimized Debug (-Onone) runs the DP loop ~5-10x slower than Release (-O);
        // keep a generous Debug ceiling here while recording Release latency separately.
        #expect(p50 < 3.0)
    }

    private func syntheticEmissions(
        alphabetSize: Int, activeSlots: [Int], steps: Int = 32
    ) -> SwipeDecoderEngine.Emissions {
        var letterClass = [Int?](repeating: nil, count: alphabetSize)
        var centres = [Float](repeating: 0, count: 64 * 2)
        var mask = [Bool](repeating: false, count: 64)
        for (idx, slot) in activeSlots.enumerated() {
            letterClass[idx] = slot
            mask[slot] = true
            centres[slot * 2] = Float(idx % 10) * 0.1
            centres[slot * 2 + 1] = Float(idx / 10) * 0.2
        }
        var features = [Float](repeating: 0, count: 128)
        for idx in 0 ..< 64 {
            features[idx] = Float(idx) / 63.0 * 0.9
            features[64 + idx] = 0.2
        }
        return SwipeDecoderEngine.Emissions(
            logProbs: [Float](repeating: -2.0, count: steps * 65),
            steps: steps,
            classes: 65,
            letterClass: letterClass,
            blankClass: 64,
            features: features,
            keyCentres: centres,
            keyMask: mask
        )
    }

    @Test(.enabled(if: TestModels.rerankerURL != nil))
    func homophonesShareExactGeometricDeltaAcrossScripts() throws {
        let reranker = try #require(TestModels.sharedReranker)
        let zhLex = try #require(Lexicon(data: LexiconBuilder.build([
            .init(spelling: "你好", count: 500, explicitKey: "nihao"),
            .init(spelling: "拟好", count: 400, explicitKey: "nihao"),
            .init(spelling: "你坏", count: 300, explicitKey: "nihai"),
        ], script: .latin)))
        let zhEngine = try #require(TestModels.engine(lexicon: zhLex, reranker: reranker))
        let emissions = syntheticEmissions(alphabetSize: 26, activeSlots: Array(0 ..< 26))
        let keyA = Array("nihao".utf8.map { $0 - 97 })
        let keyB = Array("nihai".utf8.map { $0 - 97 })
        var cands: [CTCBeamSearch.Candidate] = [
            .init(spelling: "你好", frequency: 150, ctcLogProb: -1.0, score: -1.0, key: keyA),
            .init(spelling: "拟好", frequency: 140, ctcLogProb: -1.3, score: -1.3, key: keyA),
            .init(spelling: "你坏", frequency: 130, ctcLogProb: -1.5, score: -1.5, key: keyB),
        ]
        var bases = cands.map(\.score)
        zhEngine.applyReranker(
            reranker, to: &cands, bases: &bases, rawContextScores: [-2.0, -3.0, -4.0], emissions: emissions
        )
        let delta0 = cands[0].score - (-1.0)
        let delta1 = cands[1].score - (-1.3)
        #expect(abs(delta0 - delta1) < 1e-9, "homophones sharing trie key must receive identical reranker delta")
        #expect(abs((bases[0] - (-1.0)) - delta0) < 1e-9)

        let cyrLex = try #require(Lexicon(data: LexiconBuilder.build([
            .init(spelling: "привет", count: 500),
            .init(spelling: "привед", count: 300),
        ], script: .cyrillic)))
        let cyrEngine = try #require(TestModels.engine(lexicon: cyrLex, reranker: reranker))
        let cyrEm = syntheticEmissions(
            alphabetSize: ScriptAlphabet.cyrillic.alphabetSize,
            activeSlots: Array(0 ..< ScriptAlphabet.cyrillic.alphabetSize)
        )
        var cyrCands: [CTCBeamSearch.Candidate] = [
            .init(spelling: "привет", frequency: 150, ctcLogProb: -1.0, score: -1.0),
            .init(spelling: "привед", frequency: 130, ctcLogProb: -1.4, score: -1.4),
        ]
        var cyrBases = cyrCands.map(\.score)
        cyrEngine.applyReranker(reranker, to: &cyrCands, bases: &cyrBases, rawContextScores: nil, emissions: cyrEm)
        #expect(cyrCands.allSatisfy { $0.score.isFinite })
    }

    @Test(.enabled(if: TestModels.rerankerURL != nil))
    func longCompoundsSkipRerankingAndDemotionsStayBelowCompetitor() throws {
        let reranker = try #require(TestModels.sharedReranker)
        let lex = try #require(Lexicon(data: LexiconBuilder.build([
            .init(spelling: "donaudampfschifffahrtsgesellschaft", count: 500),
            .init(spelling: "hello", count: 500),
            .init(spelling: "help", count: 500),
        ], script: .latin)))
        let engine = try #require(TestModels.engine(lexicon: lex, reranker: reranker))
        let emissions = syntheticEmissions(alphabetSize: 26, activeSlots: Array(0 ..< 26))

        var longCands: [CTCBeamSearch.Candidate] = [
            .init(spelling: "donaudampfschifffahrtsgesellschaft", frequency: 150, ctcLogProb: -1.0, score: -1.0),
            .init(spelling: "hello", frequency: 150, ctcLogProb: -1.2, score: -1.2),
        ]
        var longBases = longCands.map(\.score)
        engine.applyReranker(reranker, to: &longCands, bases: &longBases, rawContextScores: nil, emissions: emissions)
        #expect(longCands[0].score == -1.0)
        #expect(longCands[1].score == -1.2)

        var cands: [CTCBeamSearch.Candidate] = [
            .init(spelling: "help", frequency: 150, ctcLogProb: -1.0, score: -1.0),
            .init(
                spelling: "hello", frequency: 150, ctcLogProb: -1.0,
                score: -1.0 - SwipeDecoderEngine.demotedPenalty
            ),
        ]
        var bases = cands.map(\.score)
        engine.applyReranker(reranker, to: &cands, bases: &bases, rawContextScores: nil, emissions: emissions)
        #expect(cands[0].score > cands[1].score)
    }
}
