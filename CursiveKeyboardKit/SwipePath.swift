import CoreGraphics
import Foundation

/// One sample of a swipe, in keyboard coordinates normalised to 0…1 (x across, y down the
/// key area, top bar excluded), with the time in seconds since the finger landed.
public nonisolated struct SwipePoint: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var time: Double

    public init(x: Double, y: Double, time: Double) {
        self.x = x
        self.y = y
        self.time = time
    }

    /// Short keys keep encoded paths (test fixtures) compact.
    private enum CodingKeys: String, CodingKey {
        case x, y
        case time = "t"
    }
}

/// A finished swipe: the normalised path plus the key area's size in points when it was
/// drawn, so the path can be mapped back to real distances (and the layout rebuilt) later.
public nonisolated struct SwipePath: Equatable, Codable, Sendable {
    public var points: [SwipePoint]
    public var width: Double
    public var height: Double

    public init(points: [SwipePoint], width: Double, height: Double) {
        self.points = points
        self.width = width
        self.height = height
    }

    public var duration: Double {
        points.last?.time ?? 0
    }
}

/// A key a swipe can pass through, with its frame in the same normalised coordinates.
public nonisolated struct SwipeKey: Equatable, Sendable {
    public var label: String
    public var frame: CGRect

    public init(label: String, frame: CGRect) {
        self.label = label
        self.frame = frame
    }

    var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }
}

/// Turns a swipe into ranked word candidates (best first). `context` is the words before
/// the cursor in the current sentence (see `SwipeContext`), oldest first.
public protocol SwipeDecoder: Sendable {
    func decode(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String]
    /// The words a swipe still under way would give if released now. Records nothing (no
    /// sample, no timing) and never waits for models still loading.
    func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String]
}

public extension SwipeDecoder {
    func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        decode(path, keys: keys, context: context)
    }
}

/// The words a decoder may use as context: those of the current sentence before the cursor.
public nonisolated enum SwipeContext {
    static let maxWords = 16

    public static func words(before text: String) -> [String] {
        let sentence = text[PunctuationSpacing.sentenceStart(in: text)...]
        let words = sentence
            .split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }
            .map { $0.replacingOccurrences(of: "’", with: "'") }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
        return Array(words.suffix(maxWords))
    }
}

/// Placeholder decoder: the keys the path passes through, adjacent repeats collapsed
/// (swiping "hello" gives something like "hgtrewertyuiklo"). Lets the swipe pipeline run end
/// to end before there's a real decoder.
public nonisolated struct KeySequenceDecoder: SwipeDecoder {
    public init() {}

    public func decode(_ path: SwipePath, keys: [SwipeKey], context _: [String]) -> [String] {
        let sequence = Self.keySequence(path, keys: keys)
        return sequence.isEmpty ? [] : [sequence.joined()]
    }

    /// The key under each sample (or the nearest key, for samples in a gap), adjacent
    /// duplicates removed.
    public static func keySequence(_ path: SwipePath, keys: [SwipeKey]) -> [String] {
        guard !keys.isEmpty else { return [] }
        // Distances in points, so keys are "nearest" the way they look, not stretched.
        let scaleX = path.width > 0 ? path.width : 1
        let scaleY = path.height > 0 ? path.height : 1
        var result: [String] = []
        for point in path.points {
            let location = CGPoint(x: point.x, y: point.y)
            let key = keys.first { $0.frame.contains(location) } ?? keys.min { lhs, rhs in
                distance(lhs.center, location, scaleX, scaleY) < distance(rhs.center, location, scaleX, scaleY)
            }
            if let label = key?.label, label != result.last {
                result.append(label)
            }
        }
        return result
    }

    private static func distance(_ lhs: CGPoint, _ rhs: CGPoint, _ scaleX: Double, _ scaleY: Double) -> Double {
        let dx = (lhs.x - rhs.x) * scaleX
        let dy = (lhs.y - rhs.y) * scaleY
        return dx * dx + dy * dy
    }
}
