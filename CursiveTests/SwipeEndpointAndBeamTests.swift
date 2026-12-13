@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The endpoint term's anisotropy (design-notes item 23, second half) and the beam search's
/// frequency look-ahead under a tight beam.
@MainActor
struct SwipeEndpointAndBeamTests {
    // MARK: - Endpoint term

    /// Along the last segment, overshoot costs less than undershoot, and both cost less than an
    /// equally distant lateral miss: the term is anisotropic around the ideal path's end.
    @Test func overshootPenalizedLessThanLateralMissAtEqualDistance() {
        let ideal = [SwipeTemplate.Point(x: 0.2, y: 0.5), SwipeTemplate.Point(x: 0.4, y: 0.5)]
        let unit = 0.1
        let exact = SwipeTemplate.endpointTerm(end: .init(x: 0.4, y: 0.5), ideal: ideal, unit: unit)
        #expect(exact == 0)
        let overshoot = SwipeTemplate.endpointTerm(end: .init(x: 0.46, y: 0.5), ideal: ideal, unit: unit)
        let undershoot = SwipeTemplate.endpointTerm(end: .init(x: 0.34, y: 0.5), ideal: ideal, unit: unit)
        let lateral = SwipeTemplate.endpointTerm(end: .init(x: 0.4, y: 0.56), ideal: ideal, unit: unit)
        #expect(overshoot > undershoot)
        #expect(undershoot > lateral)
        #expect(overshoot < 0)
    }

    /// One ideal point has no last segment, so the term falls back to plain distance times
    /// `endWeight`.
    @Test func singleKeyIdealFallsBackToIsotropicEndWeight() {
        let ideal = [SwipeTemplate.Point(x: 0.3, y: 0.5)]
        let end = SwipeTemplate.Point(x: 0.36, y: 0.5)
        let unit = 0.1
        let term = SwipeTemplate.endpointTerm(end: end, ideal: ideal, unit: unit)
        #expect(abs(term - SwipeTemplate.endWeight * 0.6) < 1e-9)
    }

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
        let lexicon = try lexicon()
        let without = search(lexicon, lookahead: false)
        #expect(!without.contains { $0.spelling == "world" }, "'q' beat 'w' at step 0 without look-ahead")
        let with = search(lexicon, lookahead: true)
        #expect(with.first?.spelling == "world")
    }
}
