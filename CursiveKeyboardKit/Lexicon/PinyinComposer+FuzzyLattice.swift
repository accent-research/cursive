import Foundation

/// Fuzzy and spatial Pinyin syllable edge generator (`docs/decisions.md` T2.2).
/// Adds `0 KB` to language packs and feeds `PinyinComposer+FuzzySearch.swift`.
extension PinyinComposer {
    struct FuzzyQuery {
        var cleanBytes: [UInt8]
        var rawEnd: [Int]
        var explicitBreaks: Set<Int>
        var lexicons: [Lexicon]
        var tapContext: TapContext?
        var limit: Int
    }

    struct FuzzyResult {
        var fullMatches: [FuzzyWord]
        var sentences: [Candidate]
        var spatialPromotions: [FuzzyWord]
    }

    struct FuzzyWord {
        var spelling: String
        var frequency: UInt8
        var penalty: Float
        var spanLength: Int
        var syllableCount: Int
    }

    struct SyllableEdge {
        var end: Int
        var bytes: [UInt8]
        var penalty: Float
    }

    private struct SyllableEntry {
        var text: String
        var bytes: [UInt8]
    }

    static let maxFuzzyLength = 20
    static let maxLatticePenalty: Float = 4.8
    private static let maxEdgesPerSpan = 6

    private static let syllablesByLength: [[SyllableEntry]] = {
        var buckets = [[SyllableEntry]](repeating: [], count: 8)
        for text in PinyinComposer.validSyllables.sorted() {
            let bytes = text.utf8.map { $0 - 97 }
            if bytes.count < buckets.count {
                buckets[bytes.count].append(SyllableEntry(text: text, bytes: bytes))
            }
        }
        return buckets
    }()

    private static let exactBytesSet: Set<[UInt8]> = {
        Set(PinyinComposer.validSyllables.map { $0.utf8.map { $0 - 97 } })
    }()

    private static let qwertyMasks: [UInt32] = {
        let rows: [String: String] = [
            "a": "qwsz", "b": "vghn", "c": "xdfv", "d": "serfcx", "e": "wsdr",
            "f": "drtgvc", "g": "ftyhbv", "h": "gyujnb", "i": "ujko", "j": "huikmn",
            "k": "jiolm", "l": "kop", "m": "njk", "n": "bhjm", "o": "iklp",
            "p": "ol", "q": "wa", "r": "edft", "s": "awedxz", "t": "rfgy",
            "u": "yhji", "v": "cfgb", "w": "qase", "x": "zsdc", "y": "tghu", "z": "asx",
        ]
        var masks = [UInt32](repeating: 0, count: 26)
        for (letter, neighbors) in rows {
            guard let idx = letter.utf8.first.map({ Int($0 - 97) }) else { continue }
            for neighbor in neighbors.utf8 {
                masks[idx] |= 1 << Int(neighbor - 97)
            }
        }
        return masks
    }()

    @inline(__always)
    private static func isNeighbor(_ lhs: UInt8, _ rhs: UInt8) -> Bool {
        guard lhs < 26, rhs < 26 else { return false }
        return (qwertyMasks[Int(lhs)] & (1 << Int(rhs))) != 0
    }

    static func syllableEdges(
        from start: Int,
        cleanBytes: [UInt8],
        explicitBreaks: Set<Int>,
        tapContext: TapContext?
    ) -> [SyllableEdge] {
        var edges: [SyllableEdge] = []
        let maxEnd = min(cleanBytes.count, start + 7)
        for end in (start + 1) ... maxEnd {
            if end - start > 1, explicitBreaks.contains(end - 1) { break }
            let slice = Array(cleanBytes[start ..< end])
            var spanBest: [[UInt8]: Float] = [:]
            if exactBytesSet.contains(slice) {
                spanBest[slice] = 0
            }
            addFuzzyPhoneticEdges(slice, into: &spanBest)
            addEditEdges(
                slice, start: start, totalLength: cleanBytes.count,
                tapContext: tapContext, into: &spanBest
            )
            let ranked = spanBest.sorted { $0.value < $1.value }.prefix(maxEdgesPerSpan)
            for (bytes, penalty) in ranked {
                edges.append(SyllableEdge(end: end, bytes: bytes, penalty: penalty))
            }
        }
        return edges
    }

    private static func addFuzzyPhoneticEdges(_ slice: [UInt8], into best: inout [[UInt8]: Float]) {
        guard slice.count >= 2 else { return }
        let raw = String(bytes: slice.map { $0 + 97 }, encoding: .ascii) ?? ""
        var variants: [String] = []
        let initials: [(String, String)] = [
            ("zh", "z"), ("ch", "c"), ("sh", "s"), ("n", "l"),
            ("z", "zh"), ("c", "ch"), ("s", "sh"), ("l", "n"),
        ]
        for (src, dst) in initials where raw.hasPrefix(src) {
            if src.count == 1, raw.dropFirst().hasPrefix("h") { continue }
            variants.append(dst + raw.dropFirst(src.count))
        }
        let finals: [(String, String)] = [
            ("iang", "ian"), ("uang", "uan"), ("ing", "in"), ("eng", "en"), ("ang", "an"),
            ("ian", "iang"), ("uan", "uang"), ("in", "ing"), ("en", "eng"), ("an", "ang"),
        ]
        let baseList = [raw] + variants
        for base in baseList {
            for (src, dst) in finals where base.hasSuffix(src) {
                variants.append(base.dropLast(src.count) + dst)
            }
        }
        for variant in variants where PinyinComposer.validSyllables.contains(variant) {
            best[variant.utf8.map { $0 - 97 }] = min(best[variant.utf8.map { $0 - 97 }] ?? .infinity, 2.8)
        }
    }

