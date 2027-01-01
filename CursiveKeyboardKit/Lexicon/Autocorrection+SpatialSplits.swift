import Foundation

/// Bounded spatial trie span lattice emitting top 2-word and 3-word readings (`T1.3`).
extension Autocorrection {
    private struct SpanEdge {
        var end: Int
        var text: String
        var freq: Float
        var cost: Float
        var isContraction: Bool
    }

    static func spatialSplitReadings( // swiftlint:disable:this function_parameter_count
        _ chars: [Character],
        typedKey: [UInt8],
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        tapContext: TapContext,
        model: ChannelModel
    ) -> [Reading] {
        guard chars.count >= 4, chars.count <= 18,
              tapContext.points.count == chars.count,
              let perTap = plausibleLettersPerTap(typedKey: typedKey, tapContext: tapContext, model: model)
        else { return [] }
        let geom = spaceSeamGeometry(for: tapContext, tapCount: chars.count)
        let count = chars.count
        var edgesAt: [[SpanEdge]] = Array(repeating: [], count: count)
        var reachable = [Bool](repeating: false, count: count + 1)
        reachable[0] = true

        func isSpaceCandidate(_ idx: Int) -> Bool {
            if spaceBarNeighbours.contains(chars[idx]) { return true }
            if let geom, tapContext.points[idx].y > geom.bottomY + 0.12 { return true }
            return false
        }

        for start in 0 ..< count where reachable[start] {
            let edges = collectSpanEdges(
                from: start, perTap: perTap, lexicons: lexicons, isDemoted: isDemoted
            )
            edgesAt[start] = edges
            for edge in edges where edge.end < count {
                reachable[edge.end] = true
                if edge.end + 1 < count && isSpaceCandidate(edge.end) {
                    reachable[edge.end + 1] = true
                }
            }
        }
        return assembleSpatialSplits(
            chars: chars, edgesAt: edgesAt, isSpaceCandidate: isSpaceCandidate,
            tapContext: tapContext, model: model
        )
    }

    private static func collectSpanEdges(
        from start: Int,
        perTap: [[(cost: Float, letter: UInt8)]],
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool
    ) -> [SpanEdge] {
        var bestByWordEnd: [String: SpanEdge] = [:]
        func record(end: Int, text: String, freq: Float, cost: Float, isContraction: Bool) {
            let key = "\(end)|\(text)"
            if let old = bestByWordEnd[key], old.cost <= cost { return }
            bestByWordEnd[key] = SpanEdge(end: end, text: text, freq: freq, cost: cost, isContraction: isContraction)
        }
        if (lexicons.first?.script ?? .latin) == .latin {
            for opt in perTap[start] where (opt.letter == 0 || opt.letter == 8) && opt.cost <= 1.8 {
                let word = opt.letter == 0 ? "a" : "i"
                record(end: start + 1, text: word, freq: 255, cost: opt.cost, isContraction: false)
            }
        }
        let maxEnd = min(perTap.count, start + 10)
        for lexicon in lexicons {
            walkSpanTrie(
                lexicon: lexicon, node: Lexicon.root, pos: start, start: start, maxEnd: maxEnd,
                cost: 0, deleted: false, perTap: perTap, lexicons: lexicons, isDemoted: isDemoted, record: record
            )
        }
        return bestByWordEnd.values.sorted { $0.cost < $1.cost }
    }

    private static func walkSpanTrie( // swiftlint:disable:this function_parameter_count
        lexicon: Lexicon,
        node: Lexicon.NodeID,
        pos: Int,
        start: Int,
        maxEnd: Int,
        cost: Float,
        deleted: Bool,
        perTap: [[(cost: Float, letter: UInt8)]],
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        record: (Int, String, Float, Float, Bool) -> Void
    ) {
        guard cost <= spatialSplitMaxWordCost,
              lexicon.bestFrequency(below: node) >= UInt8(spatialSplitMinFrequency)
        else { return }
        let length = pos - start
        if length >= 2, lexicon.entryCount(of: node) > 0 {
            recordSpanNodeEntries(
                lexicon: lexicon, node: node, pos: pos, length: length,
                cost: cost, deleted: deleted, lexicons: lexicons, isDemoted: isDemoted, record: record
            )
        }
        guard pos < maxEnd else { return }
        for opt in perTap[pos].prefix(4) where cost + opt.cost <= spatialSplitMaxWordCost {
            if let child = lexicon.child(of: node, letter: opt.letter) {
                walkSpanTrie(
                    lexicon: lexicon, node: child, pos: pos + 1, start: start, maxEnd: maxEnd,
                    cost: cost + opt.cost, deleted: deleted, perTap: perTap, lexicons: lexicons,
                    isDemoted: isDemoted, record: record
                )
            }
        }
        if !deleted && length >= 2 && cost + 2.4 <= spatialSplitMaxWordCost {
            walkSpanTrie(
                lexicon: lexicon, node: node, pos: pos + 1, start: start, maxEnd: maxEnd,
                cost: cost + 2.4, deleted: true, perTap: perTap, lexicons: lexicons,
                isDemoted: isDemoted, record: record
            )
        }
    }

