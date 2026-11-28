import CoreGraphics

/// Swiping on the number pad (user, 2026-11-26: "only registering numbers at the beginning,
/// end, and at a knee. Taps can fill in the rest."). A number has no dictionary to tell which
/// crossed keys were meant, so only the keys where the swipe starts, turns sharply, and ends
/// count; keys crossed in a straight line don't, and a digit can't repeat in one swipe.
enum DigitSwipe {
    /// A turn sharper than this is a knee.
    static let kneeAngle: CGFloat = .pi * 50 / 180
    /// Spacing of the resampled path, in points.
    static let step: CGFloat = 3

    /// Where the path turns sharply. `radius` is how far either side of a point the turn is
    /// measured over (about half a key), so wobbles smaller than that don't count.
    static func knees(in points: [CGPoint], radius: CGFloat) -> [CGPoint] {
        let path = resampled(points)
        let span = max(1, Int((radius / step).rounded()))
        guard path.count > 2 * span else { return [] }
        var knees: [CGPoint] = []
        var best: (angle: CGFloat, point: CGPoint)?
        for index in span..<(path.count - span) {
            let angle = turn(path[index - span], path[index], path[index + span])
            if angle > kneeAngle {
                if angle > best?.angle ?? 0 { best = (angle, path[index]) }
            } else if let found = best {
                knees.append(found.point)
                best = nil
            }
        }
        if let found = best { knees.append(found.point) }
        return knees
    }

    /// The keys a swipe types: its start, each knee, its end, with a key repeated back to
    /// back counted once. `key` gives the character under a point, nil for other keys.
    static func characters(
        in points: [CGPoint], radius: CGFloat, key: (CGPoint) -> String?
    ) -> [String] {
        guard let first = points.first, let last = points.last else { return [] }
        var typed: [String] = []
        for point in [first] + knees(in: points, radius: radius) + [last] {
            guard let char = key(point), char != typed.last else { continue }
            typed.append(char)
        }
        return typed
    }

    /// The angle between the directions into and out of `middle` (0 straight on, π reversing).
    private static func turn(_ before: CGPoint, _ middle: CGPoint, _ after: CGPoint) -> CGFloat {
        let (inX, inY) = (middle.x - before.x, middle.y - before.y)
        let (outX, outY) = (after.x - middle.x, after.y - middle.y)
        return abs(atan2(inX * outY - inY * outX, inX * outX + inY * outY))
    }

    /// The path with points every `step` along it, so the turn is measured over distance,
    /// not over however many touch samples arrived.
    private static func resampled(_ points: [CGPoint]) -> [CGPoint] {
        guard var previous = points.first else { return [] }
        var out = [previous]
        var carried: CGFloat = 0
        for point in points.dropFirst() {
            var segment = hypot(point.x - previous.x, point.y - previous.y)
            while carried + segment >= step {
                let t = (step - carried) / segment
                previous = CGPoint(
                    x: previous.x + (point.x - previous.x) * t, y: previous.y + (point.y - previous.y) * t
                )
                out.append(previous)
                segment = hypot(point.x - previous.x, point.y - previous.y)
                carried = 0
            }
            carried += segment
            previous = point
        }
        return out
    }
}
