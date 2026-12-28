import QuartzCore
import UIKit

/// Draws the finger's recent path as a tapering line that fades with age, like ink drying.
/// Points older than the fade time drop off; after the finger lifts the rest fades out.
/// Fade time, width and opacity are settings in the app (`KeyboardSettings.trail*`), and the
/// touch samples themselves can be shown as dots.
///
/// Drawn as one filled `CAShapeLayer` path (item 19, 2026-11-18): each frame builds the outline
/// (`outline`) and Core Animation fills it outside the keyboard's process. Before, `draw(_:)`
/// repainted a keyboard-sized bitmap on the main thread every frame, with a transparency layer.
final class SwipeTrailView: UIView {
    override static var layerClass: AnyClass {
        CAShapeLayer.self
    }

    fileprivate var shapeLayer: CAShapeLayer {
        // swiftlint:disable:next force_cast
        layer as! CAShapeLayer
    }

    /// Seconds a point stays visible.
    var fadeDuration: TimeInterval = KeyboardSettings.trailFadeDurationSpec.defaultValue
    /// Width at the finger, in points; it tapers to nothing.
    var maxWidth: CGFloat = KeyboardSettings.trailWidthSpec.defaultValue
    /// The trail's opacity (it narrows to nothing as it fades).
    var opacity: CGFloat = KeyboardSettings.trailOpacitySpec.defaultValue {
        didSet { shapeLayer.opacity = Float(opacity) }
    }

    var color: UIColor {
        didSet { updateColor() }
    }

    func apply(_ settings: KeyboardSettings) {
        fadeDuration = settings.trailFadeDuration
        maxWidth = settings.trailWidth
        opacity = settings.trailOpacity
    }

