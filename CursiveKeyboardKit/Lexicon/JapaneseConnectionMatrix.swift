import Foundation

/// Memory-mapped compact POS-class transition matrix (`CCON` v1) for Japanese Kana-Kanji
/// sentence conversion (`scripts/dictionary/build_japanese_pack.py`). Maps each `ja.lexicon`
/// entry index to `(leftClass, rightClass)` over `classes` quantized Mozc grammatical classes
/// and provides O(1) transition score lookups directly from clean mapped pages (`0 KB` heap).
public final nonisolated class JapaneseConnectionMatrix: @unchecked Sendable {
    public static let magic: UInt32 = 0x4E4F_4343 // "CCON" little-endian
    public static let version: UInt32 = 1
    public static let headerSize = 32
    public static let maxClasses = 512

    public let entryCount: Int
    public let classCount: Int
    public let bosClass: Int
    public let step: Float

    private let data: Data
    private let pairsOffset: Int
    private let matrixOffset: Int

    public convenience init?(contentsOf url: URL, expectedEntries: Int? = nil) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data, expectedEntries: expectedEntries)
    }

    private struct Header {
        var magic: UInt32
        var version: UInt32
        var entries: Int
        var classes: Int
        var bos: Int
        var step: Float
    }

    public init?(data: Data, expectedEntries: Int? = nil) {
        guard data.count >= Self.headerSize else { return nil }
        let header = data.withUnsafeBytes { raw -> Header in
            Header(
                magic: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)),
                version: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
                entries: Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))),
                classes: Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))),
                bos: Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))),
                step: Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self)))
            )
        }
        guard header.magic == Self.magic, header.version == Self.version,
              header.entries > 0, header.classes > 0, header.classes <= Self.maxClasses,
              header.bos >= 0, header.bos < header.classes,
              header.step.isFinite, header.step > 0
        else { return nil }
        if let expectedEntries, header.entries != expectedEntries {
            return nil
        }
        let pairsOffset = Self.headerSize
        let paddedPairsBytes = header.entries * 4
        let matrixOffset = pairsOffset + paddedPairsBytes
        let matrixBytes = header.classes * header.classes
        guard data.count == matrixOffset + matrixBytes else { return nil }
        self.data = data
        self.entryCount = header.entries
        self.classCount = header.classes
        self.bosClass = header.bos
        self.step = header.step
        self.pairsOffset = pairsOffset
        self.matrixOffset = matrixOffset
    }

    @inline(__always)
    public func transitionScore(fromPrevEntry prevEntry: Int?, toEntry nextEntry: Int) -> Float {
        guard nextEntry >= 0, nextEntry < entryCount else { return 0 }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Float in
            let right0: Int
            let right1: Int
            if let prevEntry, prevEntry >= 0, prevEntry < entryCount {
                let prevBase = pairsOffset + prevEntry * 4
                right0 = Int(raw[prevBase + 1])
                right1 = Int(raw[prevBase + 3])
            } else {
                right0 = bosClass
                right1 = bosClass
            }
            let nextBase = pairsOffset + nextEntry * 4
            let left0 = Int(raw[nextBase])
            let left1 = Int(raw[nextBase + 2])
            guard right0 < classCount, right1 < classCount, left0 < classCount, left1 < classCount else { return 0 }
            let d00 = Int8(bitPattern: raw[matrixOffset + right0 * classCount + left0])
            let d01 = Int8(bitPattern: raw[matrixOffset + right0 * classCount + left1])
            let d10 = Int8(bitPattern: raw[matrixOffset + right1 * classCount + left0])
            let d11 = Int8(bitPattern: raw[matrixOffset + right1 * classCount + left1])
            let best = max(max(d00, d01), max(d10, d11))
            return Float(best) * step
        }
    }

    @inline(__always)
    public func eosScore(afterEntry lastEntry: Int) -> Float {
        guard lastEntry >= 0, lastEntry < entryCount else { return 0 }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Float in
            let base = pairsOffset + lastEntry * 4
            let right0 = Int(raw[base + 1])
            let right1 = Int(raw[base + 3])
            guard right0 < classCount, right1 < classCount else { return 0 }
            let delta0 = Int8(bitPattern: raw[matrixOffset + right0 * classCount + bosClass])
            let delta1 = Int8(bitPattern: raw[matrixOffset + right1 * classCount + bosClass])
            return Float(max(delta0, delta1)) * step
        }
    }
}
