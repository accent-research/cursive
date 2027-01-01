import Foundation

/// Compact K=3 contextual beam-Viterbi DP for `ThaiSegmenter` (blending static unigram
/// frequencies with `CNG3` bigram/trigram contextual log-probabilities).
extension ThaiSegmenter {
    static let beamWidth = 3
    static let lmBlendWeight = 0.55
    static let lmFloor: Float = -14.0

    struct BeamState {
        var score: Double
        var unknownCount: Int
        var prevPos: Int
        var prevSlot: Int
        var piece: String
        var isUnknownStep: Bool
        var contextSuffix: [String]
    }

    struct BeamDPTable {
        var beams: [[BeamState]]

        func unknownCount(at position: Int) -> Int {
            beams[position].first?.unknownCount ?? Int.max
        }

        func bestScore(at position: Int) -> Double {
            beams[position].first?.score ?? -.infinity
        }

        func reconstruct(upTo end: Int) -> [String] {
            guard end > 0, !beams[end].isEmpty else { return [] }
            var reversedPieces: [(text: String, isUnknown: Bool)] = []
            var pos = end
            var slot = 0
            while pos > 0 {
                let state = beams[pos][slot]
                if state.isUnknownStep, let last = reversedPieces.last, last.isUnknown {
                    reversedPieces[reversedPieces.count - 1].text = state.piece + last.text
                } else {
                    reversedPieces.append((state.piece, state.isUnknownStep))
                }
                pos = state.prevPos
                slot = state.prevSlot
            }
            return reversedPieces.reversed().map(\.text)
        }
    }

    private struct SpanMatch {
        var end: Int
        var spelling: String
        var freq: Int16
        var inPrimary: Bool
    }

    static func computeBeamDP(
        scalars: [UnicodeScalar],
        lexicons: [Lexicon],
        contextModel: any ContextModel,
        priorContext: [String]
    ) -> BeamDPTable {
        let count = scalars.count
        var beams = [[BeamState]](repeating: [], count: count + 1)
        beams[0] = [
            BeamState(
                score: 0, unknownCount: 0, prevPos: -1, prevSlot: -1,
                piece: "", isUnknownStep: false, contextSuffix: Array(priorContext.suffix(2))
            ),
        ]
        let codes = thaiScalarCodes(for: scalars)
        let primary = lexicons.first
        let thaiLexicons = lexicons.filter { $0.script == .thai }
        let otherLexicons = lexicons.filter { $0.script != .thai }
        var bestFreq = [Int16](repeating: -1, count: maxWordScalars)
        var inPrimary = [Bool](repeating: false, count: maxWordScalars)

        for start in 0 ..< count where !beams[start].isEmpty {
            let maxEnd = min(count, start + maxWordScalars)
            let matches = collectSpanMatches(
                start: start, maxEnd: maxEnd, scalars: scalars, codes: codes,
                primary: primary, thaiLexicons: thaiLexicons, otherLexicons: otherLexicons,
                bestFreq: &bestFreq, inPrimary: &inPrimary
            )
            let unknownPiece = String(scalars[start])
            for (slot, state) in beams[start].enumerated() {
                expandBeamState(
                    start: start, slot: slot, state: state, unknownPiece: unknownPiece,
                    matches: matches, contextModel: contextModel, beams: &beams
                )
            }
        }
        return BeamDPTable(beams: beams)
    }

    private static func expandBeamState( // swiftlint:disable:this function_parameter_count
        start: Int,
        slot: Int,
        state: BeamState,
        unknownPiece: String,
        matches: [SpanMatch],
        contextModel: any ContextModel,
        beams: inout [[BeamState]]
    ) {
        let fallback = BeamState(
            score: state.score + unknownScalarScore,
            unknownCount: state.unknownCount + 1,
            prevPos: start, prevSlot: slot,
            piece: unknownPiece, isUnknownStep: true,
            contextSuffix: []
        )
        insertBeamState(fallback, into: &beams[start + 1])
        guard !matches.isEmpty else { return }
        let activeModel: any ContextModel = if start == 0 {
            contextModel
        } else {
            (contextModel as? BlendedContextModel)?.ngram ?? contextModel
        }
        let lmScores = activeModel.contextualLogProbabilities(
            of: matches.map(\.spelling), after: state.contextSuffix
        )
        for (index, match) in matches.enumerated() {
            let unigramTerm = -max(0.5, Double(256 - Int(match.freq)) / 25.0)
            let lmTerm: Double = if match.inPrimary, let lmScores {
                Double(max(lmScores[index], lmFloor))
            } else {
                unigramTerm
            }
            let stepScore = (1.0 - lmBlendWeight) * unigramTerm + lmBlendWeight * lmTerm - wordBoundaryPenalty
            let suffix: [String] = state.contextSuffix.last.map { [$0, match.spelling] } ?? [match.spelling]
            let candidate = BeamState(
                score: state.score + stepScore,
                unknownCount: state.unknownCount,
                prevPos: start, prevSlot: slot,
                piece: match.spelling, isUnknownStep: false,
                contextSuffix: suffix
            )
            insertBeamState(candidate, into: &beams[match.end])
        }
    }

