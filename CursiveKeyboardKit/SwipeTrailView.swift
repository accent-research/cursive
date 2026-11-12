import QuartzCore
import UIKit

/// Draws the finger's recent path as a tapering line that fades with age, like ink drying.
/// Points older than the fade time drop off; after the finger lifts the rest fades out.
/// Fade time, width and opacity are settings in the app (`KeyboardSettings.trail*`), and the
/// touch samples themselves can be shown as dots.
final class SwipeTrailView: UIView {
    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
        /// The first point of a swipe: no segment joins it to the point before, which belongs
        /// to the previous swipe's fading trail.
        let startsStroke: Bool
    }

    /// Seconds a point stays visible.
    var fadeDuration: TimeInterval = KeyboardSettings.trailFadeDurationSpec.defaultValue
    /// Width at the finger, in points; it tapers to nothing.
    var maxWidth: CGFloat = KeyboardSettings.trailWidthSpec.defaultValue
    /// The trail's opacity (it narrows to nothing as it fades).
    var opacity: CGFloat = KeyboardSettings.trailOpacitySpec.defaultValue
    /// Draw a dot at each touch sample.
    var showsPoints = false
    /// The dots' colour (the theme's key labels, which stand out on the background).
    var pointColor: UIColor = .white
    var color: UIColor

    /// Dots are drawn this big, fading with their point.
    static let pointRadius: CGFloat = 2

    func apply(_ settings: KeyboardSettings) {
        fadeDuration = settings.trailFadeDuration
        maxWidth = settings.trailWidth
        opacity = settings.trailOpacity
        showsPoints = settings.trailPointsShown
    }

    private var samples: [Sample] = []
    private var displayLink: CADisplayLink?

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Adds points (in this view's coordinates) with their touch timestamps. `newStroke`: the
    /// first points of a swipe, not to be joined to an earlier swipe still fading.
    func add(_ points: [(CGPoint, TimeInterval)], newStroke: Bool = false) {
        samples.append(contentsOf: points.enumerated().map { index, point in
            Sample(point: point.0, time: point.1, startsStroke: newStroke && index == 0)
        })
        startAnimating()
    }

    func clear() {
        samples.removeAll()
        stopAnimating()
        setNeedsDisplay()
    }

    private func startAnimating() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        let cutoff = ProcessInfo.processInfo.systemUptime - fadeDuration
        // Keep one expired point so the oldest visible segment still has a start.
        if let firstAlive = samples.firstIndex(where: { $0.time >= cutoff }), firstAlive > 1 {
            samples.removeFirst(firstAlive - 1)
        } else if samples.last.map({ $0.time < cutoff }) ?? true {
            samples.removeAll()
            stopAnimating()
        }
        setNeedsDisplay()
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
        var strokes: [[(CGPoint, TimeInterval)]] = []
        for sample in samples {
            if sample.startsStroke || strokes.isEmpty {
                strokes.append([])
            }
            strokes[strokes.count - 1].append((sample.point, sample.time))
        }
        return strokes.flatMap { stroke -> [Segment] in
            let points = Self.smoothed(stroke, step: Self.curveStep)
            guard points.count > 1 else { return [] }
            return (1 ..< points.count).compactMap { index in
                let life = 1 - (now - points[index].1) / fadeDuration
                guard life > 0 else { return nil }
                return Segment(start: points[index - 1].0, end: points[index].0, life: CGFloat(min(life, 1)))
            }
        }
    }

    // The curve math keeps the textbook names (p0…p3, t0…t3).
    // swiftlint:disable identifier_name

    /// A centripetal Catmull–Rom curve through `points` (it doesn't overshoot or loop at the
    /// sharp turns a swipe makes over a letter), sampled about every `step` points, with
    /// times interpolated along it.
    static func smoothed(_ points: [(CGPoint, TimeInterval)], step: CGFloat) -> [(CGPoint, TimeInterval)] {
        var unique: [(CGPoint, TimeInterval)] = []
        for point in points where unique.last.map({ distance($0.0, point.0) >= 0.5 }) ?? true {
            unique.append(point)
        }
        guard unique.count > 2 else { return unique }
        var result: [(CGPoint, TimeInterval)] = []
        for index in 0 ..< unique.count - 1 {
            let p1 = unique[index].0
            let p2 = unique[index + 1].0
            // Past the ends, reflect the neighbour so the curve starts and ends straight.
            let p0 = index > 0 ? unique[index - 1].0 : CGPoint(x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y)
            let p3 = index + 2 < unique.count ? unique[index + 2].0 : CGPoint(x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y)
            let steps = min(max(Int((distance(p1, p2) / step).rounded(.up)), 1), 40)
            for part in 0 ..< steps {
                let fraction = CGFloat(part) / CGFloat(steps)
                let time = unique[index].1 + (unique[index + 1].1 - unique[index].1) * Double(fraction)
                result.append((catmullRom(p0, p1, p2, p3, fraction), time))
            }
        }
        result.append(unique[unique.count - 1])
        return result
    }

    /// The point `fraction` of the way from `p1` to `p2` (Barry–Goldman, alpha 0.5).
    private static func catmullRom(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ fraction: CGFloat)
        -> CGPoint
    {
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

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    // swiftlint:enable identifier_name

    override func draw(_: CGRect) {
        guard samples.count > 1, let context = UIGraphicsGetCurrentContext() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // One solid shape, made translucent once: overlapping pieces don't add up into
        // darker beads. The trail fades by narrowing to nothing behind the finger.
        context.setAlpha(opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setLineCap(.round)
        context.setStrokeColor(color.cgColor)
        for segment in segments(at: now) {
            context.setLineWidth(maxWidth * segment.life)
            context.move(to: segment.start)
            context.addLine(to: segment.end)
            context.strokePath()
        }
        context.endTransparencyLayer()
        context.setAlpha(1)
        guard showsPoints else { return }
        let radius = Self.pointRadius
        for sample in samples {
            let life = 1 - (now - sample.time) / fadeDuration
            guard life > 0 else { continue }
            context.setFillColor(pointColor.withAlphaComponent(CGFloat(life)).cgColor)
            context.fillEllipse(in: CGRect(
                x: sample.point.x - radius, y: sample.point.y - radius, width: 2 * radius, height: 2 * radius
            ))
        }
    }

    override func removeFromSuperview() {
        stopAnimating()
        super.removeFromSuperview()
    }
}
