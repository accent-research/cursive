@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The iPad's split keyboard (user, 2026-11-14): the swipe model reads keys and paths as if
/// the halves were still together, so a swipe across the gap is an ordinary swipe.
@MainActor
struct SplitKeyboardTests {
    private func view(width: CGFloat) -> KeyboardView {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.padKeyWidth = .split
        view.frame = CGRect(x: 0, y: 0, width: width, height: 230)
        view.layoutIfNeeded()
        return view
    }

    @Test(arguments: [810.0, 1080, 1376])
    func theModelSeesTheKeysTogether(_ width: Double) throws {
        let view = view(width: width)
        #expect(view.splitShift != nil)
        let keys = view.swipeKeys()
        let t = try #require(keys.first { $0.label == "t" })
        let y = try #require(keys.first { $0.label == "y" })
        let r = try #require(keys.first { $0.label == "r" })
        // On screen t and y are a gap apart; to the model they're neighbours like r and t.
        let pitch = (t.frame.midX - r.frame.midX) * width
        #expect(abs((y.frame.midX - t.frame.midX) * width - pitch) < 1)
        // And all of it fits the block the halves came from.
        let span = (keys.map(\.frame.maxX).max()! - keys.map(\.frame.minX).min()!) * width
        #expect(span <= KeyboardView.splitBlockWidth)
    }

    @Test func aPathAcrossTheGapIsUnsplit() throws {
        let view = view(width: 1080)
        let t = try #require(view.keyViews.joined().first { $0.spec.action == .character("t") })
        let y = try #require(view.keyViews.joined().first { $0.spec.action == .character("y") })
        let path = view.normalizedPath([(t.center, 0), (CGPoint(x: 540, y: t.center.y), 0.05), (y.center, 0.1)], startTime: 0)
        let xs = path.points.map { $0.x * 1080 }
        // Increasing, and the gap's middle maps between the two keys.
        #expect(xs[0] < xs[1] && xs[1] < xs[2])
        #expect(xs[2] - xs[0] < 60)
    }

    @Test func notSplitOnAScreenTooNarrowForAGap() {
        let view = view(width: 480)
        #expect(view.splitShift == nil)
    }
}
