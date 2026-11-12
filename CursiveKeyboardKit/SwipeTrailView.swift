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
    }

    /// Seconds a point stays visible.
    var fadeDuration: TimeInterval = KeyboardSettings.trailFadeDurationSpec.defaultValue
    /// Width at the finger, in points; it tapers to 1 pt.
    var maxWidth: CGFloat = KeyboardSettings.trailWidthSpec.defaultValue
    /// Opacity at the finger; it fades to 0.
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

    /// Adds points (in this view's coordinates) with their touch timestamps.
    func add(_ points: [(CGPoint, TimeInterval)]) {
        samples.append(contentsOf: points.map { Sample(point: $0.0, time: $0.1) })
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

    override func draw(_: CGRect) {
        guard samples.count > 1, let context = UIGraphicsGetCurrentContext() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        context.setLineCap(.round)
        for index in 1 ..< samples.count {
            let start = samples[index - 1]
            let end = samples[index]
            let life = 1 - (now - end.time) / fadeDuration
            guard life > 0 else { continue }
            context.setStrokeColor(color.withAlphaComponent(CGFloat(life) * opacity).cgColor)
            context.setLineWidth(max(1, maxWidth * CGFloat(life)))
            context.move(to: start.point)
            context.addLine(to: end.point)
            context.strokePath()
        }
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