    private static func recordSpanNodeEntries( // swiftlint:disable:this function_parameter_count
        lexicon: Lexicon,
        node: Lexicon.NodeID,
        pos: Int,
        length: Int,
        cost: Float,
        deleted: Bool,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        record: (Int, String, Float, Float, Bool) -> Void
    ) {
        let minFreq: Float = length == 2 ? multiWordTwoCharMinFreq : spatialSplitMinFrequency
        for entry in lexicon.entries(of: node)
            where Float(entry.frequency) >= minFreq && !isDemoted(entry.spelling)
        {
            let isLower = entry.spelling == entry.spelling.lowercased()
            let isProper = !isLower && isProperNoun(entry.spelling, in: lexicons) && Float(entry.frequency) >= 145
            let isContr = entry.spelling.contains(where: { $0 == "'" || $0 == "’" })
                && Float(entry.frequency) >= contractionSplitMinimumFrequency
            guard isLower || isProper || isContr else { continue }
            guard !deleted || (length >= 4 && Float(entry.frequency) >= 195) else { continue }
            let cleaned = entry.spelling.replacingOccurrences(of: "’", with: "'")
            let adjCost = cost + (isContr ? 0.5 : 0) + (isProper ? 0.3 : 0)
            record(pos, cleaned, Float(entry.frequency), adjCost, isContr)
        }
    }

    private static func assembleSpatialSplits(
        chars: [Character],
        edgesAt: [[SpanEdge]],
        isSpaceCandidate: (Int) -> Bool,
        tapContext: TapContext,
        model: ChannelModel
    ) -> [Reading] {
        let count = chars.count
        var twoWords: [Reading] = []
        var threeWords: [Reading] = []
        let boundaryCost: (Int, Bool) -> Float = { end, isSlip in
            isSlip ? seamLift(at: end, chars: chars, tapContext: tapContext, model: model) : model.joinCost
        }
        for edge1 in edgesAt[0].prefix(10) {
            let skips1 = edge1.end < count && isSpaceCandidate(edge1.end) ? [0, 1] : [0]
            for skip1 in skips1 where edge1.end + skip1 < count {
                let firstCost = boundaryCost(edge1.end, skip1 == 1)
                for edge2 in edgesAt[edge1.end + skip1].prefix(10)
                    where !(edge1.text.count == 1 && edge2.text.count == 1)
                {
                    if edge2.end == count {
                        let channel = firstCost - (edge1.cost + edge2.cost)
                        twoWords.append(Reading(
                            text: edge1.text + " " + edge2.text, words: [edge1.text, edge2.text],
                            channel: channel, frequencies: [edge1.freq, edge2.freq]
                        ))
                    } else if count >= 6 {
                        appendThreeWordSplits(
                            edge1: edge1, edge2: edge2, firstCost: firstCost, count: count,
                            edgesAt: edgesAt, isSpaceCandidate: isSpaceCandidate,
                            boundaryCost: boundaryCost, into: &threeWords
                        )
                    }
                }
            }
        }
        let best2 = Array(dedupeByText(twoWords).sorted { $0.channel > $1.channel }.prefix(spatialSplitMaxTwoWord))
        let best3 = Array(dedupeByText(threeWords).sorted { $0.channel > $1.channel }.prefix(spatialSplitMaxThreeWord))
        return best2 + best3
    }

    private static func appendThreeWordSplits( // swiftlint:disable:this function_parameter_count
        edge1: SpanEdge,
        edge2: SpanEdge,
        firstCost: Float,
        count: Int,
        edgesAt: [[SpanEdge]],
        isSpaceCandidate: (Int) -> Bool,
        boundaryCost: (Int, Bool) -> Float,
        into out: inout [Reading]
    ) {
        let skips2 = isSpaceCandidate(edge2.end) ? [0, 1] : [0]
        for skip2 in skips2 where edge2.end + skip2 < count {
            let secondCost = boundaryCost(edge2.end, skip2 == 1)
            for edge3 in edgesAt[edge2.end + skip2].prefix(6)
                where edge3.end == count && !(edge2.text.count == 1 && edge3.text.count == 1)
            {
                let channel = firstCost + secondCost - (edge1.cost + edge2.cost + edge3.cost)
                out.append(Reading(
                    text: "\(edge1.text) \(edge2.text) \(edge3.text)",
                    words: [edge1.text, edge2.text, edge3.text],
                    channel: channel, frequencies: [edge1.freq, edge2.freq, edge3.freq]
                ))
            }
        }
    }

    private static func dedupeByText(_ readings: [Reading]) -> [Reading] {
        var map: [String: Reading] = [:]
        for reading in readings {
            if let old = map[reading.text], old.channel >= reading.channel { continue }
            map[reading.text] = reading
        }
        return Array(map.values)
    }
}
