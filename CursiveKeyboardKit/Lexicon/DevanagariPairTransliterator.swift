import Foundation

/// Memory-mapped Pair 4-gram (`CPAR` v1) graphone transliterator for Hindi (`hi`) Hinglish input
/// (`scripts/dictionary/hindi_pair_model.py`, `docs/decisions.md` T2.2).
///
/// Stores quantized `Int16` conditional log-probabilities (`× 0.005` nats) and ARPA backoff
/// weights directly in clean mapped pages (`0 KB` dirty heap for n-gram arrays).
public final nonisolated class DevanagariPairTransliterator: @unchecked Sendable {
    public static let magic: UInt32 = 0x5241_5043 // "CPAR" little-endian
    public static let version: UInt32 = 1
    public static let headerSize = 32
    public static let maxGraphones = 252
    public static let step: Float = 0.005

    public struct Hypothesis: Equatable, Sendable {
        public var text: String
        public var score: Float

        public init(text: String, score: Float) {
            self.text = text
            self.score = score
        }
    }

    struct Graphone {
        var id: UInt8
        var srcBytes: [UInt8]
        var dst: String
        var startsWithCombining: Bool
    }

    struct Header {
        var graphoneCount: Int
        var bosID: UInt8
        var eosID: UInt8
        var biCount: Int
        var triCount: Int
        var quadCount: Int
        var ctx2Count: Int
        var ctx3Count: Int
    }

    struct Offsets {
        var uniScores: Int
        var bo1Scores: Int
        var biKeys: Int
        var biScores: Int
        var ctx2Keys: Int
        var bo2Scores: Int
        var triKeys: Int
        var triScores: Int
        var ctx3Keys: Int
        var bo3Scores: Int
        var quadKeys: Int
        var quadScores: Int
    }

    private struct BeamState {
        var text: String
        var prev0: UInt8
        var prev1: UInt8
        var prev2: UInt8
        var score: Float
    }

    private struct HistoryKey: Hashable {
        var text: String
        var prev1: UInt8
        var prev2: UInt8
    }

    public let graphoneCount: Int
    private let data: Data
    private let bosID: UInt8
    private let eosID: UInt8
    private let biCount: Int
    private let triCount: Int
    private let quadCount: Int
    private let ctx2Count: Int
    private let ctx3Count: Int
    private let offsets: Offsets
    private let byFirstByte: [[Graphone]]

    public convenience init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    public init?(data: Data) {
        guard data.count >= Self.headerSize, let header = Self.parseHeader(data) else { return nil }
        guard let parsed = Self.parseGraphones(data, count: header.graphoneCount) else { return nil }
        guard let offsets = Self.computeOffsets(
            start: parsed.endOffset, header: header, dataCount: data.count
        ) else { return nil }
        self.data = data
        self.graphoneCount = header.graphoneCount
        self.bosID = header.bosID
        self.eosID = header.eosID
        self.biCount = header.biCount
        self.triCount = header.triCount
        self.quadCount = header.quadCount
        self.ctx2Count = header.ctx2Count
        self.ctx3Count = header.ctx3Count
        self.offsets = offsets
        self.byFirstByte = parsed.buckets
    }

    /// Beam-decodes `latin` into ranked Devanagari hypotheses (best first).
    public func transliterate(
        _ latin: String, beamWidth: Int = 16, limit: Int = 6
    ) -> [Hypothesis] {
        let bytes = latin.lowercased().utf8.filter { $0 >= 97 && $0 <= 122 }
        let length = bytes.count
        guard length >= 1, length <= 28, beamWidth > 0, limit > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            var buckets = [[BeamState]](repeating: [], count: length + 1)
            buckets[0] = [BeamState(text: "", prev0: bosID, prev1: bosID, prev2: bosID, score: 0)]
            for pos in 0 ..< length {
                let active = Self.pruneStates(buckets[pos], width: beamWidth)
                buckets[pos] = []
                guard !active.isEmpty else { continue }
                let candidates = byFirstByte[Int(bytes[pos] - 97)]
                for state in active {
                    expandState(state, pos: pos, bytes: bytes, candidates: candidates, raw: raw, into: &buckets)
                }
            }
            var bestByText: [String: Float] = [:]
            for state in buckets[length] where !state.text.isEmpty {
                let total = state.score + logScore(raw, state.prev0, state.prev1, state.prev2, eosID)
                if let prev = bestByText[state.text], prev >= total { continue }
                bestByText[state.text] = total
            }
            return bestByText.sorted { lhs, rhs in
                lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
            }
            .prefix(limit)
            .map { Hypothesis(text: $0.key, score: $0.value) }
        }
    }

    private func expandState( // swiftlint:disable:this function_parameter_count
        _ state: BeamState,
        pos: Int,
        bytes: [UInt8],
        candidates: [Graphone],
        raw: UnsafeRawBufferPointer,
        into buckets: inout [[BeamState]]
    ) {
        let remaining = bytes.count - pos
        for item in candidates {
            let srcLen = item.srcBytes.count
            guard srcLen <= remaining else { continue }
            if state.text.isEmpty, item.startsWithCombining { continue }
            var matched = true
            for offset in 1 ..< srcLen where bytes[pos + offset] != item.srcBytes[offset] {
                matched = false
                break
            }
            guard matched else { continue }
            let nextScore = state.score + logScore(raw, state.prev0, state.prev1, state.prev2, item.id)
            buckets[pos + srcLen].append(BeamState(
                text: state.text + item.dst, prev0: state.prev1, prev1: state.prev2, prev2: item.id, score: nextScore
            ))
        }
    }

    private static func pruneStates(_ states: [BeamState], width: Int) -> [BeamState] {
        guard !states.isEmpty else { return [] }
        var merged: [HistoryKey: BeamState] = [:]
        merged.reserveCapacity(states.count)
        for state in states {
            let key = HistoryKey(text: state.text, prev1: state.prev1, prev2: state.prev2)
            if let existing = merged[key], existing.score >= state.score { continue }
            merged[key] = state
        }
        return Array(merged.values.sorted { $0.score > $1.score }.prefix(width))
    }

    private func logScore(
        _ raw: UnsafeRawBufferPointer, _ first: UInt8, _ second: UInt8, _ third: UInt8, _ target: UInt8
    ) -> Float {
        var backoff: Float = 0
        if quadCount > 0 {
            let qKey = (UInt32(first) << 24) | (UInt32(second) << 16) | (UInt32(third) << 8) | UInt32(target)
            if let idx = Self.findU32(raw, qKey, base: offsets.quadKeys, count: quadCount) {
                return Self.i16(raw, offsets.quadScores + 2 * idx)
            }
            let c3Key = (UInt32(first) << 16) | (UInt32(second) << 8) | UInt32(third)
            if let idx = Self.findU32(raw, c3Key, base: offsets.ctx3Keys, count: ctx3Count) {
                backoff += Self.i16(raw, offsets.bo3Scores + 2 * idx)
            }
        }
        if triCount > 0 {
            let tKey = (UInt32(second) << 16) | (UInt32(third) << 8) | UInt32(target)
            if let idx = Self.findU32(raw, tKey, base: offsets.triKeys, count: triCount) {
                return backoff + Self.i16(raw, offsets.triScores + 2 * idx)
            }
            let c2Key = (UInt16(second) << 8) | UInt16(third)
            if let idx = Self.findU16(raw, c2Key, base: offsets.ctx2Keys, count: ctx2Count) {
                backoff += Self.i16(raw, offsets.bo2Scores + 2 * idx)
            }
        }
        if biCount > 0 {
            let bKey = (UInt16(third) << 8) | UInt16(target)
            if let idx = Self.findU16(raw, bKey, base: offsets.biKeys, count: biCount) {
                return backoff + Self.i16(raw, offsets.biScores + 2 * idx)
            }
        }
        backoff += Self.i16(raw, offsets.bo1Scores + 2 * Int(third))
        return backoff + Self.i16(raw, offsets.uniScores + 2 * Int(target))
    }
}

