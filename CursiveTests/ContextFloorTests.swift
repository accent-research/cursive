@testable import CursiveKeyboardKit
import Testing

/// The context model's floor in swipe ranking (`ContextScore.swipeFloor`): it
/// can't bury a clean swipe of a common word (device data, 2026-11-11: "about" vs "Abbott").
struct ContextFloorTests {
    @Test func veryUnlikelyWordsAreScoredAtTheFloor() {
        #expect(ContextScore.swipeScore(-25.9) == ContextScore.swipeFloor)
        #expect(ContextScore.swipeScore(-3) == -3)
    }

    @Test func aCleanSwipeOfAboutBeatsAbbottAfterAnOddContext() {
        /// Score parts as stored for one of the phone's swipes (with-context tuned weights:
        /// γ 0, λ 0.0225, β 2.5, α 0.675), combined as `CTCBeamSearch` does.
        func score(ctc: Double, keyLength: Double, frequency: Double, adjustment: Double, context: Double) -> Double {
            ctc + 2.5 * keyLength + 0.0225 * frequency + adjustment + 0.675 * ContextScore.swipeScore(context)
        }
        let about = score(ctc: -4.41, keyLength: 5, frequency: 217, adjustment: 1.33, context: -25.93)
        let abbott = score(ctc: -3.51, keyLength: 6, frequency: 153, adjustment: -1.99, context: -13.24)
        #expect(about > abbott)
    }
}
