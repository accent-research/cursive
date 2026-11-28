@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Swiping on the number pad (user, 2026-11-26: "only registering numbers at the beginning,
/// end, and at a knee. Taps can fill in the rest."): keys crossed in a straight line don't
/// type, and a digit doesn't repeat in one swipe.
@MainActor
struct DigitSwipeTests {
    final class Recorder: KeyboardViewDelegate {
        var typed = ""
        var swipes = 0
        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            if case let .character(char) = action { typed += char }
        }

        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe _: SwipePath, candidates _: [String]) {
            swipes += 1
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }
    }

    let finger = NSObject()

    /// Swipes through the centres of `keys` (straight lines between them) on an iPhone-sized
    /// number pad; returns what was typed.
    private func swipe(_ keys: String, decimal: String? = nil) throws -> Recorder {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 216)
        view.showDigits(decimal: decimal)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        let centres = try keys.map { char in
            try #require(view.keyViews.joined().first { $0.spec.action == .character(String(char)) }).center
        }
        let firstKey = try #require(keys.first)
        let first = try #require(view.keyViews.joined().first { $0.spec.action == .character(String(firstKey)) })
        view.beginSwipeTracking(id: ObjectIdentifier(finger), at: centres[0], time: 0, on: first)
        var time: TimeInterval = 0
        for (from, to) in zip(centres, centres.dropFirst()) {
            for step in 1...20 {
                let t = CGFloat(step) / 20
                time += 0.005
                _ = view.trackSwipe([(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), time)])
            }
        }
        let tracking = try #require(view.swipeTracking)
        #expect(tracking.isSwiping)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
        return recorder
    }

    @Test func aStraightLineTypesOnlyItsEnds() throws {
        let typed = try swipe("13").typed
        #expect(typed == "13", "2 is crossed, not typed")
        #expect(try swipe("17").typed == "17")
        #expect(try swipe("19").typed == "19")
    }

    @Test func eachKneeTypes() throws {
        #expect(try swipe("153").typed == "153")
        #expect(try swipe("1739").typed == "1739")
        #expect(try swipe("2580").typed == "20", "a straight line down the middle column")
        #expect(try swipe("5260").typed == "5260")
    }

    @Test func goingBackTypesTheTurningKey() throws {
        #expect(try swipe("131").typed == "131")
    }

    @Test func theDecimalKeySwipesToo() throws {
        #expect(try swipe("7.", decimal: ".").typed == "7.")
        #expect(try swipe("14").typed == "14", "one key down")
    }

    @Test func noWordIsDecoded() throws {
        #expect(try swipe("153").swipes == 0)
    }

    /// A wobble smaller than half a key isn't a knee.
    @Test func aSmallWobbleIsNotAKnee() {
        var points: [CGPoint] = []
        for x in stride(from: 0.0, through: 300, by: 2) {
            points.append(CGPoint(x: x, y: x.truncatingRemainder(dividingBy: 20) < 10 ? 0 : 3))
        }
        #expect(DigitSwipe.knees(in: points, radius: 25).isEmpty)
    }

    @Test func aRightAngleIsOneKnee() {
        let points = (0...50).map { CGPoint(x: Double($0) * 2, y: 0) }
            + (1...50).map { CGPoint(x: 100, y: Double($0) * 2) }
        let knees = DigitSwipe.knees(in: points, radius: 25)
        #expect(knees.count == 1)
        #expect(knees.first.map { hypot($0.x - 100, $0.y) < 8 } == true)
    }
}