private extension DevanagariPairTransliterator {
    static func parseHeader(_ data: Data) -> Header? {
        data.withUnsafeBytes { raw in
            let magic = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let ver = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let count = Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt16.self)))
            let bos = raw[10]
            let eos = raw[11]
            let biCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self)))
            let triCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)))
            let quadCount = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self)))
            let ctx2Count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)))
            let ctx3Count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 28, as: UInt32.self)))
            guard magic == Self.magic, ver == Self.version,
                  count >= 1, count <= Self.maxGraphones,
                  bos != eos, Int(bos) >= count, Int(eos) >= count
            else { return nil }
            return Header(
                graphoneCount: count, bosID: bos, eosID: eos,
                biCount: biCount, triCount: triCount, quadCount: quadCount,
                ctx2Count: ctx2Count, ctx3Count: ctx3Count
            )
        }
    }

    static func parseGraphones(
        _ data: Data, count: Int
    ) -> (buckets: [[Graphone]], endOffset: Int)? {
        var buckets = [[Graphone]](repeating: [], count: 26)
        var offset = Self.headerSize
        let valid = data.withUnsafeBytes { raw -> Bool in
            for idx in 0 ..< count {
                guard offset + 2 <= raw.count else { return false }
                let srcLen = Int(raw[offset])
                let dstLen = Int(raw[offset + 1])
                offset += 2
                guard srcLen >= 1, srcLen <= 3, dstLen >= 0, dstLen <= 16,
                      offset + srcLen + dstLen <= raw.count
                else { return false }
                var srcBytes: [UInt8] = []
                srcBytes.reserveCapacity(srcLen)
                for byteIdx in 0 ..< srcLen {
                    let byte = raw[offset + byteIdx]
                    guard byte >= 97, byte <= 122 else { return false }
                    srcBytes.append(byte)
                }
                offset += srcLen
                let dstSlice = UnsafeRawBufferPointer(rebasing: raw[offset ..< offset + dstLen])
                // swiftlint:disable:next optional_data_string_conversion
                let dst = String(decoding: dstSlice, as: UTF8.self)
                offset += dstLen
                buckets[Int(srcBytes[0] - 97)].append(Graphone(
                    id: UInt8(idx), srcBytes: srcBytes, dst: dst,
                    startsWithCombining: startsWithCombiningMark(dst)
                ))
            }
            return true
        }
        guard valid else { return nil }
        let paddedEnd = (offset + 3) / 4 * 4
        return paddedEnd <= data.count ? (buckets, paddedEnd) : nil
    }

    static func computeOffsets(start: Int, header: Header, dataCount: Int) -> Offsets? {
        func pad4(_ value: Int) -> Int { (value + 3) / 4 * 4 }
        var cursor = start
        let uniScores = cursor; cursor += 256 * 2
        let bo1Scores = cursor; cursor += 256 * 2
        let biKeys = cursor; cursor += pad4(2 * header.biCount)
        let biScores = cursor; cursor += pad4(2 * header.biCount)
        let ctx2Keys = cursor; cursor += pad4(2 * header.ctx2Count)
        let bo2Scores = cursor; cursor += pad4(2 * header.ctx2Count)
        let triKeys = cursor; cursor += pad4(4 * header.triCount)
        let triScores = cursor; cursor += pad4(2 * header.triCount)
        let ctx3Keys = cursor; cursor += pad4(4 * header.ctx3Count)
        let bo3Scores = cursor; cursor += pad4(2 * header.ctx3Count)
        let quadKeys = cursor; cursor += pad4(4 * header.quadCount)
        let quadScores = cursor; cursor += pad4(2 * header.quadCount)
        guard cursor <= dataCount else { return nil }
        return Offsets(
            uniScores: uniScores, bo1Scores: bo1Scores,
            biKeys: biKeys, biScores: biScores,
            ctx2Keys: ctx2Keys, bo2Scores: bo2Scores,
            triKeys: triKeys, triScores: triScores,
            ctx3Keys: ctx3Keys, bo3Scores: bo3Scores,
            quadKeys: quadKeys, quadScores: quadScores
        )
    }

    static func startsWithCombiningMark(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        let val = scalar.value
        return (val >= 0x093A && val <= 0x094F)
            || (val >= 0x0901 && val <= 0x0903)
            || val == 0x093C || val == 0x0962 || val == 0x0963
    }

    @inline(__always)
    static func i16(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> Float {
        Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))) * step
    }

    @inline(__always)
    static func findU16(_ raw: UnsafeRawBufferPointer, _ target: UInt16, base: Int, count: Int) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) >> 1
            let val = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: base + 2 * mid, as: UInt16.self))
            if val == target { return mid }
            if val < target { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    @inline(__always)
    static func findU32(_ raw: UnsafeRawBufferPointer, _ target: UInt32, base: Int, count: Int) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) >> 1
            let val = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 4 * mid, as: UInt32.self))
            if val == target { return mid }
            if val < target { low = mid + 1 } else { high = mid }
        }
        return nil
    }
}
