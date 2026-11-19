@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Synthesises a two-thumb word on the split keyboard, feeding `KeyboardView` the way its touch
/// handlers do: the first letter's thumb starts the word, the other lands on its first letter
/// (`joinSwipe`), and moves go to `trackOtherThumb` or `trackSwipe` as in `touchesMoved`.
/// Thumbs travel at `speed`, sampled at 120 Hz; the idle thumb wobbles up to `jitter`.
@MainActor
struct TwoThumbDriver {
    struct Scribble {
        /// The letter hunted for: the thumb arrives off it and loops before settling on it.
        var letterIndex: Int
        var radius: CGFloat
        var duration: TimeInterval
    }

    let view: KeyboardView
    let fingers: (left: ObjectIdentifier, right: ObjectIdentifier)
    var jitter: CGFloat = 0
    var scribble: Scribble?
    /// A pause on each letter before moving on (both thumbs idle).
    var dwell: TimeInterval = 0.02
    var speed: CGFloat = 700
    static let tick: TimeInterval = 1.0 / 120

    private var rng: SplitMix
    private var time: TimeInterval = 0
    private var rest: [Bool: CGPoint] = [:]
    private var wobble: [Bool: CGVector] = [:]
    private var leader = true

    init(view: KeyboardView, fingers: (ObjectIdentifier, ObjectIdentifier), seed: UInt64) {
        self.view = view
        self.fingers = fingers
        rng = SplitMix(state: seed)
    }

    private func id(_ isLeft: Bool) -> ObjectIdentifier {
        isLeft ? fingers.left : fingers.right
    }

    private static func key(_ letter: Character, in view: KeyboardView) -> KeyCapView? {
        view.keyViews.joined().first { $0.spec.action == .character(String(letter)) }
    }

    private func centre(_ letter: Character) -> CGPoint {
        Self.key(letter, in: view)?.center ?? .zero
    }

    /// Where a thumb is now: its resting point plus its wobble.
    private func position(_ isLeft: Bool) -> CGPoint {
        let point = rest[isLeft] ?? .zero
        let offset = wobble[isLeft] ?? .zero
        return CGPoint(x: point.x + offset.dx, y: point.y + offset.dy)
    }

    /// The touch handlers' dispatch for a moved finger (`KeyboardView.touchesMoved`).
    private func move(_ isLeft: Bool, to point: CGPoint) {
        let finger = id(isLeft)
        if view.swipeTracking?.others[finger] != nil || view.swipeTracking?.pendingJoin?.id == finger {
            view.trackOtherThumb(id: finger, at: point, time: time)
            if view.swipeTracking?.isSwiping == true {
                return
            }
        }
        if view.swipeTracking?.touch == finger, view.swipeTracking?.isTouchDown == true {
            _ = view.trackSwipe([(point, time)])
        }
    }

    /// One tick: the moving thumb goes to `point`, every other thumb down wobbles.
    private mutating func tick(moving: Bool?, to point: CGPoint?) {
        time += Self.tick
        if let moving, let point {
            rest[moving] = point
            wobble[moving] = .zero
            move(moving, to: point)
        }
        for side in rest.keys where side != moving && jitter > 0 {
            var offset = wobble[side] ?? .zero
            offset.dx += CGFloat(rng.uniform(-1.5 ... 1.5))
            offset.dy += CGFloat(rng.uniform(-1.5 ... 1.5))
            let length = hypot(offset.dx, offset.dy)
            if length > jitter {
                offset.dx *= jitter / length
                offset.dy *= jitter / length
            }
            wobble[side] = offset
            move(side, to: position(side))
        }
    }

    private mutating func travel(_ side: Bool, to target: CGPoint) {
        let start = position(side)
        let steps = max(2, Int((hypot(target.x - start.x, target.y - start.y) / speed / Self.tick).rounded(.up)))
        for step in 1 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            // Eased like a real stroke: slow at both ends.
            let eased = fraction * fraction * (3 - 2 * fraction)
            let point = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
            tick(moving: side, to: point)
        }
    }

    private mutating func pause(_ duration: TimeInterval) {
        for _ in 0 ..< Int((duration / Self.tick).rounded()) {
            tick(moving: nil, to: nil)
        }
    }

    /// Hunting: arrive off the key, loop around while drifting onto it.
    private mutating func hunt(_ side: Bool, for target: CGPoint, _ scribble: Scribble) {
        let off = CGPoint(x: target.x - 1.4 * scribble.radius, y: target.y + scribble.radius)
        travel(side, to: off)
        let steps = Int((scribble.duration / Self.tick).rounded())
        let loops = 3.0
        for step in 1 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let centre = CGPoint(x: off.x + (target.x - off.x) * fraction, y: off.y + (target.y - off.y) * fraction)
            let angle = 2 * .pi * loops * Double(fraction)
            tick(moving: side, to: CGPoint(
                x: centre.x + scribble.radius * (cos(angle) - 1), y: centre.y + scribble.radius * sin(angle)
            ))
        }
    }

    mutating func swipe(_ word: String) {
        let letters = Array(word)
        let view = view
        let isLeft = { (letter: Character) in
            (Self.key(letter, in: view)?.center.x ?? 0) < view.bounds.midX
        }
        let first = letters[0]
        leader = isLeft(first)
        rest[leader] = centre(first)
        guard let firstKey = Self.key(first, in: view) else { return }
        view.beginSwipeTracking(id: id(leader), at: centre(first), time: time, on: firstKey)
        pause(dwell)
        for (index, letter) in letters.enumerated().dropFirst() {
            let side = isLeft(letter)
            let target = centre(letter)
            if rest[side] == nil {
                // The other thumb's first letter: it lands there.
                time += 0.05
                rest[side] = target
                _ = view.joinSwipe(id: id(side), at: target, time: time)
            } else if let scribble, scribble.letterIndex == index {
                hunt(side, for: target, scribble)
            } else {
                travel(side, to: target)
            }
            leader = side
            pause(dwell)
        }
        // Lift: the last letter's thumb, then the other.
        time += Self.tick
        lift(leader)
        if rest[!leader] != nil {
            time += Self.tick
            lift(!leader)
        }
    }

    /// A thumb lifting as `KeyboardView.touchesEnded` handles it: a two-thumb lift, else the
    /// end of the swipe it leads.
    private func lift(_ side: Bool) {
        let finger = id(side)
        if view.liftThumb(id: finger, at: position(side), time: time) {
            return
        }
        if let tracking = view.swipeTracking, tracking.touch == finger, tracking.isSwiping {
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
        }
    }
}

/// A small seeded generator, so synthetic swipes are the same on every run.
struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func uniform(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * Double(next() >> 11) / Double(1 << 53)
    }
}
