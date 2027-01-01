@testable import CursiveKeyboardKit
import Foundation

/// Deterministic `CNG3` v5 binary fixture builder shared by `ShallowFusionAndCNG3v5Tests`.
enum CNG3v5Fixture {
    struct WordCode {
        var word: Int
        var code: Int
    }

    struct BigramRow {
        var from: Int
        var to: Int
        var code: Int
    }

    struct Ctx2Row {
        var first: Int
        var second: Int
        var bo2Code: Int
        var tris: [WordCode]
    }

    struct Ctx3Row {
        var zeroth: Int
        var first: Int
        var second: Int
        var bo3Code: Int
        var quads: [WordCode]
    }

    struct Spec {
        var lexicon: Lexicon
        var rawUnigrams: [UInt8]
        var knUnigrams: [UInt8]
        var biBook: [Float]
        var triBook: [Float]
        var quadBook: [Float]
        var bo1Book: [Float]
        var bo2Book: [Float]
        var bo3Book: [Float]
        var uniBackoff: [UInt8]
        var bigrams: [BigramRow]
        var ctx2: [Ctx2Row]
        var ctx3: [Ctx3Row]
    }

    private struct PairKey: Hashable, Comparable {
        var first: Int
        var second: Int

        static func < (lhs: PairKey, rhs: PairKey) -> Bool {
            (lhs.first, lhs.second) < (rhs.first, rhs.second)
        }
    }

    private struct BucketEntry {
        var zeroth: Int
        var bo3Code: Int
        var quads: [WordCode]
    }

    private static func appendU32(_ data: inout Data, _ value: UInt32) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func appendF32(_ data: inout Data, _ value: Float) {
        appendU32(&data, value.bitPattern)
    }

    private static func pad4(_ data: inout Data) {
        while !data.count.isMultiple(of: 4) { data.append(0) }
    }

    private static func appendEntry3(_ data: inout Data, _ word: Int, _ code: Int) {
        let packed = UInt32(word & 0x3FFFF) | (UInt32(code & 0x3F) << 18)
        data.append(UInt8(packed & 0xFF))
        data.append(UInt8((packed >> 8) & 0xFF))
        data.append(UInt8((packed >> 16) & 0xFF))
    }

    private static func appendStarts(_ data: inout Data, keys: [Int], count: Int) {
        var pos = 0
        for idx in 0 ... count {
            while pos < keys.count, keys[pos] < idx { pos += 1 }
            appendU32(&data, UInt32(pos))
        }
    }

    private static func appendHeader(_ out: inout Data, spec: Spec, counts: [Int]) {
        let entries = spec.lexicon.entryCount
        let step: Float = 0.1
        let knStep: Float = 0.08
        let rawSum = spec.rawUnigrams.prefix(entries).reduce(0.0) { $0 + exp(-Double($1) * Double(step)) }
        let knSum = spec.knUnigrams.enumerated().reduce(0.0) { acc, item in
            item.offset == entries ? acc : acc + exp(-Double(item.element) * Double(knStep))
        }
        out.append(contentsOf: "CNG3".utf8)
        appendU32(&out, 5)
        for value in counts { appendU32(&out, UInt32(value)) }
        appendU32(&out, UInt32(spec.biBook.count))
        appendF32(&out, step)
        appendU32(&out, UInt32(entries))
        appendU32(&out, 0)
        appendF32(&out, Float(log(rawSum)))
        appendU32(&out, UInt32(spec.bo1Book.count))
        appendF32(&out, knStep)
        appendF32(&out, Float(log(knSum)))
    }

    private static func appendCodebooks(_ out: inout Data, spec: Spec) {
        out.append(contentsOf: spec.rawUnigrams)
        pad4(&out)
        out.append(contentsOf: spec.knUnigrams)
        pad4(&out)
        for book in [spec.biBook, spec.triBook, spec.quadBook, spec.bo1Book, spec.bo2Book, spec.bo3Book] {
            for val in book { appendF32(&out, val) }
        }
        out.append(contentsOf: spec.uniBackoff)
        pad4(&out)
    }

    private static func appendHigherOrder(
        _ out: inout Data, sortedKeys: [PairKey], c2Map: [PairKey: Ctx2Row], c3Buckets: [[BucketEntry]]
    ) {
        var tEntries: [WordCode] = []
        for pair in sortedKeys {
            appendU32(&out, UInt32(tEntries.count))
            tEntries.append(contentsOf: (c2Map[pair]?.tris ?? []).sorted { $0.word < $1.word })
        }
        appendU32(&out, UInt32(tEntries.count))
        for item in tEntries { appendEntry3(&out, item.word, item.code) }
        pad4(&out)

        var c3Flat: [BucketEntry] = []
        for bucket in c3Buckets {
            appendU32(&out, UInt32(c3Flat.count))
            c3Flat.append(contentsOf: bucket.sorted { $0.zeroth < $1.zeroth })
        }
        appendU32(&out, UInt32(c3Flat.count))
        for item in c3Flat { appendEntry3(&out, item.zeroth, item.bo3Code) }
        pad4(&out)

        var qEntries: [WordCode] = []
        for item in c3Flat {
            appendU32(&out, UInt32(qEntries.count))
            qEntries.append(contentsOf: item.quads)
        }
        appendU32(&out, UInt32(qEntries.count))
        for item in qEntries { appendEntry3(&out, item.word, item.code) }
        pad4(&out)
    }

    static func build(_ spec: Spec) -> Data {
        let vocab = spec.lexicon.entryCount + 2
        let sortedBi = spec.bigrams.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
        let c2Map = Dictionary(
            uniqueKeysWithValues: spec.ctx2.map { (PairKey(first: $0.first, second: $0.second), $0) }
        )
        let sortedKeys = Set(c2Map.keys)
            .union(spec.ctx3.map { PairKey(first: $0.first, second: $0.second) })
            .sorted()
        let c2Index = Dictionary(uniqueKeysWithValues: sortedKeys.enumerated().map { ($0.element, $0.offset) })
        var c3Buckets = [[BucketEntry]](repeating: [], count: sortedKeys.count)
        for item in spec.ctx3 {
            if let idx = c2Index[PairKey(first: item.first, second: item.second)] {
                let orderedQuads = item.quads.sorted { $0.word < $1.word }
                c3Buckets[idx].append(BucketEntry(zeroth: item.zeroth, bo3Code: item.bo3Code, quads: orderedQuads))
            }
        }
        let triCount = sortedKeys.reduce(0) { $0 + (c2Map[$1]?.tris.count ?? 0) }
        let quadCount = spec.ctx3.reduce(0) { $0 + $1.quads.count }

        var out = Data()
        let counts = [vocab, sortedBi.count, sortedKeys.count, triCount, spec.ctx3.count, quadCount]
        appendHeader(&out, spec: spec, counts: counts)
        appendCodebooks(&out, spec: spec)
        appendStarts(&out, keys: sortedBi.map(\.from), count: vocab)
        for item in sortedBi { appendEntry3(&out, item.to, item.code) }
        pad4(&out)
        appendStarts(&out, keys: sortedKeys.map(\.first), count: vocab)
        for pair in sortedKeys { appendEntry3(&out, pair.second, c2Map[pair]?.bo2Code ?? 0) }
        pad4(&out)
        appendHigherOrder(&out, sortedKeys: sortedKeys, c2Map: c2Map, c3Buckets: c3Buckets)
        return out
    }
}
