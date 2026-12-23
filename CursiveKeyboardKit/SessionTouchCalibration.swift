import Foundation

/// Ephemeral RAM-only online touch calibration (roadmap §4 Priority 2): per-half learned touch
/// offsets from confirmed words, shrunk toward a conjugate prior and clamped to `maxOffset` key
/// pitches. No disk I/O, no persistence — it lives only for the current session.
public nonisolated struct SessionTouchCalibration: Equatable, Sendable {
    /// Conjugate prior strength (tuned on noisy_typing dev, 2026-12-13): the learned mean is
    /// `sum / (priorCount + count)`.
    public static let priorCount: Float = 5.0
    /// Default downward thumb offset, matching `Autocorrection.ChannelModel.standard.motorMuY`.
    public static let priorMuY: Float = 0.14
    /// Clamps the learned offset to `[-maxOffset, maxOffset]` key pitches.
    public static let maxOffset: Float = 0.35
    /// Ignores outlier taps where `abs(rx) > maxObservationResidual` or `abs(ry) > ...`.
    public static let maxObservationResidual: Float = 0.75
    /// Key-centre geometry must match within this tolerance for stored observations to apply.
    public static let geometryTolerance: Float = 0.05

    public static let empty = SessionTouchCalibration()

    /// Residual sums for one keyboard half (left or right of the centre-x split).
    public struct HalfAccumulator: Equatable, Sendable {
        public var count: Float = 0
        public var sumResidualX: Float = 0
        public var sumResidualY: Float = 0
    }

    public private(set) var left = HalfAccumulator()
    public private(set) var right = HalfAccumulator()
    private var referenceCentres: [TapPoint] = []

    public var isEmpty: Bool { left.count.isZero && right.count.isZero }

    public init() {}

    public mutating func reset() {
        left = HalfAccumulator()
        right = HalfAccumulator()
        referenceCentres = []
    }

    /// The centre-x boundary between halves: keys with `centre.x <= split` are left, above it right.
    public static func splitX(for keyCentres: [TapPoint]) -> Float {
        let sortedXs = keyCentres.map(\.x).sorted()
        return sortedXs.isEmpty ? 4.5 : sortedXs[sortedXs.count / 2]
    }

    public func leftOffset() -> TapPoint { shrunkOffset(left) }

    public func rightOffset() -> TapPoint { shrunkOffset(right) }

    private func shrunkOffset(_ acc: HalfAccumulator) -> TapPoint {
        guard !acc.count.isZero else { return TapPoint(x: 0, y: 0) }
        let denominator = Self.priorCount + acc.count
        let dx = min(max(acc.sumResidualX / denominator, -Self.maxOffset), Self.maxOffset)
        let dy = min(max(acc.sumResidualY / denominator, -Self.maxOffset), Self.maxOffset)
        return TapPoint(x: dx, y: dy)
    }

    private func matchesGeometry(_ centres: [TapPoint]) -> Bool {
        guard referenceCentres.count == centres.count else { return false }
        return zip(referenceCentres, centres).allSatisfy {
            abs($0.x - $1.x) <= Self.geometryTolerance && abs($0.y - $1.y) <= Self.geometryTolerance
        }
    }

    /// Records one confirmed word's taps against the physical key centres (never calibrated ones).
    public mutating func recordConfirmedWord(
        _ word: String,
        tapContext: TapContext,
        priorMuY: Float = SessionTouchCalibration.priorMuY
    ) {
        guard let key = LexiconFormat.key(for: word), !key.isEmpty,
              key.count == tapContext.points.count,
              tapContext.keyCentres.count >= 22,
              tapContext.keyCentres.count <= LexiconFormat.maxAlphabetSize
        else { return }
        let centres = tapContext.keyCentres
        if !referenceCentres.isEmpty, !matchesGeometry(centres) {
            reset()
        }
        if referenceCentres.isEmpty {
            referenceCentres = centres
        }
        let split = Self.splitX(for: centres)
        for (idx, letter) in key.enumerated() where Int(letter) < centres.count && !centres[Int(letter)].x.isNaN {
            recordTap(
                centre: centres[Int(letter)], point: tapContext.points[idx],
                split: split, priorMuY: priorMuY
            )
        }
    }

    private mutating func recordTap(
        centre: TapPoint, point: TapPoint, split: Float, priorMuY: Float
    ) {
        let residualX = point.x - centre.x
        let residualY = point.y - centre.y - priorMuY
        guard abs(residualX) <= Self.maxObservationResidual,
              abs(residualY) <= Self.maxObservationResidual
        else { return }
        if centre.x <= split {
            left.count += 1
            left.sumResidualX += residualX
            left.sumResidualY += residualY
        } else {
            right.count += 1
            right.sumResidualX += residualX
            right.sumResidualY += residualY
        }
    }

    /// The same `tapContext` with `calibratedCentres` filled in, or unchanged when no calibration
    /// applies (empty, wrong geometry, or invalid key-centre count).
    public func calibrated(_ tapContext: TapContext) -> TapContext {
        guard !isEmpty, tapContext.keyCentres.count == referenceCentres.count, matchesGeometry(tapContext.keyCentres)
        else { return tapContext }
        let split = Self.splitX(for: tapContext.keyCentres)
        let dLeft = leftOffset()
        let dRight = rightOffset()
        let shifted = tapContext.keyCentres.map { centre in
            guard !centre.x.isNaN else { return centre }
            let delta = centre.x <= split ? dLeft : dRight
            return TapPoint(x: centre.x + delta.x, y: centre.y + delta.y)
        }
        return TapContext(
            points: tapContext.points, keyCentres: tapContext.keyCentres, calibratedCentres: shifted
        )
    }
}
