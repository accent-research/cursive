@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Beam search subtree frequency look-ahead under a tight beam.
@MainActor
struct SwipeEndpointAndBeamTests {
    // MARK: - Frequency look-ahead

    /// Five steps, 27 classes (a–z, blank): 'q' slightly beats 'w' at step 0, then "world"'s
    /// letters follow at -0.05 each; everything else is -20.
    private static func logProbs() -> [Float] {
        var rows = (0 ..< 5).map { _ in [Float](repeating: -20, count: 27) }
        rows[0][16] = -0.5 // q
        rows[0][22] = -1.5 // w
        rows[1][14] = -0.05 // o
        rows[2][17] = -0.05 // r
        rows[3][11] = -0.05 // l
        rows[4][3] = -0.05 // d
        return rows.flatMap { $0 }
    }

    private func lexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "qwert", count: 1),
            .init(spelling: "world", count: 1_000_000),
        ])
        return try #require(Lexicon(data: data))
    }

    private func search(_ lexicon: Lexicon, lookahead: Bool) -> [CTCBeamSearch.Candidate] {
        var parameters = CTCBeamSearch.Parameters.encoderOnly
        parameters.beamWidth = 1
        parameters.usesFrequencyLookahead = lookahead
        return CTCBeamSearch(lexicon: lexicon, parameters: parameters).search(
            EncoderOutput(logProbs: Self.logProbs(), steps: 5, classes: 27),
            letterClass: Array(0 ..< 26), blankClass: 26, limit: 5
        )
    }

    /// With a beam of one, 'q' beating 'w' at step 0 kills "world" unless the look-ahead scores
    /// the subtree's best frequency: "world" is a million times more common than "qwert".
    @Test func frequencyLookaheadKeepsHighFrequencyWordAliveUnderTightBeam() throws {
        #expect(CTCBeamSearch.Parameters.encoderOnly.lookaheadLambda == 0.0264)
        let lexicon = try lexicon()
        let without = search(lexicon, lookahead: false)
        #expect(!without.contains { $0.spelling == "world" }, "'q' beat 'w' at step 0 without look-ahead")
        let with = search(lexicon, lookahead: true)
        #expect(with.first?.spelling == "world")
    }
}
