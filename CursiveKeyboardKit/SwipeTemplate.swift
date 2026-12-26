import Foundation

/// The template term (design-notes item 23, second half; measured 2026-11-18 by
/// `training/cursive_train/pairdetails.py`): how far the swipe's path is from a candidate's ideal
/// path through its key centres (SHARK2-style), and from its first and last keys, in key widths.
/// Two thirds of first-word misses on FUTO's data were the swipe score preferring a look-alike;
/// this adds +0.1–0.2 points top-1 on every test set, single words and pairs alike. Weights
/// fitted on swipe-1 dev (softmax over candidates, α fixed at 0.4).
nonisolated enum SwipeTemplate {
    static let locWeight = -0.731
    static let startWeight = -0.797
    static let endWeight = -0.286
    /// Points both paths are resampled to, by arc length.
    static let pointCount = 32

    struct Point: Equatable {
        var x: Double
        var y: Double

        func distance(to other: Point) -> Double {
            ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
        }
    }

    /// The path (the encoder's input: 64 x then 64 y) and the letter keys' centres a–z, all in
    /// the encoder's letter frame.
    struct Geometry {
        var path: [Point]
        var resampled: [Point]
        var centres: [Point?]
        var script: ScriptAlphabet
        /// A key width: the median distance from a key to its nearest neighbour.
        var unit: Double

        init?(features: [Float], centres: [Point?], script: ScriptAlphabet = .latin) {
            let count = features.count / 2
            guard count > 1 else { return nil }
            path = (0 ..< count).map { Point(x: Double(features[$0]), y: Double(features[count + $0])) }
            let known = centres.compactMap(\.self)
            var nearest: [Double] = []
            nearest.reserveCapacity(known.count)
            for lhsIndex in known.indices {
                let centre = known[lhsIndex]
                var closest = Double.infinity
                for rhsIndex in known.indices where rhsIndex != lhsIndex {
                    let dist = centre.distance(to: known[rhsIndex])
                    if dist < closest {
                        closest = dist
                    }
                }
                nearest.append(closest.isFinite ? closest : 0)
            }
            nearest.sort()
            guard !nearest.isEmpty else { return nil }
            let middle = nearest.count / 2
            unit = nearest.count % 2 == 1 ? nearest[middle] : (nearest[middle - 1] + nearest[middle]) / 2
            guard unit > 0 else { return nil }
            self.centres = centres
            self.script = script
            resampled = SwipeTemplate.resample(path)
        }

        /// The weighted term for a word, nil if one of its letters has no key.
        func term(for word: String) -> Double? {
            guard let key = LexiconFormat.key(for: word, script: script), !key.isEmpty else { return nil }
            return term(forKey: key)
        }

        /// The weighted term for explicit trie key bytes (e.g. Latin Pinyin keys for Hanzi).
        func term(forKey key: [UInt8]) -> Double? {
            guard !key.isEmpty else { return nil }
            var ideal: [Point] = []
            for letter in key {
                guard Int(letter) < centres.count, let centre = centres[Int(letter)] else { return nil }
                if ideal.last != centre {
                    ideal.append(centre)
                }
            }
            guard let first = ideal.first, let last = ideal.last, let start = path.first, let end = path.last
            else { return nil }
            let template = SwipeTemplate.resample(ideal)
            let loc = zip(resampled, template).map { $0.distance(to: $1) }.reduce(0, +) / Double(template.count) / unit
            return locWeight * loc + startWeight * start.distance(to: first) / unit
                + endWeight * end.distance(to: last) / unit
        }
    }

    /// `pointCount` points evenly spaced along the polyline.
    static func resample(_ line: [Point]) -> [Point] {
        guard let first = line.first else { return [] }
        guard line.count > 1 else { return Array(repeating: first, count: pointCount) }
        var cumulative = [0.0]
        for index in 1 ..< line.count {
            cumulative.append(cumulative[index - 1] + line[index - 1].distance(to: line[index]))
        }
        let total = cumulative[cumulative.count - 1]
        guard total > 0 else { return Array(repeating: first, count: pointCount) }
        var segment = 0
        return (0 ..< pointCount).map { index in
            let distance = total * Double(index) / Double(pointCount - 1)
            while segment < line.count - 2, cumulative[segment + 1] < distance {
                segment += 1
            }
            let span = cumulative[segment + 1] - cumulative[segment]
            let fraction = span > 0 ? min(max((distance - cumulative[segment]) / span, 0), 1) : 0
            let lhs = line[segment]
            let rhs = line[segment + 1]
            return Point(x: lhs.x + (rhs.x - lhs.x) * fraction, y: lhs.y + (rhs.y - lhs.y) * fraction)
        }
    }
}