    private static func addEditEdges(
        _ slice: [UInt8], start: Int, totalLength: Int, tapContext: TapContext?, into best: inout [[UInt8]: Float]
    ) {
        let spanLen = slice.count
        if spanLen >= 2 || totalLength >= 3, spanLen < syllablesByLength.count {
            for entry in syllablesByLength[spanLen] {
                if let pen = substitutionOrSwapPenalty(
                    slice, target: entry.bytes, start: start, tapContext: tapContext
                ) {
                    best[entry.bytes] = min(best[entry.bytes] ?? .infinity, pen)
                }
            }
        }
        guard totalLength >= 4 else { return }
        if spanLen >= 3, spanLen - 1 < syllablesByLength.count {
            for entry in syllablesByLength[spanLen - 1] where isBrushInsertion(slice, target: entry.bytes) {
                best[entry.bytes] = min(best[entry.bytes] ?? .infinity, 4.1)
            }
        }
        if spanLen >= 2, spanLen + 1 < syllablesByLength.count {
            for entry in syllablesByLength[spanLen + 1] where isSingleOmission(slice, target: entry.bytes) {
                best[entry.bytes] = min(best[entry.bytes] ?? .infinity, 4.4)
            }
        }
    }

    private static func substitutionOrSwapPenalty(
        _ slice: [UInt8], target: [UInt8], start: Int, tapContext: TapContext?
    ) -> Float? {
        var diffIndices: [Int] = []
        for idx in 0 ..< slice.count where slice[idx] != target[idx] {
            diffIndices.append(idx)
            if diffIndices.count > 2 { return nil }
        }
        if diffIndices.count == 1 {
            let offset = diffIndices[0]
            return substitutionPenalty(
                typed: slice[offset], target: target[offset],
                pointIndex: start + offset, isSingleChar: slice.count == 1, tapContext: tapContext
            )
        }
        if diffIndices.count == 2, diffIndices[1] == diffIndices[0] + 1,
           slice[diffIndices[0]] == target[diffIndices[1]],
           slice[diffIndices[1]] == target[diffIndices[0]]
        {
            return swapPenalty(
                first: start + diffIndices[0], typedA: slice[diffIndices[0]],
                typedB: slice[diffIndices[1]], tapContext: tapContext
            )
        }
        return nil
    }

    private static func substitutionPenalty(
        typed: UInt8, target: UInt8, pointIndex: Int, isSingleChar: Bool, tapContext: TapContext?
    ) -> Float? {
        guard let tapContext else {
            return isNeighbor(typed, target) ? (isSingleChar ? 4.2 : 3.2) : nil
        }
        let model = Autocorrection.ChannelModel.standard
        let inv2X = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2Y = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let centres = tapContext.effectiveCentres
        let point = tapContext.points[pointIndex]
        let typedLL = Autocorrection.tapLogLikelihood(
            point, centre: centres[Int(typed)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        let targetLL = Autocorrection.tapLogLikelihood(
            point, centre: centres[Int(target)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        guard targetLL >= -3.8 || isNeighbor(typed, target) else { return nil }
        return max(0.9, min(4.8, 2.3 - 0.85 * (targetLL - typedLL)))
    }

    private static func swapPenalty(
        first: Int, typedA: UInt8, typedB: UInt8, tapContext: TapContext?
    ) -> Float {
        guard let tapContext else { return 3.3 }
        let model = Autocorrection.ChannelModel.standard
        let inv2X = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2Y = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let centres = tapContext.effectiveCentres
        let pointA = tapContext.points[first]
        let pointB = tapContext.points[first + 1]
        let direct = Autocorrection.tapLogLikelihood(
            pointA, centre: centres[Int(typedA)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        ) + Autocorrection.tapLogLikelihood(
            pointB, centre: centres[Int(typedB)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        let swapped = Autocorrection.tapLogLikelihood(
            pointA, centre: centres[Int(typedB)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        ) + Autocorrection.tapLogLikelihood(
            pointB, centre: centres[Int(typedA)], inv2SigmaX2: inv2X, inv2SigmaY2: inv2Y,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        return max(1.1, min(4.2, 2.4 - 0.7 * (swapped - direct)))
    }

    private static func isBrushInsertion(_ slice: [UInt8], target: [UInt8]) -> Bool {
        for drop in 0 ..< slice.count {
            var matches = true
            var targetIdx = 0
            for idx in 0 ..< slice.count where idx != drop {
                if slice[idx] != target[targetIdx] { matches = false; break }
                targetIdx += 1
            }
            if matches {
                let extra = slice[drop]
                let prevMatch = drop > 0 && (extra == slice[drop - 1] || isNeighbor(extra, slice[drop - 1]))
                let nextMatch = drop + 1 < slice.count
                    && (extra == slice[drop + 1] || isNeighbor(extra, slice[drop + 1]))
                if prevMatch || nextMatch { return true }
            }
        }
        return false
    }

    private static func isSingleOmission(_ slice: [UInt8], target: [UInt8]) -> Bool {
        var idxS = 0
        var idxT = 0
        var skipped = false
        while idxS < slice.count && idxT < target.count {
            if slice[idxS] == target[idxT] {
                idxS += 1
                idxT += 1
            } else if !skipped {
                skipped = true
                idxT += 1
            } else {
                return false
            }
        }
        return true
    }
}
