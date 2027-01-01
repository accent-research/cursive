@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Unit tests for Roadmap §4 Priority 1 (spatial space-bar top-edge motor scoring and dual-side
/// multi-slip split candidates in `Autocorrection+Splits.swift`).
struct SpatialSplitTests {
    private static func exactCentresContext(for word: String) -> TapContext {
        let centres = LetterLayout.qwerty.keyCentres
        let points = word.lowercased().compactMap(\.asciiValue).map { centres[Int($0 - 97)] }
        return TapContext(points: points, keyCentres: centres)
    }

    private static func testLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "the", count: 1_000_000),
            .init(spelling: "with", count: 500_000),
            .init(spelling: "plan", count: 80_000),
            .init(spelling: "agree", count: 60_000),
            .init(spelling: "rare", count: 1),
        ])
        return try #require(Lexicon(data: data))
    }

    @Test func exactCentreTapsPreserveDiscreteSplitScores() throws {
        let lexicon = try Self.testLexicon()
        for typed in ["withbthe", "withbthr"] {
            let baseline = Autocorrection.splitReadings(
                typed, lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                allowSloppySplit: true, tapContext: nil
            )
            let exact = Autocorrection.splitReadings(
                typed, lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                allowSloppySplit: true, tapContext: Self.exactCentresContext(for: typed)
            )
            #expect(baseline.count == exact.count)
            let byText = Dictionary(uniqueKeysWithValues: baseline.map { ($0.text, $0.channel) })
            for reading in exact {
                #expect(byText[reading.text] == reading.channel)
            }
        }
    }

    @Test func lowSpaceSeamTapLiftsSpaceSlipAndRescuesDualSlipRunOn() throws {
        let lexicon = try Self.testLexicon()
        let centres = LetterLayout.qwerty.keyCentres
        func point(_ char: Character) -> TapPoint {
            centres[Int((char.asciiValue ?? 97) - 97)]
        }
        func blend(_ first: Character, _ second: Character, t: Float) -> TapPoint {
            let a = point(first), b = point(second)
            return TapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + 0.14)
        }

        // "wuthbthr" where 'u' landed near the u/i boundary, 'b' landed low near the space-bar
        // seam (y = 2.62), and 'r' landed near the r/e boundary.
        let lowSeamPoints: [TapPoint] = [
            point("w"), blend("u", "i", t: 0.45), point("t"), point("h"),
            TapPoint(x: point("b").x, y: 2.62),
            point("t"), point("h"), blend("r", "e", t: 0.45),
        ]
        let lowSeamContext = TapContext(points: lowSeamPoints, keyCentres: centres)

        var highRowPoints = lowSeamPoints
        highRowPoints[4] = TapPoint(x: point("b").x, y: 1.75)
        let highRowContext = TapContext(points: highRowPoints, keyCentres: centres)

        let lowReadings = Autocorrection.splitReadings(
            "wuthbthr", lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
            allowSloppySplit: true, tapContext: lowSeamContext
        )
        let highReadings = Autocorrection.splitReadings(
            "wuthbthr", lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
            allowSloppySplit: true, tapContext: highRowContext
        )
        let freq: (String) -> Float? = { lexicon.lookup($0).map { Float($0.frequency) }.max() }
        let lowDiscrete = Autocorrection.sloppySpaceSplits(
            of: Array("wuthbthr"), tapContext: lowSeamContext, frequency: freq)
        let highDiscrete = Autocorrection.sloppySpaceSplits(
            of: Array("wuthbthr"), tapContext: highRowContext, frequency: freq)
        #expect(lowDiscrete.contains { $0.left == "with" && $0.right == "the" })
        #expect(!highDiscrete.contains { $0.left == "with" && $0.right == "the" })

        let lowSplit = try #require(lowReadings.first { $0.text == "with the" })
        if let highSplit = highReadings.first(where: { $0.text == "with the" }) {
            #expect(lowSplit.channel > highSplit.channel)
        }
        #expect(lowSplit.channel > Autocorrection.ChannelModel.standard.sloppySpaceSlipCost)

        // End-to-end noisyChannelCorrection rescues "wuthbthr" -> "with the" in context.
        let rescued = Autocorrection.noisyChannelCorrection(
            for: "wuthbthr", lexicons: [lexicon], strength: .balanced,
            isUserWord: { _ in false }, isDemoted: { _ in false }, learnedUses: { _ in 0 },
            atSentenceStart: false,
            contextLogProbabilities: { words in words.map { $0 == "with" ? -2.2 : -8.0 } },
            pairLogProbability: { first, second in (first == "with" && second == "the") ? -1.1 : -8.0 },
            tapContext: lowSeamContext
        )
        #expect(rescued == "with the")
    }
}
