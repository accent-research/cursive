import CoreGraphics
@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The swipe trail's shape (`SwipeTrailView.segments(at:)`, `smoothed`, `outline`).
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
        #expect(!segments.contains { ($0.start.y < 25) != ($0.end.y < 25) }, "a segment crosses between swipes")
        #expect(segments.contains { $0.end == CGPoint(x: 100, y: 0) })
        #expect(segments.contains { $0.end == CGPoint(x: 50, y: 50) })
        view.clear()
    }

    @Test func pointsAddedDuringASwipeContinueIt() {
        let view = trail()
        view.add([(CGPoint(x: 0, y: 0), 10.0), (CGPoint(x: 10, y: 0), 10.1)], newStroke: true)
        view.add([(CGPoint(x: 20, y: 0), 10.2)])
        let segments = view.segments(at: 10.2)
        #expect(segments.first?.start == CGPoint(x: 0, y: 0))
        #expect(segments.last?.end == CGPoint(x: 20, y: 0))
        view.clear()
    }

    @Test func theTrailNarrowsBehindTheFingerAndDisappears() {
        let view = trail(fade: 0.5)
        view.add(
            [(CGPoint(x: 0, y: 0), 10.0), (CGPoint(x: 30, y: 0), 10.25), (CGPoint(x: 60, y: 0), 10.5)],
            newStroke: true
        )
        let lives = view.segments(at: 10.5).map(\.life)
        #expect(lives == lives.sorted(), "older pieces are narrower")
        #expect(lives.last == 1)
        #expect(view.segments(at: 10.8).allSatisfy { $0.start.x >= 30 }, "the oldest part has gone")
        #expect(view.segments(at: 11.1).isEmpty)
        view.clear()
    }

    @Test func aFastCornerIsDrawnAsAFineCurveWithoutOvershoot() {
        // Three points far apart, as a fast swipe reports them, turning a right angle.
        let points: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 0, y: 0), 0), (CGPoint(x: 100, y: 0), 0.02), (CGPoint(x: 100, y: 100), 0.04),
        ]
        let curve = SwipeTrailView.smoothed(points, step: SwipeTrailView.curveStep)
        #expect(curve.count > 60)
        #expect(curve.first?.0 == points[0].0)
        #expect(curve.last?.0 == points[2].0)
        #expect(curve.contains { $0.0 == points[1].0 }, "the curve passes through the reported points")
        for index in 1 ..< curve.count {
            let gap = hypot(curve[index].0.x - curve[index - 1].0.x, curve[index].0.y - curve[index - 1].0.y)
            #expect(gap <= SwipeTrailView.curveStep * 1.5)
            #expect(curve[index].1 >= curve[index - 1].1, "times run forward")
        }
        // Centripetal: no loop, and a bulge of under 8% of the leg past a right-angle corner.
        #expect(curve.allSatisfy { $0.0.x <= 108 && $0.0.y >= -8 && $0.0.x >= -1 && $0.0.y <= 101 })
    }

    /// The outline Core Animation fills (item 19): overlaps are covered once and never cancel
    /// out into holes, whichever way the finger goes, and it narrows as it fades.
    @Test func theOutlineCoversOverlapsWithoutHoles() {
        // A loop: right, down, left, then up across the first leg.
        let corners = [
            CGPoint(x: 0, y: 50),
            CGPoint(x: 100, y: 50),
            CGPoint(x: 100, y: 100),
            CGPoint(x: 50, y: 100),
            CGPoint(x: 50, y: 0),
        ]
        let segments = zip(corners, corners.dropFirst()).map {
            SwipeTrailView.Segment(start: $0.0, end: $0.1, life: 1)
        }
        let path = SwipeTrailView.outline(segments, maxWidth: 10)
        for point in [
            CGPoint(x: 25, y: 50), CGPoint(x: 100, y: 75), CGPoint(x: 75, y: 100), // each leg
            CGPoint(x: 50, y: 50), CGPoint(x: 52, y: 52), // where the legs cross
            CGPoint(x: 99, y: 51), CGPoint(x: 103, y: 47), // a corner and its rounded cap
            CGPoint(x: 0, y: 50), CGPoint(x: -4, y: 50), // the round start
        ] {
            #expect(path.contains(point, using: .winding), "\(point) is on the trail")
        }
        for point in [CGPoint(x: 25, y: 60), CGPoint(x: 75, y: 75), CGPoint(x: 107, y: 50)] {
            #expect(!path.contains(point, using: .winding), "\(point) is off the trail")
        }
        let faded = SwipeTrailView.outline([.init(start: .zero, end: CGPoint(x: 100, y: 0), life: 0.2)], maxWidth: 10)
        #expect(faded.contains(CGPoint(x: 50, y: 0.9), using: .winding))
        #expect(!faded.contains(CGPoint(x: 50, y: 1.1), using: .winding), "a fading piece is narrower")
    }
}
