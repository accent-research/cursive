import Foundation

/// Ephemeral RAM-only online touch calibration (roadmap §4 Priority 2; `T2.1` hierarchical affine
/// upgrade): 2-stage orthogonal empirical-Bayes adaptation from confirmed words, shrunk toward a
/// conjugate prior and clamped to `maxOffset` key pitches.
///   - Stage 1: per-half mean translation (`left`, `right`) for rapid hand-posture shifts.
///   - Stage 2: regularized global 2×2 affine Jacobian (`affine`, 11 floats / 44 bytes) fitted on
///     half-demeaned residuals to capture radial thumb-arc scale, reach compression, and shear.
/// Handles `.nan`-padded `CVLX` v2 layouts cleanly. No disk I/O or persistence.
public nonisolated struct SessionTouchCalibration: Equatable, Sendable {
    /// Conjugate prior strength for Stage-1 per-half means (`sum / (priorCount + count)`).
    public static let priorCount: Float = 5.0
    /// Ridge prior strengths for Stage-2 normalized affine slopes (`dev_word`-tuned, 2026-12-27).
    public static let slopePriorX: Float = 8.0
    public static let slopePriorY: Float = 8.0
    /// Default downward thumb offset, matching `Autocorrection.ChannelModel.standard.motorMuY`.
    public static let priorMuY: Float = 0.14
    /// Clamps the combined learned offset to `[-maxOffset, maxOffset]` key pitches.
    public static let maxOffset: Float = 0.65
    /// Innovation gate: ignores outlier taps deviating more than this from the current adapted centre.
    public static let maxObservationResidual: Float = 0.80
    /// Key-centre geometry must match within this tolerance for stored observations to apply.
    public static let geometryTolerance: Float = 0.05

    public static let empty = SessionTouchCalibration()

    /// Residual sums for one keyboard half (left or right of the centre-x split).
    public struct HalfAccumulator: Equatable, Sendable {
        public var count: Float = 0
        public var sumResidualX: Float = 0
        public var sumResidualY: Float = 0
    }

    /// Sufficient statistics for Stage-2 normalized 2×2 affine Jacobian (`44` bytes).
    public struct AffineAccumulator: Equatable, Sendable {
        public var gXX: Float = 0
        public var gXY: Float = 0
        public var gYY: Float = 0
        public var bXX: Float = 0
        public var bXY: Float = 0
        public var bYX: Float = 0
        public var bYY: Float = 0
        public var leftSumUX: Float = 0
        public var leftSumUY: Float = 0
        public var rightSumUX: Float = 0
        public var rightSumUY: Float = 0
    }

    private struct LayoutBasis {
        var splitX: Float
        var meanX: Float
        var meanY: Float
        var rmsX: Float
        var rmsY: Float

        init?(_ keyCentres: [TapPoint]) {
            let valid = keyCentres.filter { !$0.x.isNaN && !$0.y.isNaN }
            guard valid.count >= 16 else { return nil }
            let sortedXs = valid.map(\.x).sorted()
            splitX = sortedXs[sortedXs.count / 2]
            let invCount = 1 / Float(valid.count)
            let avgX = valid.reduce(Float(0)) { $0 + $1.x } * invCount
            let avgY = valid.reduce(Float(0)) { $0 + $1.y } * invCount
            meanX = avgX
            meanY = avgY
            let varX = valid.reduce(Float(0)) { $0 + ($1.x - avgX) * ($1.x - avgX) } * invCount
            let varY = valid.reduce(Float(0)) { $0 + ($1.y - avgY) * ($1.y - avgY) } * invCount
            rmsX = max(sqrt(varX), 0.5)
            rmsY = max(sqrt(varY), 0.5)
        }

        func normalized(_ centre: TapPoint) -> (normX: Float, normY: Float) {
            ((centre.x - meanX) / rmsX, (centre.y - meanY) / rmsY)
        }
    }

    public private(set) var left = HalfAccumulator()
    public private(set) var right = HalfAccumulator()
    public private(set) var affine = AffineAccumulator()
    private var referenceCentres: [TapPoint] = []

    public var isEmpty: Bool { left.count.isZero && right.count.isZero }

    public init() {}

    public mutating func reset() {
        left = HalfAccumulator()
        right = HalfAccumulator()
        affine = AffineAccumulator()
        referenceCentres = []
    }

    /// The centre-x boundary between halves over valid keys (`centre.x <= split` is left).
    public static func splitX(for keyCentres: [TapPoint]) -> Float {
        let validXs = keyCentres.filter { !$0.x.isNaN && !$0.y.isNaN }.map(\.x).sorted()
        return validXs.isEmpty ? 4.5 : validXs[validXs.count / 2]
    }

    public func leftOffset() -> TapPoint { shrunkOffset(left) }

    public func rightOffset() -> TapPoint { shrunkOffset(right) }

    private func rawHalfMean(_ acc: HalfAccumulator) -> (x: Float, y: Float) {
        guard !acc.count.isZero else { return (0, 0) }
        let denominator = Self.priorCount + acc.count
        return (acc.sumResidualX / denominator, acc.sumResidualY / denominator)
    }

    private func shrunkOffset(_ acc: HalfAccumulator) -> TapPoint {
        let raw = rawHalfMean(acc)
        return TapPoint(
            x: Self.clampOffset(raw.x),
            y: Self.clampOffset(raw.y)
        )
    }

    private static func clampOffset(_ value: Float) -> Float {
        min(max(value, -maxOffset), maxOffset)
    }

    private func matchesGeometry(_ centres: [TapPoint]) -> Bool {
        guard referenceCentres.count == centres.count else { return false }
        return zip(referenceCentres, centres).allSatisfy { lhs, rhs in
            let lhsNaN = lhs.x.isNaN || lhs.y.isNaN
            let rhsNaN = rhs.x.isNaN || rhs.y.isNaN
            if lhsNaN || rhsNaN { return lhsNaN == rhsNaN }
            return abs(lhs.x - rhs.x) <= Self.geometryTolerance && abs(lhs.y - rhs.y) <= Self.geometryTolerance
        }
    }

    /// Normalized 2×2 affine Jacobian fitted on half-demeaned residuals:
    /// `deltaAffine = (normX * jXX + normY * jYX, normX * jXY + normY * jYY)`.
    public struct AffineJacobian: Equatable, Sendable {
        public var jXX: Float = 0
        public var jXY: Float = 0
        public var jYX: Float = 0
        public var jYY: Float = 0
    }

    public func affineJacobian() -> AffineJacobian {
        guard !isEmpty else { return AffineJacobian() }
        let rawLeft = rawHalfMean(left)
        let rawRight = rawHalfMean(right)
        let rhsXX = affine.bXX - affine.leftSumUX * rawLeft.x - affine.rightSumUX * rawRight.x
        let rhsXY = affine.bXY - affine.leftSumUX * rawLeft.y - affine.rightSumUX * rawRight.y
        let rhsYX = affine.bYX - affine.leftSumUY * rawLeft.x - affine.rightSumUY * rawRight.x
        let rhsYY = affine.bYY - affine.leftSumUY * rawLeft.y - affine.rightSumUY * rawRight.y
        let a11 = affine.gXX + Self.slopePriorX
        let a22 = affine.gYY + Self.slopePriorY
        let a12 = affine.gXY
        let det = a11 * a22 - a12 * a12
        return AffineJacobian(
            jXX: (a22 * rhsXX - a12 * rhsYX) / det,
            jXY: (a22 * rhsXY - a12 * rhsYY) / det,
            jYX: (a11 * rhsYX - a12 * rhsXX) / det,
            jYY: (a11 * rhsYY - a12 * rhsXY) / det
        )
    }

    /// Combined clamped offset at `centre` within `keyCentres` (Stage-1 half + Stage-2 affine).
    public func offset(for centre: TapPoint, in keyCentres: [TapPoint]) -> TapPoint {
        guard !isEmpty, !centre.x.isNaN, !centre.y.isNaN,
              matchesGeometry(keyCentres), let basis = LayoutBasis(keyCentres)
        else { return TapPoint(x: 0, y: 0) }
        let rawLeft = rawHalfMean(left)
        let rawRight = rawHalfMean(right)
        let jac = affineJacobian()
        let half = centre.x <= basis.splitX ? rawLeft : rawRight
        let (normX, normY) = basis.normalized(centre)
        return TapPoint(
            x: Self.clampOffset(half.x + normX * jac.jXX + normY * jac.jYX),
            y: Self.clampOffset(half.y + normX * jac.jXY + normY * jac.jYY)
        )
    }

    /// Records one confirmed word's taps against the physical key centres (never calibrated ones).
    public mutating func recordConfirmedWord(
        _ word: String,
        tapContext: TapContext,
        script: ScriptAlphabet? = nil,
        priorMuY: Float = SessionTouchCalibration.priorMuY
    ) {
        guard let key = LexiconFormat.key(for: word, script: script), !key.isEmpty,
              key.count == tapContext.points.count,
              tapContext.keyCentres.count <= LexiconFormat.maxAlphabetSize,
              let basis = LayoutBasis(tapContext.keyCentres)
        else { return }
        let centres = tapContext.keyCentres
        if !referenceCentres.isEmpty, !matchesGeometry(centres) {
            reset()
        }
        if referenceCentres.isEmpty {
            referenceCentres = centres
        }
        let refCentres = isEmpty ? centres : (calibrated(tapContext).calibratedCentres ?? centres)
        for (idx, letter) in key.enumerated() where Int(letter) < centres.count {
            let centre = centres[Int(letter)]
            guard !centre.x.isNaN, !centre.y.isNaN else { continue }
            recordTap(
                centre: centre, reference: refCentres[Int(letter)],
                point: tapContext.points[idx], basis: basis, priorMuY: priorMuY
            )
        }
    }

    private mutating func recordTap(
        centre: TapPoint, reference: TapPoint, point: TapPoint, basis: LayoutBasis, priorMuY: Float
    ) {
        let innovX = point.x - reference.x
        let innovY = point.y - reference.y - priorMuY
        guard abs(innovX) <= Self.maxObservationResidual,
              abs(innovY) <= Self.maxObservationResidual
        else { return }
        let residualX = point.x - centre.x
        let residualY = point.y - centre.y - priorMuY
        let (normX, normY) = basis.normalized(centre)
        affine.gXX += normX * normX
        affine.gXY += normX * normY
        affine.gYY += normY * normY
        affine.bXX += normX * residualX
        affine.bXY += normX * residualY
        affine.bYX += normY * residualX
        affine.bYY += normY * residualY
        if centre.x <= basis.splitX {
            left.count += 1
            left.sumResidualX += residualX
            left.sumResidualY += residualY
            affine.leftSumUX += normX
            affine.leftSumUY += normY
        } else {
            right.count += 1
            right.sumResidualX += residualX
            right.sumResidualY += residualY
            affine.rightSumUX += normX
            affine.rightSumUY += normY
        }
    }

    /// The same `tapContext` with `calibratedCentres` filled in, or unchanged when no calibration
    /// applies (empty, wrong geometry, or invalid key-centre count).
    public func calibrated(_ tapContext: TapContext) -> TapContext {
        guard !isEmpty, matchesGeometry(tapContext.keyCentres),
              let basis = LayoutBasis(tapContext.keyCentres)
        else { return tapContext }
        let rawLeft = rawHalfMean(left)
        let rawRight = rawHalfMean(right)
        let jac = affineJacobian()
        let shifted = tapContext.keyCentres.map { centre in
            guard !centre.x.isNaN, !centre.y.isNaN else { return centre }
            let half = centre.x <= basis.splitX ? rawLeft : rawRight
            let (normX, normY) = basis.normalized(centre)
            let dx = Self.clampOffset(half.x + normX * jac.jXX + normY * jac.jYX)
            let dy = Self.clampOffset(half.y + normX * jac.jXY + normY * jac.jYY)
            return TapPoint(x: centre.x + dx, y: centre.y + dy)
        }
        return TapContext(
            points: tapContext.points, keyCentres: tapContext.keyCentres, calibratedCentres: shifted
        )
    }
}