    private static func collectSpanMatches( // swiftlint:disable:this function_parameter_count
        start: Int,
        maxEnd: Int,
        scalars: [UnicodeScalar],
        codes: [UInt8],
        primary: Lexicon?,
        thaiLexicons: [Lexicon],
        otherLexicons: [Lexicon],
        bestFreq: inout [Int16],
        inPrimary: inout [Bool]
    ) -> [SpanMatch] {
        let spanCount = maxEnd - start
        for offset in 0 ..< spanCount {
            bestFreq[offset] = -1
            inPrimary[offset] = false
        }
        for lexicon in thaiLexicons {
            recordThaiSpanMatches(
                lexicon: lexicon, isPrimary: lexicon === primary, start: start, maxEnd: maxEnd,
                scalars: scalars, codes: codes, bestFreq: &bestFreq, inPrimary: &inPrimary
            )
        }
        for lexicon in otherLexicons {
            recordFallbackSpanMatches(
                lexicon: lexicon, isPrimary: lexicon === primary, start: start, maxEnd: maxEnd,
                scalars: scalars, bestFreq: &bestFreq, inPrimary: &inPrimary
            )
        }
        var matches: [SpanMatch] = []
        for offset in 0 ..< spanCount where bestFreq[offset] >= 0 {
            let end = start + offset + 1
            matches.append(SpanMatch(
                end: end,
                spelling: String(String.UnicodeScalarView(scalars[start ..< end])),
                freq: bestFreq[offset],
                inPrimary: inPrimary[offset]
            ))
        }
        return matches
    }

    private static func recordThaiSpanMatches( // swiftlint:disable:this function_parameter_count
        lexicon: Lexicon,
        isPrimary: Bool,
        start: Int,
        maxEnd: Int,
        scalars: [UnicodeScalar],
        codes: [UInt8],
        bestFreq: inout [Int16],
        inPrimary: inout [Bool]
    ) {
        var node = Lexicon.root
        var hasKey = false
        for end in (start + 1) ... maxEnd {
            let code = codes[end - 1]
            if code == invalidScalarCode { break }
            if code != ignoredScalarCode {
                guard let next = lexicon.child(of: node, letter: code) else { break }
                node = next
                hasKey = true
            }
            guard hasKey, lexicon.entryCount(of: node) > 0 else { continue }
            let candidate = String(String.UnicodeScalarView(scalars[start ..< end]))
            for entry in lexicon.entries(of: node) where entry.spelling == candidate {
                let slot = end - start - 1
                bestFreq[slot] = max(bestFreq[slot], Int16(entry.frequency))
                if isPrimary { inPrimary[slot] = true }
            }
        }
    }

    private static func recordFallbackSpanMatches( // swiftlint:disable:this function_parameter_count
        lexicon: Lexicon,
        isPrimary: Bool,
        start: Int,
        maxEnd: Int,
        scalars: [UnicodeScalar],
        bestFreq: inout [Int16],
        inPrimary: inout [Bool]
    ) {
        for end in (start + 1) ... maxEnd {
            let candidate = String(String.UnicodeScalarView(scalars[start ..< end]))
            if let freq = exactFrequency(of: candidate, in: [lexicon]) {
                let slot = end - start - 1
                bestFreq[slot] = max(bestFreq[slot], Int16(freq))
                if isPrimary { inPrimary[slot] = true }
            }
        }
    }

    private static func insertBeamState(_ candidate: BeamState, into bucket: inout [BeamState]) {
        if let existing = bucket.firstIndex(where: { $0.contextSuffix == candidate.contextSuffix }) {
            if isBetter(
                score: candidate.score, unknown: candidate.unknownCount,
                than: bucket[existing].score, bucket[existing].unknownCount
            ) {
                bucket[existing] = candidate
            } else {
                return
            }
        } else {
            bucket.append(candidate)
        }
        bucket.sort { lhs, rhs in
            if lhs.unknownCount != rhs.unknownCount { return lhs.unknownCount < rhs.unknownCount }
            return lhs.score > rhs.score
        }
        if bucket.count > beamWidth {
            bucket.removeLast()
        }
    }

    static func hasLongerCompletion(for word: String, in lexicons: [Lexicon]) -> Bool {
        let wordCount = word.unicodeScalars.count
        for lexicon in lexicons {
            guard let key = LexiconFormat.key(for: word, script: lexicon.script),
                  let start = lexicon.node(forKey: key)
            else { continue }
            if subtreeHasMatch(
                in: lexicon, from: start, maxMatches: 6,
                matching: { $0 != word && $0.unicodeScalars.count > wordCount && $0.hasPrefix(word) }
            ) {
                return true
            }
        }
        return false
    }

    static func hasPrefixMatch(for prefix: String, in lexicons: [Lexicon]) -> Bool {
        for lexicon in lexicons {
            guard let key = LexiconFormat.key(for: prefix, script: lexicon.script),
                  let start = lexicon.node(forKey: key)
            else { continue }
            if subtreeHasMatch(
                in: lexicon, from: start, maxMatches: 1,
                matching: { $0.hasPrefix(prefix) || lexicon.script.key(for: $0)?.starts(with: key) == true }
            ) {
                return true
            }
        }
        return false
    }

    private static func subtreeHasMatch(
        in lexicon: Lexicon,
        from start: Lexicon.NodeID,
        maxMatches: Int,
        matching predicate: (String) -> Bool
    ) -> Bool {
        var stack: [Lexicon.NodeID] = [start]
        var visited = 0
        let maxVisited = max(64, maxMatches * 32)
        while let node = stack.popLast(), visited < maxVisited {
            visited += 1
            for entry in lexicon.entries(of: node) where predicate(entry.spelling) {
                return true
            }
            for child in lexicon.children(of: node) {
                stack.append(child)
            }
        }
        return false
    }
}
