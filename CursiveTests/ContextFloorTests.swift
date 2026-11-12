@testable import CursiveKeyboardKit
import Testing

/// The context model's floor in swipe ranking (`ContextLanguageModel.swipeFloor`): it
/// can't bury a clean swipe of a common word (device data, 2026-11-11: "about" vs "Abbott").
struct ContextFloorTests {
    @Test func veryUnlikelyWordsAreScoredAtTheFloor() {
        #expect(ContextLanguageModel.swipeScore(-25.9) == ContextLanguageModel.swipeFloor)
        #expect(ContextLanguageModel.swipeScore(-3) == -3)
    }

    @Test func aCleanSwipeOfAboutBeatsAbbottAfterAnOddContext() {
        // Scores as stored for one of the phone's swipes (with-context tuned weights).
        let weights = SwipeWeights(gamma: 0, lambda: 0.0225, beta: 2.5, alpha: 0.675)
        let about = SwipeSample.Candidate(
            spelling: "about", frequency: 217, keyLength: 5, ctcLogProb: -4.41, adjustment: 1.33, contextLogProb: -25.93
        )
        let abbott = SwipeSample.Candidate(
            spelling: "Abbott", frequency: 153, keyLength: 6, ctcLogProb: -3.51, adjustment: -1.99, contextLogProb: -13.24
        )
        #expect(about.score(with: weights, usingContext: true) > abbott.score(with: weights, usingContext: true))
    }
}
