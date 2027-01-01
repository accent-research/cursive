import Foundation

/// Space-free Thai word segmentation, active-prefix extraction, and Kedmanee long-press
/// variants (`docs/roadmap.md` §6.4). Pure Swift with zero UIKit dependencies.
public nonisolated enum ThaiSegmenter {
    /// Long-press variants for `.thaiKedmanee`: archaic consonants (`ฃ`, `ฅ`), Thai digits
    /// (`๑`–`๙`, `๐`), `ๅ`, and secondary tone/vowel marks.
    public static let kedmaneeVariants: [String: [String]] = [
        "ภ": ["๑", "๒", "๓"],
        "ถ": ["๔"],
        "ุ": ["ู"],
        "ึ": ["฿"],
        "ค": ["ฅ", "๕"],
        "ต": ["๖"],
        "จ": ["๗"],
        "ข": ["ฃ", "๘"],
        "ช": ["๙"],
        "ๆ": ["๐"],
        "า": ["ๅ"],
        "ด": ["โ"],
        "้": ["็", "๊", "๋"],
        "่": ["๋", "๊", "็"],
        "ื": ["์"],
        "น": ["ฯ"],
    ]

    public struct Analysis: Equatable, Sendable {
        public var context: [String]
        public var activePrefix: String
        public var exactBoundary: Bool

        public init(context: [String], activePrefix: String, exactBoundary: Bool) {
            self.context = context
            self.activePrefix = activePrefix
            self.exactBoundary = exactBoundary
        }
    }

    private struct DPResult {
        var scores: [Double]
        var back: [Int]
        var unknownCounts: [Int]
        var isUnknownStep: [Bool]
    }

    static let maxWordScalars = 24
    private static let maxActivePrefixScalars = 16
    static let wordBoundaryPenalty = 4.5
    static let unknownScalarScore = -18.0
    static let ignoredScalarCode: UInt8 = 254
    static let invalidScalarCode: UInt8 = 255

    public static func isThaiScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x0E01 ... 0x0E4E).contains(scalar.value)
    }

    /// Trailing contiguous Thai scalar run before the end of `text` (capped at `maxScalars`).
    public static func trailingThaiRun(in text: String, maxScalars: Int = 64) -> String {
        guard maxScalars > 0 else { return "" }
        var scalars: [UnicodeScalar] = []
        for scalar in text.unicodeScalars.reversed() {
            guard isThaiScalar(scalar) else { break }
            scalars.append(scalar)
            if scalars.count == maxScalars { break }
        }
        guard !scalars.isEmpty else { return "" }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars.reversed())
        return String(view)
    }

    /// Negative-cost DP segmentation over space-free Thai text using exact lexicon lookups.
    /// When `contextModel` is supplied, runs a compact K=3 beam-Viterbi blending unigram scores
    /// with bigram/trigram contextual log-probabilities. Adjacent unknown scalars are coalesced
    /// into a single OOV token.
    public static func segment(
        _ text: String,
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil,
        priorContext: [String] = []
    ) -> [String] {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return [] }
        guard !lexicons.isEmpty else { return [text] }
        if let contextModel {
            let beam = computeBeamDP(
                scalars: scalars, lexicons: lexicons, contextModel: contextModel, priorContext: priorContext
            )
            return beam.reconstruct(upTo: scalars.count)
        }
        let table = computeDP(scalars: scalars, lexicons: lexicons)
        return reconstruct(scalars: scalars, table: table, upTo: scalars.count)
    }

    /// Splits `text` before the cursor into preceding context words (for `NGramModel`), an optional
    /// active prefix being typed/completed, and whether the end of `text` lands on a known word boundary.
    public static func analyze(
        before text: String,
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil
    ) -> Analysis {
        let run = trailingThaiRun(in: text)
        if run.isEmpty {
            let context = spaceTerminatedContext(before: text, lexicons: lexicons, contextModel: contextModel)
            return Analysis(context: context, activePrefix: "", exactBoundary: false)
        }
        let prefixText = String(text.dropLast(run.count))
        let priorWords = priorContextWords(before: prefixText, lexicons: lexicons)
        guard !lexicons.isEmpty else {
            return Analysis(context: priorWords, activePrefix: run, exactBoundary: false)
        }
        let scalars = Array(run.unicodeScalars)
        let total = scalars.count
        if let contextModel {
            let beam = computeBeamDP(
                scalars: scalars, lexicons: lexicons, contextModel: contextModel, priorContext: priorWords
            )
            return analyzeResult(
                scalars: scalars, total: total, priorWords: priorWords, lexicons: lexicons,
                unknownAt: { beam.unknownCount(at: $0) },
                scoreAt: { beam.bestScore(at: $0) },
                reconstructUpTo: { beam.reconstruct(upTo: $0) }
            )
        }
        let table = computeDP(scalars: scalars, lexicons: lexicons)
        return analyzeResult(
            scalars: scalars, total: total, priorWords: priorWords, lexicons: lexicons,
            unknownAt: { table.unknownCounts[$0] },
            scoreAt: { table.scores[$0] },
            reconstructUpTo: { reconstruct(scalars: scalars, table: table, upTo: $0) }
        )
    }

    private static func analyzeResult( // swiftlint:disable:this function_parameter_count
        scalars: [UnicodeScalar],
        total: Int,
        priorWords: [String],
        lexicons: [Lexicon],
        unknownAt: (Int) -> Int,
        scoreAt: (Int) -> Double,
        reconstructUpTo: (Int) -> [String]
    ) -> Analysis {
        if unknownAt(total) == 0 {
            let words = reconstructUpTo(total)
            if let lastWord = words.last, hasLongerCompletion(for: lastWord, in: lexicons) {
                return Analysis(context: priorWords + words.dropLast(), activePrefix: lastWord, exactBoundary: true)
            }
            return Analysis(context: priorWords + words, activePrefix: "", exactBoundary: true)
        }
        if let split = bestPrefixSplit(
            scalars: scalars, unknownAt: unknownAt, scoreAt: scoreAt, lexicons: lexicons
        ) {
            let beforeSplit = reconstructUpTo(split)
            let active = String(String.UnicodeScalarView(scalars[split ..< total]))
            return Analysis(context: priorWords + beforeSplit, activePrefix: active, exactBoundary: false)
        }
        let segments = reconstructUpTo(total)
        return Analysis(
            context: priorWords + segments.dropLast(),
            activePrefix: segments.last ?? String(String.UnicodeScalarView(scalars)),
            exactBoundary: false
        )
    }

    private static func spaceTerminatedContext(
        before text: String, lexicons: [Lexicon], contextModel: (any ContextModel)?
    ) -> [String] {
        var trimmed = text
        while let last = trimmed.last, last.isWhitespace {
            trimmed.removeLast()
        }
        let trail = trailingThaiRun(in: trimmed)
        guard !trail.isEmpty else {
            return SwipeContext.words(before: text)
        }
        let prior = priorContextWords(before: String(trimmed.dropLast(trail.count)), lexicons: lexicons)
        let segmented = segment(trail, lexicons: lexicons, contextModel: contextModel, priorContext: prior)
        return Array((prior + segmented).suffix(SwipeContext.maxWords))
    }

    private static func priorContextWords(before prefixText: String, lexicons: [Lexicon]) -> [String] {
        let raw = SwipeContext.words(before: prefixText)
        guard !lexicons.isEmpty else { return raw }
        var expandedReversed: [String] = []
        expandedReversed.reserveCapacity(SwipeContext.maxWords)
        for token in raw.reversed() {
            if token.unicodeScalars.contains(where: isThaiScalar),
               token.unicodeScalars.allSatisfy(isThaiScalar)
            {
                expandedReversed.append(contentsOf: segment(token, lexicons: lexicons).reversed())
            } else {
                expandedReversed.append(token)
            }
            if expandedReversed.count >= SwipeContext.maxWords {
                break
            }
        }
        return Array(expandedReversed.prefix(SwipeContext.maxWords).reversed())
    }

    static func thaiScalarCodes(for scalars: [UnicodeScalar]) -> [UInt8] {
        scalars.map { scalar in
            if ScriptAlphabet.isIgnored(scalar, for: .thai) {
                return ignoredScalarCode
            }
            return ScriptAlphabet.thai.primaryKeyIndex(for: scalar) ?? invalidScalarCode
        }
    }

    static func isBetter(score: Double, unknown: Int, than otherScore: Double, _ otherUnknown: Int) -> Bool {
        if otherUnknown == Int.max { return true }
        if unknown != otherUnknown { return unknown < otherUnknown }
        return score > otherScore
    }

    private static func reconstruct(scalars: [UnicodeScalar], table: DPResult, upTo end: Int) -> [String] {
        var reversedPieces: [(text: String, isUnknown: Bool)] = []
        var cursor = end
        while cursor > 0 {
            let prev = table.back[cursor]
            let slice = String(String.UnicodeScalarView(scalars[prev ..< cursor]))
            let unknown = table.isUnknownStep[cursor]
            if unknown, let last = reversedPieces.last, last.isUnknown {
                reversedPieces[reversedPieces.count - 1].text = slice + last.text
            } else {
                reversedPieces.append((slice, unknown))
            }
            cursor = prev
        }
        return reversedPieces.reversed().map(\.text)
    }

    private struct PrefixCandidate {
        var split: Int
        var score: Double
        var prefixLen: Int
    }

    private static func bestPrefixSplit(
        scalars: [UnicodeScalar],
        unknownAt: (Int) -> Int,
        scoreAt: (Int) -> Double,
        lexicons: [Lexicon]
    ) -> Int? {
        let total = scalars.count
        let minSplit = max(0, total - maxActivePrefixScalars)
        var best: PrefixCandidate?
        for split in minSplit ..< total where unknownAt(split) == 0 {
            let candidate = String(String.UnicodeScalarView(scalars[split ..< total]))
            guard hasPrefixMatch(for: candidate, in: lexicons) else { continue }
            let score = scoreAt(split)
            let prefixLen = total - split
            if let current = best {
                if score > current.score || (score == current.score && prefixLen > current.prefixLen) {
                    best = PrefixCandidate(split: split, score: score, prefixLen: prefixLen)
                }
            } else {
                best = PrefixCandidate(split: split, score: score, prefixLen: prefixLen)
            }
        }
        return best?.split
    }

    static func exactFrequency(of word: String, in lexicons: [Lexicon]) -> UInt8? {
        var best: UInt8?
        for lexicon in lexicons {
            for entry in lexicon.lookup(word) where entry.spelling == word {
                best = max(best ?? 0, entry.frequency)
            }
        }
        return best
    }
}

