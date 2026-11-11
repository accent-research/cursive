import Foundation

/// Step 2 of "Adapt to my swiping" (`docs/design-notes.md` → item 11): where this user's
/// swipes pass relative to each key, learned from kept swipes, and taken back out of new
/// swipes before the encoder reads them.
///
/// Works in the encoder's letter frame (`LetterFrame`: Q…P centres at x 0.05…0.95, rows at
/// y 1/6, 1/2, 5/6, so a key is about 0.1 wide and 0.33 tall). For each kept swipe, the
/// path's 64 points are matched in order to the kept word's keys (the closest monotonic
/// match), and each key's offset is the average of (point − key centre), shrunk towards
/// zero when a key has few examples. A new swipe's points are moved by minus a smooth blend
/// of nearby keys' offsets.
public nonisolated struct TouchCalibration: Codable, Equatable, Sendable {
    /// Offsets per letter a–z (x, y), in the letter frame.
    public var offsets: [[Double]]
    /// Examples behind each key's offset.
    public var counts: [Int]

    /// Prior strength: a key constrained this many times in a direction gets half its own
    /// average there and half the shared offset.
    static let shrinkage = 5.0
    /// A key's size in the letter frame: distances below are in keys, not frame units.
    static let keySize = SIMD2<Double>(0.1, 1.0 / 3.0)
    /// Matches farther than this many keys from the key are misalignments and ignored.
    static let maxDistance = 1.5
    /// No key moves by more than this many keys.
    static let maxOffset = 0.4
    /// Width of each key's influence when blending offsets, in keys.
    static let blendSigma = 0.7

    public static let identity = TouchCalibration(
        offsets: Array(repeating: [0, 0], count: 26), counts: Array(repeating: 0, count: 26)
    )

    public init(offsets: [[Double]], counts: [Int]) {
        self.offsets = offsets
        self.counts = counts
    }

    /// Largest offset, in keys, for the readout.
    public var largestOffset: Double {
        offsets.map { Self.keyLength(SIMD2($0[0], $0[1])) }.max() ?? 0
    }

    /// The average offset over all keys with examples, in keys (x right, y down).
    public var meanOffset: SIMD2<Double> {
        let used = (0 ..< 26).filter { counts[$0] > 0 }
        guard !used.isEmpty else { return .zero }
        let sum = used.reduce(SIMD2<Double>.zero) { $0 + SIMD2(offsets[$1][0], offsets[$1][1]) }
        return sum / Double(used.count) / Self.keySize
    }

    static func keyLength(_ offset: SIMD2<Double>) -> Double {
        let keys = offset / keySize
        return (keys.x * keys.x + keys.y * keys.y).squareRoot()
    }

    /// Fits offsets from (encoder input, kept word) pairs. `points` is 64 x then 64 y;
    /// `keyCentres` holds a–z centres in the letter frame (nil for a missing key).
    ///
    /// Where a swipe runs straight through a key, only the offset across its direction says
    /// anything (along it, the closest point is just where the path passes): those points
    /// constrain that one direction. Word ends and corners constrain both. Per key, the
    /// offset solves (Σ n nᵀ + shrinkage·I) o = Σ n (n · d) in key units.
    public static func fit(_ examples: [(points: [Float], word: String)], keyCentres: [SIMD2<Double>?])
        -> TouchCalibration
    {
        // Per key: Σ n nᵀ (xx, xy, yy) and Σ n (n · d).
        var normal = Array(repeating: SIMD3<Double>(0, 0, 0), count: 26)
        var target = Array(repeating: SIMD2<Double>(0, 0), count: 26)
        var counts = Array(repeating: 0, count: 26)
        for example in examples {
            for match in matches(points: example.points, word: example.word, keyCentres: keyCentres) {
                for direction in match.directions {
                    normal[match.letter] += SIMD3(
                        direction.x * direction.x,
                        direction.x * direction.y,
                        direction.y * direction.y
                    )
                    target[match.letter] += direction * (direction.x * match.offset.x + direction.y * match.offset.y)
                }
                counts[match.letter] += 1
            }
        }
        // Pooled over all keys first: most of a user's offset is shared (say, swiping low),
        // and keys seen only mid-swipe borrow it in the directions they don't constrain.
        let pooledNormal = normal.reduce(SIMD3<Double>(0, 0, 0), +)
        let pooledTarget = target.reduce(SIMD2<Double>(0, 0), +)
        let shared = solve(pooledNormal, pooledTarget, prior: .zero, strength: 1)
        let offsets = (0 ..< 26).map { letter -> [Double] in
            var keys = solve(normal[letter], target[letter], prior: shared, strength: shrinkage)
            let length = (keys.x * keys.x + keys.y * keys.y).squareRoot()
            if length > maxOffset {
                keys *= maxOffset / length
            }
            let frame = keys * keySize
            return [frame.x, frame.y]
        }
        return TouchCalibration(offsets: offsets, counts: counts)
    }

    /// Solves (N + strength·I) o = t + strength·prior, N = [[x, y], [y, z]].
    static func solve(_ normal: SIMD3<Double>, _ target: SIMD2<Double>, prior: SIMD2<Double>, strength: Double)
        -> SIMD2<Double>
    {
        let sxx = normal.x + strength
        let sxy = normal.y
        let syy = normal.z + strength
        let determinant = sxx * syy - sxy * sxy
        guard determinant > 1e-9 else { return prior }
        let rhs = target + strength * prior
        return SIMD2((syy * rhs.x - sxy * rhs.y) / determinant, (sxx * rhs.y - sxy * rhs.x) / determinant)
    }

    struct Match {
        var letter: Int
        /// point − centre, in keys.
        var offset: SIMD2<Double>
        /// Unit directions (in keys) this match constrains.
        var directions: [SIMD2<Double>]
    }

    /// Sharper turns than this (radians) count as corners.
    static let cornerAngle = Double.pi / 4

    /// The path's points matched to the word's keys, with what each match constrains.
    static func matches(points: [Float], word: String, keyCentres: [SIMD2<Double>?]) -> [Match] {
        let count = points.count / 2
        let path = (0 ..< count).map { SIMD2(Double(points[$0]), Double(points[count + $0])) }
        let aligned = alignedOffsets(points: points, word: word, keyCentres: keyCentres)
        return aligned.map { alignment in
            let (letter, index, offset) = (alignment.letter, alignment.index, alignment.offset)
            let both = [SIMD2<Double>(1, 0), SIMD2(0, 1)]
            guard index > 2, index < count - 3 else {
                return Match(letter: letter, offset: offset / keySize, directions: both)
            }
            let incoming = (path[index] - path[index - 3]) / keySize
            let outgoing = (path[index + 3] - path[index]) / keySize
            let inLength = (incoming.x * incoming.x + incoming.y * incoming.y).squareRoot()
            let outLength = (outgoing.x * outgoing.x + outgoing.y * outgoing.y).squareRoot()
            guard inLength > 1e-6, outLength > 1e-6 else {
                return Match(letter: letter, offset: offset / keySize, directions: both)
            }
            let cosine = (incoming.x * outgoing.x + incoming.y * outgoing.y) / (inLength * outLength)
            if cosine < cos(cornerAngle) {
                return Match(letter: letter, offset: offset / keySize, directions: both)
            }
            let along = (incoming / inLength + outgoing / outLength) / 2
            let across = SIMD2(-along.y, along.x)
            let length = (across.x * across.x + across.y * across.y).squareRoot()
            return Match(letter: letter, offset: offset / keySize, directions: [across / max(length, 1e-9)])
        }
    }

    /// A key matched to a path point.
    struct Alignment {
        var letter: Int
        var index: Int
        /// point − centre, in the letter frame.
        var offset: SIMD2<Double>
    }

    /// The path points matched in order to the word's keys.
    static func alignedOffsets(points: [Float], word: String, keyCentres: [SIMD2<Double>?]) -> [Alignment] {
        let count = points.count / 2
        guard count > 1, let key = LexiconFormat.key(for: word), !key.isEmpty else { return [] }
        let centres = key.compactMap { keyCentres[Int($0)] }
        guard centres.count == key.count else { return [] }
        let path = (0 ..< count).map { SIMD2(Double(points[$0]), Double(points[count + $0])) }
        // cost[j][i]: best total squared distance with letter j at point i (indices never
        // decrease; a double letter may share its point).
        let letters = key.count
        var cost = [[Double]](repeating: [Double](repeating: .infinity, count: count), count: letters)
        var from = [[Int]](repeating: [Int](repeating: 0, count: count), count: letters)
        // A swipe starts on its first key and ends on its last: pin those to the end points.
        cost[0][0] = squaredDistance(path[0], centres[0])
        for letter in 1 ..< letters {
            let sharesPoint = key[letter] == key[letter - 1]
            var best = Double.infinity
            var bestIndex = 0
            for index in 0 ..< count {
                // Best predecessor at an earlier point (or this one, for a double letter).
                if !sharesPoint, index > 0, cost[letter - 1][index - 1] < best {
                    best = cost[letter - 1][index - 1]
                    bestIndex = index - 1
                }
                if sharesPoint, cost[letter - 1][index] < best {
                    best = cost[letter - 1][index]
                    bestIndex = index
                }
                guard best.isFinite else { continue }
                cost[letter][index] = best + squaredDistance(path[index], centres[letter])
                from[letter][index] = bestIndex
            }
        }
        var index = letters == 1 ? 0 : count - 1
        guard cost[letters - 1][index].isFinite else { return [] }
        var result: [Alignment] = []
        for letter in stride(from: letters - 1, through: 0, by: -1) {
            let offset = path[index] - centres[letter]
            if keyLength(offset) <= maxDistance {
                result.append(Alignment(letter: Int(key[letter]), index: index, offset: offset))
            }
            index = from[letter][index]
        }
        return result.reversed()
    }

    /// Squared distance in keys.
    private static func squaredDistance(_ lhs: SIMD2<Double>, _ rhs: SIMD2<Double>) -> Double {
        let difference = (lhs - rhs) / keySize
        return difference.x * difference.x + difference.y * difference.y
    }

    /// Moves the points (64 x then 64 y) by minus the blended offset of nearby keys.
    public func apply(to points: [Float], keyCentres: [SIMD2<Double>?]) -> [Float] {
        let count = points.count / 2
        var result = points
        let twoSigmaSquared = 2 * Self.blendSigma * Self.blendSigma
        for index in 0 ..< count {
            let point = SIMD2(Double(points[index]), Double(points[count + index]))
            var shift = SIMD2<Double>(0, 0)
            var total = 0.0
            for letter in 0 ..< 26 {
                guard let centre = keyCentres[letter] else { continue }
                let weight = exp(-Self.squaredDistance(point, centre) / twoSigmaSquared)
                shift += weight * SIMD2(offsets[letter][0], offsets[letter][1])
                total += weight
            }
            guard total > 1e-12 else { continue }
            result[index] = Float(point.x - shift.x / total)
            result[count + index] = Float(point.y - shift.y / total)
        }
        return result
    }
}
