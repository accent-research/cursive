import CoreGraphics
@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The swipe trail's segments (`SwipeTrailView.segments(at:)`).
@MainActor
struct SwipeTrailTests {
    private func trail(fade: Double = 1) -> SwipeTrailView {
        let view = SwipeTrailView(color: .yellow)
        view.fadeDuration = fade
        return view
    }

    @Test func aNewSwipeIsNotJoinedToTheOneStillFading() {
        // User report, 2026-11-12: starting a word while the last trail faded drew a line
        // from where the last word ended to where the new one started.
        let view = trail()
        view.add([(CGPoint(x: 0, y: 0), 10.0), (CGPoint(x: 100, y: 0), 10.1)], newStroke: true)
        view.add([(CGPoint(x: 0, y: 50), 10.3), (CGPoint(x: 50, y: 50), 10.4)], newStroke: true)
        let segments = view.segments(at: 10.5)
        #expect(segments.map(\.start) == [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 50)])
        #expect(segments.map(\.end) == [CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 50)])
        view.clear()
    }

    @Test func pointsAddedDuringASwipeContinueIt() {
        let view = trail()
        view.add([(CGPoint(x: 0, y: 0), 10.0), (CGPoint(x: 10, y: 0), 10.1)], newStroke: true)
        view.add([(CGPoint(x: 20, y: 0), 10.2)])
        #expect(view.segments(at: 10.2).count == 2)
        view.clear()
    }

    @Test func segmentsFadeByTheirNewerPointAndDisappear() {
        let view = trail(fade: 0.5)
        view.add(
            [(CGPoint(x: 0, y: 0), 10.0), (CGPoint(x: 10, y: 0), 10.25), (CGPoint(x: 20, y: 0), 10.5)],
            newStroke: true
        )
        let lives = view.segments(at: 10.5).map(\.life)
        #expect(lives == [0.5, 1])
        #expect(view.segments(at: 10.8).map(\.end) == [CGPoint(x: 20, y: 0)])
        #expect(view.segments(at: 11.1).isEmpty)
        view.clear()
    }
}