extension ThaiSegmenter {
    private static func computeDP(scalars: [UnicodeScalar], lexicons: [Lexicon]) -> DPResult {
        let count = scalars.count
        var result = DPResult(
            scores: [Double](repeating: -.infinity, count: count + 1),
            back: [Int](repeating: 0, count: count + 1),
            unknownCounts: [Int](repeating: Int.max, count: count + 1),
            isUnknownStep: [Bool](repeating: true, count: count + 1)
        )
        result.scores[0] = 0
        result.unknownCounts[0] = 0
        result.isUnknownStep[0] = false

        let codes = thaiScalarCodes(for: scalars)
        let thaiLexicons = lexicons.filter { $0.script == .thai }
        let otherLexicons = lexicons.filter { $0.script != .thai }
        var bestFreq = [Int16](repeating: -1, count: maxWordScalars)

        for start in 0 ..< count where result.scores[start] > -.infinity {
            relaxStep(
                start: start, count: count, scalars: scalars, codes: codes,
                thaiLexicons: thaiLexicons, otherLexicons: otherLexicons,
                bestFreq: &bestFreq, into: &result
            )
        }
        return result
    }

    private static func relaxStep( // swiftlint:disable:this function_parameter_count
        start: Int,
        count: Int,
        scalars: [UnicodeScalar],
        codes: [UInt8],
        thaiLexicons: [Lexicon],
        otherLexicons: [Lexicon],
        bestFreq: inout [Int16],
        into result: inout DPResult
    ) {
        let next = start + 1
        let fallbackScore = result.scores[start] + unknownScalarScore
        let fallbackUnknown = result.unknownCounts[start] + 1
        if isBetter(
            score: fallbackScore, unknown: fallbackUnknown,
            than: result.scores[next], result.unknownCounts[next]
        ) {
            result.scores[next] = fallbackScore
            result.back[next] = start
            result.unknownCounts[next] = fallbackUnknown
            result.isUnknownStep[next] = true
        }
        let maxEnd = min(count, start + maxWordScalars)
        let spanCount = maxEnd - start
        for offset in 0 ..< spanCount {
            bestFreq[offset] = -1
        }
        collectThaiMatches(
            start: start, maxEnd: maxEnd, scalars: scalars, codes: codes, lexicons: thaiLexicons, into: &bestFreq
        )
        if !otherLexicons.isEmpty {
            collectFallbackMatches(
                start: start, maxEnd: maxEnd, scalars: scalars, lexicons: otherLexicons, into: &bestFreq
            )
        }
        for offset in 0 ..< spanCount where bestFreq[offset] >= 0 {
            let end = start + offset + 1
            let stepScore = -max(0.5, Double(256 - Int(bestFreq[offset])) / 25.0) - wordBoundaryPenalty
            let candScore = result.scores[start] + stepScore
            let candUnknown = result.unknownCounts[start]
            if isBetter(score: candScore, unknown: candUnknown, than: result.scores[end], result.unknownCounts[end]) {
                result.scores[end] = candScore
                result.back[end] = start
                result.unknownCounts[end] = candUnknown
                result.isUnknownStep[end] = false
            }
        }
    }

    private static func collectThaiMatches( // swiftlint:disable:this function_parameter_count
        start: Int,
        maxEnd: Int,
        scalars: [UnicodeScalar],
        codes: [UInt8],
        lexicons: [Lexicon],
        into bestFreq: inout [Int16]
    ) {
        for lexicon in lexicons {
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
                }
            }
        }
    }

    private static func collectFallbackMatches(
        start: Int,
        maxEnd: Int,
        scalars: [UnicodeScalar],
        lexicons: [Lexicon],
        into bestFreq: inout [Int16]
    ) {
        for end in (start + 1) ... maxEnd {
            let candidate = String(String.UnicodeScalarView(scalars[start ..< end]))
            if let freq = exactFrequency(of: candidate, in: lexicons) {
                let slot = end - start - 1
                bestFreq[slot] = max(bestFreq[slot], Int16(freq))
            }
        }
    }
}