    fileprivate var strokes: [TrailStroke] = []
    private var displayLink: CADisplayLink?

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        // One solid shape made translucent as a whole: overlapping pieces don't add up into
        // darker beads (nonzero winding; `outline` keeps every piece wound the same way).
        shapeLayer.fillRule = .nonZero
        shapeLayer.lineWidth = 0
        shapeLayer.opacity = Float(opacity)
        updateColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.updateColor()
        }
    }

    private func updateColor() {
        shapeLayer.fillColor = color.resolvedColor(with: traitCollection).cgColor
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Adds points (in this view's coordinates) with their touch timestamps. `newStroke`: the
    /// first points of a swipe, not to be joined to an earlier swipe still fading.
    func add(_ points: [(CGPoint, TimeInterval)], newStroke: Bool = false) {
        guard !points.isEmpty else { return }
        if newStroke || strokes.isEmpty {
            strokes.append(TrailStroke())
        }
        let strokeIndex = strokes.count - 1
        for (point, time) in points {
            strokes[strokeIndex].append(point, time: time, step: Self.curveStep)
        }
        startAnimating()
    }

    func clear() {
        strokes.removeAll()
        stopAnimating()
        redraw()
    }

    func finishStroke(reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) {
        if reduceMotion {
            clear()
        }
    }

    private func startAnimating() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        let cutoff = ProcessInfo.processInfo.systemUptime - fadeDuration
        strokes.removeAll { ($0.unique.last?.1 ?? -.infinity) < cutoff }
        for index in strokes.indices {
            strokes[index].trimExpired(before: cutoff)
        }
        if strokes.isEmpty {
            stopAnimating()
        }
        redraw()
    }

    private func redraw() {
        let hasVisibleStroke = strokes.contains { $0.unique.count > 1 }
        let path = hasVisibleStroke
            ? Self.outline(segments(at: ProcessInfo.processInfo.systemUptime), maxWidth: maxWidth) : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.path = path
        CATransaction.commit()
    }

    /// The trail's outline: each segment as a round-capped piece `maxWidth · life` wide (a
    /// rectangle and a disc at its newer end, plus one at each stroke's start), all wound the
    /// same way so a nonzero fill covers overlaps once.
    static func outline(_ segments: [Segment], maxWidth: CGFloat) -> CGPath {
        let path = CGMutablePath()
        var previousEnd: CGPoint?
        for segment in segments {
            let half = maxWidth * segment.life / 2
            guard half > 0.05 else {
                previousEnd = segment.end
                continue
            }
            if previousEnd != segment.start {
                addDisc(to: path, at: segment.start, radius: half)
            }
            let dx = segment.end.x - segment.start.x
            let dy = segment.end.y - segment.start.y
            let length = hypot(dx, dy)
            if length > 0.01 {
                let normalX = -dy / length * half
                let normalY = dx / length * half
                path.move(to: CGPoint(x: segment.start.x - normalX, y: segment.start.y - normalY))
                path.addLine(to: CGPoint(x: segment.end.x - normalX, y: segment.end.y - normalY))
                path.addLine(to: CGPoint(x: segment.end.x + normalX, y: segment.end.y + normalY))
                path.addLine(to: CGPoint(x: segment.start.x + normalX, y: segment.start.y + normalY))
                path.closeSubpath()
            }
            addDisc(to: path, at: segment.end, radius: half)
            previousEnd = segment.end
        }
        return path
    }

    /// A circle wound like the rectangles (positive signed area in the path's coordinates).
    private static func addDisc(to path: CGMutablePath, at centre: CGPoint, radius: CGFloat) {
        path.move(to: CGPoint(x: centre.x + radius, y: centre.y))
        path.addArc(center: centre, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        path.closeSubpath()
    }

    /// A line segment to draw, and how much of its life is left (1 new … 0 gone).
    struct Segment: Equatable {
        let start: CGPoint
        let end: CGPoint
        let life: CGFloat
    }

    /// Smoothed points are this far apart, at most.
    static let curveStep: CGFloat = 3

    /// The visible segments at `now`: each swipe's points joined by a smooth curve (fast
    /// swipes report points far apart; straight lines between them looked chunky), cut into
    /// short pieces aged by their newer end. Swipes are never joined to each other.
    func segments(at now: TimeInterval) -> [Segment] {
        var result: [Segment] = []
        for stroke in strokes where stroke.unique.count > 1 {
            if stroke.unique.count <= 2 {
                appendSegments(from: stroke.unique, at: now, into: &result)
                continue
            }
            var previous: (CGPoint, TimeInterval)?
            for span in stroke.spans {
                for point in span {
                    if let prev = previous {
                        let life = 1 - (now - point.1) / fadeDuration
                        if life > 0 {
                            result.append(Segment(start: prev.0, end: point.0, life: CGFloat(min(life, 1))))
                        }
                    }
                    previous = point
                }
            }
            if let prev = previous, let last = stroke.unique.last {
                let life = 1 - (now - last.1) / fadeDuration
                if life > 0 {
                    result.append(Segment(start: prev.0, end: last.0, life: CGFloat(min(life, 1))))
                }
            }
        }
        return result
    }

    private func appendSegments(
        from points: [(CGPoint, TimeInterval)], at now: TimeInterval, into result: inout [Segment]
    ) {
        for index in 1 ..< points.count {
            let life = 1 - (now - points[index].1) / fadeDuration
            if life > 0 {
                result.append(Segment(start: points[index - 1].0, end: points[index].0, life: CGFloat(min(life, 1))))
            }
        }
    }

    // The curve math keeps the textbook names (p0…p3, t0…t3).
    // swiftlint:disable identifier_name

    /// A centripetal Catmull–Rom curve through `points` (it doesn't overshoot or loop at the
    /// sharp turns a swipe makes over a letter), sampled about every `step` points, with
    /// times interpolated along it.
    nonisolated static func smoothed(
        _ points: [(CGPoint, TimeInterval)], step: CGFloat
    ) -> [(CGPoint, TimeInterval)] {
        var unique: [(CGPoint, TimeInterval)] = []
        for point in points where unique.last.map({ distance($0.0, point.0) >= 0.5 }) ?? true {
            unique.append(point)
        }
        guard unique.count > 2 else { return unique }
        var result: [(CGPoint, TimeInterval)] = []
        for index in 0 ..< unique.count - 1 {
            result.append(contentsOf: sampleSpan(at: index, in: unique, step: step))
        }
        result.append(unique[unique.count - 1])
        return result
    }

    nonisolated fileprivate static func sampleSpan(
        at index: Int, in unique: [(CGPoint, TimeInterval)], step: CGFloat
    ) -> [(CGPoint, TimeInterval)] {
        let p1 = unique[index].0
        let p2 = unique[index + 1].0
        // Past the ends, reflect the neighbour so the curve starts and ends straight.
        let p0 = index > 0 ? unique[index - 1].0 : CGPoint(x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y)
        let p3 = index + 2 < unique.count ? unique[index + 2].0 : CGPoint(x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y)
        let steps = min(max(Int((distance(p1, p2) / step).rounded(.up)), 1), 40)
        var span: [(CGPoint, TimeInterval)] = []
        span.reserveCapacity(steps)
        for part in 0 ..< steps {
            let fraction = CGFloat(part) / CGFloat(steps)
            let time = unique[index].1 + (unique[index + 1].1 - unique[index].1) * Double(fraction)
            span.append((catmullRom(p0, p1, p2, p3, fraction), time))
        }
        return span
    }

    /// The point `fraction` of the way from `p1` to `p2` (Barry–Goldman, alpha 0.5).
    nonisolated private static func catmullRom(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ fraction: CGFloat
    ) -> CGPoint {
        func knot(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            max(sqrt(distance(a, b)), 1e-4)
        }
        func mix(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat, _ t: CGFloat) -> CGPoint {
            let w = (t - ta) / (tb - ta)
            return CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
        }
        let t0: CGFloat = 0
        let t1 = t0 + knot(p0, p1)
        let t2 = t1 + knot(p1, p2)
        let t3 = t2 + knot(p2, p3)
        let t = t1 + (t2 - t1) * fraction
        let a1 = mix(p0, p1, t0, t1, t)
        let a2 = mix(p1, p2, t1, t2, t)
        let a3 = mix(p2, p3, t2, t3, t)
        let b1 = mix(a1, a2, t0, t2, t)
        let b2 = mix(a2, a3, t1, t3, t)
        return mix(b1, b2, t1, t2, t)
    }

    nonisolated fileprivate static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    // swiftlint:enable identifier_name

    override func removeFromSuperview() {
        stopAnimating()
        super.removeFromSuperview()
    }
}

extension SwipeTrailView {
    /// Draws a static tapering preview curve through `points` (in this view's coordinates).
    func showStaticPreview(through points: [CGPoint]) {
        stopAnimating()
        strokes.removeAll()
        let path: CGPath?
        if points.count >= 2 {
            let timed = points.enumerated().map { ($0.element, TimeInterval($0.offset)) }
            let sampled = points.count >= 3 ? Self.smoothed(timed, step: Self.curveStep) : timed
            let divisor = CGFloat(max(1, sampled.count - 1))
            let segments = (1 ..< sampled.count).map { index in
                Segment(
                    start: sampled[index - 1].0,
                    end: sampled[index].0,
                    life: 0.16 + 0.84 * CGFloat(index) / divisor
                )
            }
            path = Self.outline(segments, maxWidth: maxWidth)
        } else {
            path = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.path = path
        CATransaction.commit()
    }
}

/// One continuous swipe stroke with incrementally cached Catmull–Rom spans so `tick()`
/// never recomputes interior curve segments on every display frame.
private struct TrailStroke {
    /// Deduplicated control points (`distance >= 0.5`).
    var unique: [(CGPoint, TimeInterval)] = []
    /// Sampled curve points for each span `i` (`0 ..< unique.count - 1`) when `unique.count > 2`.
    /// Spans `0 ..< unique.count - 3` are immutable once computed.
    var spans: [[(CGPoint, TimeInterval)]] = []

    mutating func append(_ point: CGPoint, time: TimeInterval, step: CGFloat) {
        if let last = unique.last, SwipeTrailView.distance(last.0, point) < 0.5 {
            return
        }
        unique.append((point, time))
        let count = unique.count
        guard count > 2 else { return }
        if count == 3 {
            spans = [
                SwipeTrailView.sampleSpan(at: 0, in: unique, step: step),
                SwipeTrailView.sampleSpan(at: 1, in: unique, step: step),
            ]
        } else {
            // Recompute only the span whose `p3` just changed from reflected to the new point,
            // plus the new final span.
            spans[count - 3] = SwipeTrailView.sampleSpan(at: count - 3, in: unique, step: step)
            spans.append(SwipeTrailView.sampleSpan(at: count - 2, in: unique, step: step))
        }
    }

    mutating func trimExpired(before cutoff: TimeInterval) {
        while unique.count > 3, unique[1].1 < cutoff {
            unique.removeFirst()
            spans.removeFirst()
        }
    }
}
