import QuartzCore
import UIKit

/// Draws the finger's recent path as a tapering line that fades with age, like ink drying.
/// Points older than `fadeDuration` drop off; after the finger lifts the rest fades out.
final class SwipeTrailView: UIView {
    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }

    /// Seconds a point stays visible.
    static let fadeDuration: TimeInterval = 0.35
    static let maxWidth: CGFloat = 7

    private let color: UIColor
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
        let cutoff = ProcessInfo.processInfo.systemUptime - Self.fadeDuration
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
            let life = 1 - (now - end.time) / Self.fadeDuration
            guard life > 0 else { continue }
            context.setStrokeColor(color.withAlphaComponent(CGFloat(life) * 0.9).cgColor)
            context.setLineWidth(max(1, Self.maxWidth * CGFloat(life)))
            context.move(to: start.point)
            context.addLine(to: end.point)
            context.strokePath()
        }
    }

    override func removeFromSuperview() {
        stopAnimating()
        super.removeFromSuperview()
    }
}
