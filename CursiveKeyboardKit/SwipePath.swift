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
    /// Drawn by two thumbs taking turns (the path jumps between them): not compared with a
    /// word's one-finger template (`SwipeTemplate`). Not stored.
    public var isTwoThumbs = false
    /// Capitalized by sliding from the first letter up above the top row (`SwipeUpCapitalization`).
    public var capitalizesFirstLetter = false
    /// Uppercased by looping or double-dipping above the top row (`SwipeUpCapitalization+Loop`).
    public var capitalizesAllLetters = false

    private enum CodingKeys: String, CodingKey {
        case points, width, height
    }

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
    /// Resolves an ambiguous short 2-key stroke (`0.55–1.0` key units) on finger lift:
    /// returns ranked candidates when the stroke decodes to a known 2–3-letter word
    /// spanning `startLetter` → `endLetter`, or `nil` to preserve the tap on `endLetter`.
    func resolveShortSwipe(
        _ path: SwipePath, keys: [SwipeKey], startLetter: String, endLetter: String, context: [String]
    ) -> [String]?
    /// The words a swipe still under way would give if released now. Records nothing (no
    /// sample, no timing) and never waits for models still loading.
    func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String]
    /// A finished swipe is coming: a preview still running may stop early.
    func cancelPreviews()
}

public extension SwipeDecoder {
    func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        decode(path, keys: keys, context: context)
    }

    func cancelPreviews() {}

    func resolveShortSwipe(
        _: SwipePath, keys _: [SwipeKey], startLetter _: String, endLetter _: String, context _: [String]
    ) -> [String]? {
        nil
    }
}

/// The words a decoder may use as context: those of the current sentence before the cursor.
public nonisolated enum SwipeContext {
    static let maxWords = 16

    /// True when `text` contains at least one letter or number (distinguishes a mid-message
    /// sentence break like `"Hello. "` from a brand-new empty field `""`).
    public static func hasWords(in text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    public static func words(before text: String) -> [String] {
        let sentence = text[PunctuationSpacing.sentenceStart(in: text)...]
        let words = sentence
            .split { !Self.isContextWordCharacter($0) }
            .map { $0.replacingOccurrences(of: "’", with: "'") }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
        var tokens: [String] = []
        tokens.reserveCapacity(words.count)
        for word in words {
            if word.unicodeScalars.contains(where: isCJKOrKana) {
                tokens.append(contentsOf: cjkContextTokens(from: word))
            } else {
                tokens.append(word)
            }
        }
        return Array(tokens.suffix(maxWords))
    }

    private static func isContextWordCharacter(_ char: Character) -> Bool {
        char.isLetter || char.isNumber || char == "'" || char == "’"
            || char.unicodeScalars.contains { (0x0900 ... 0x0963).contains($0.value) }
            || char.unicodeScalars.contains { (0x0E01 ... 0x0E4E).contains($0.value) }
    }

    private static func isCJKOrKana(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (0x4E00 ... 0x9FFF).contains(value)
            || (0x3400 ... 0x4DBF).contains(value)
            || (0x3040 ... 0x30FF).contains(value)
            || (0x31F0 ... 0x31FF).contains(value)
    }

    private static func cjkContextTokens(from word: String) -> [String] {
        let chars = Array(word)
        guard chars.count > 4 else { return [word] }
        var result = chars.suffix(2).map { String($0) }
        if chars.count >= 2 {
            result.insert(String(chars.suffix(2)), at: 0)
        }
        return result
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

/// A thumb hunting for a letter scribbles in place (user report, 2026-11-15, split keyboard),
/// and the loops read as extra letters. Each hunt becomes a short pause where the finger
/// leaves it. Works on the screen's path; `KeyboardView.modelSamples` uses it on split
/// keyboards only.
enum SwipeHunts {
    /// Hunt collapse on (tests compare with it off).
    @MainActor static var isOn = true
    /// A hunt stays within about one key (a box this size each way)…
    static let extent: CGFloat = 48
    /// …for at least this long…
    static let minDuration: TimeInterval = 0.25
    /// …and its path is more than this many times the ground covered, and at least `extent`.
    static let pathRatio: CGFloat = 3
    /// What's left of a hunt: a pause this long where the finger leaves it.
    static let dwell: TimeInterval = 0.05

    /// Replaces each hunt (`huntEnd`) with a `dwell` pause at its last point, moving later
    /// samples earlier by the time saved. Each thumb's stretch (between `hops`) is looked at on
    /// its own: a hunt never spans a jump between thumbs.
    static func collapsing(_ samples: [(CGPoint, TimeInterval)], hops: [Int]) -> [(CGPoint, TimeInterval)] {
        var lengths = [CGFloat](repeating: 0, count: samples.count)
        for index in samples.indices.dropFirst() {
            lengths[index] = lengths[index - 1] + distance(samples[index - 1].0, samples[index].0)
        }
        let bounds = [0] + hops.filter { $0 > 0 && $0 < samples.count } + [samples.count]
        var result: [(CGPoint, TimeInterval)] = []
        result.reserveCapacity(samples.count)
        var saved: TimeInterval = 0
        for (start, end) in zip(bounds, bounds.dropFirst()) where start < end {
            var index = start
            while index < end {
                guard let last = huntEnd(samples, lengths, from: index, before: end) else {
                    result.append((samples[index].0, samples[index].1 - saved))
                    index += 1
                    continue
                }
                let exit = samples[last].0
                result.append((exit, samples[index].1 - saved))
                saved += samples[last].1 - samples[index].1 - dwell
                result.append((exit, samples[last].1 - saved))
                index = last + 1
            }
        }
        return result
    }

    /// The last sample of a hunt starting at `first`: the samples from there that stay within
    /// an `extent`-sized box, if they last `minDuration` and wander (`pathRatio`).
    private static func huntEnd(
        _ samples: [(CGPoint, TimeInterval)], _ lengths: [CGFloat], from first: Int, before end: Int
    ) -> Int? {
        var box = CGRect(origin: samples[first].0, size: .zero)
        var last = first
        while last + 1 < end {
            let grown = box.union(CGRect(origin: samples[last + 1].0, size: .zero))
            guard grown.width <= extent, grown.height <= extent else { break }
            box = grown
            last += 1
        }
        let path = lengths[last] - lengths[first]
        guard samples[last].1 - samples[first].1 >= minDuration, path >= extent,
              path > pathRatio * distance(samples[first].0, samples[last].0)
        else { return nil }
        return last
    }

    private static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }
}
