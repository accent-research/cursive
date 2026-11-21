@testable import CursiveKeyboardKit
import Foundation
import Testing

extension SwipeModelEvaluationTests {
    /// Isolated, then (with a context model) in context, from the same emissions.
    func modeScores(
        _ evalSet: EvalSet, model: String, encode: Double?, pairs: SwipeDecoderEngine,
        emissions: @escaping @Sendable (Int) -> [Float]
    ) -> [Score] {
        let (set, count, searcher, context, info) = (
            evalSet.name, evalSet.count, evalSet.searcher, evalSet.context, evalSet.info
        )
        var start = ProcessInfo.processInfo.systemUptime
        let isolated = searcher.candidates(count: count, usesContext: nil, emissions: emissions)
        let ranks = isolated.indices.map { searcher.rank(isolated[$0], target: searcher.targets[$0]) }
        showWatchedWords(isolated, ranks: ranks, targets: searcher.targets, label: "\(set) \(model)")
        var scores = [score(
            evalSet, model: model, mode: "isolated", ranks: ranks,
            seconds: (encode: encode, search: ProcessInfo.processInfo.systemUptime - start)
        )]
        guard let (contextModel, contexts) = context else { return scores }

        // As `SwipeDecoderEngine.decode`: context settings only where the model can use the
        // context, then the context model's term added and the candidates re-sorted (serially:
        // the model isn't thread-safe).
        start = ProcessInfo.processInfo.systemUptime
        let usesContext = contexts.map { contextModel.canUse($0) }
        var found = searcher.candidates(count: count, usesContext: usesContext, emissions: emissions)
        let alpha = Self.alpha ?? CTCBeamSearch.Parameters.withContextModel.alpha
        if Self.usesTemplate {
            addTemplateTerms(&found, geometries: info.geometries)
        }
        // Swipe scores without the context term, for pair decoding.
        let swipeOnly = found
        addContextTerms(&found, model: contextModel, contexts: contexts, usable: usesContext, alpha: alpha)
        let contextRanks = found.indices.map { searcher.rank(found[$0], target: searcher.targets[$0]) }
        scores.append(score(
            evalSet, model: model, mode: "context", ranks: contextRanks,
            seconds: (encode: nil, search: ProcessInfo.processInfo.systemUptime - start)
        ))
        if pairs.contextModel != nil, alpha == CTCBeamSearch.Parameters.withContextModel.alpha {
            pairScores(evalSet, model: model, found: found, swipeOnly: swipeOnly, engine: pairs)
        }
        return scores
    }

    /// Prints the top candidates of a few swipes of the words in `shown` (three each).
    func showWatchedWords(_ found: [[CTCBeamSearch.Candidate]], ranks: [Int], targets: [[UInt8]], label: String) {
        var shownCount: [[UInt8]: Int] = [:]
        for index in found.indices where Self.shown.contains(targets[index]) {
            let target = targets[index]
            guard shownCount[target, default: 0] < 3 else { continue }
            shownCount[target, default: 0] += 1
            let top = found[index].sorted { $0.score > $1.score }.prefix(5).map {
                String(format: "%@ %.2f (ctc %.2f, f %d)", $0.spelling, $0.score, $0.ctcLogProb, Int($0.frequency))
            }
            print("EVAL show \(label) #\(index) rank \(ranks[index]): \(top.joined(separator: ", "))")
        }
    }

    func addTemplateTerms(_ found: inout [[CTCBeamSearch.Candidate]], geometries: [SwipeTemplate.Geometry?]) {
        for index in found.indices {
            guard let geometry = geometries[index] else { continue }
            for slot in found[index].indices {
                found[index][slot].score += geometry.term(for: found[index][slot].spelling) ?? 0
            }
        }
    }

    func addContextTerms(
        _ found: inout [[CTCBeamSearch.Candidate]], model: any ContextScorer, contexts: [[String]], usable: [Bool],
        alpha: Double
    ) {
        for index in found.indices where usable[index] && !found[index].isEmpty {
            let spellings = found[index].map(\.spelling)
            guard let logProbs = model.scores(of: spellings, after: contexts[index]) else { continue }
            for slot in found[index].indices {
                found[index][slot].score += alpha * ContextScore.swipeScore(Double(logProbs[slot]))
            }
        }
    }

    /// Consecutive swipes of one sentence: indices whose next swipe's context is this one's
    /// plus its word.
    static func sentencePairs(contexts: [[String]], targets: [[UInt8]], count: Int) -> [Int] {
        var pairs: [Int] = []
        for index in 0 ..< max(count - 1, 0) {
            let lhs = contexts[index]
            let rhs = contexts[index + 1]
            guard let last = rhs.last, LexiconFormat.key(for: last) == targets[index] else { continue }
            if rhs.count == lhs.count + 1, Array(rhs.dropLast()) == lhs {
                pairs.append(index)
            } else if lhs.count == SwipeContext.maxWords, rhs.count == lhs.count,
                      Array(rhs.dropLast()) == Array(lhs.dropFirst())
            {
                pairs.append(index)
            }
        }
        return pairs
    }

    /// Pair decoding as the keyboard does it (`SwipeDecoderEngine.revisePair`) on consecutive
    /// swipes of one sentence: the first word's top-1 before and after, per margin.
    func pairScores(
        _ evalSet: EvalSet, model: String, found: [[CTCBeamSearch.Candidate]], swipeOnly: [[CTCBeamSearch.Candidate]],
        engine: SwipeDecoderEngine
    ) {
        let set = evalSet.name, contexts = evalSet.context?.1 ?? [], targets = evalSet.searcher.targets
        func scores(_ candidates: [CTCBeamSearch.Candidate]) -> [String: Double] {
            var out: [String: Double] = [:]
            for candidate in candidates where out[candidate.spelling].map({ candidate.score > $0 }) ?? true {
                out[candidate.spelling] = candidate.score
            }
            return out
        }
        let pairs = Self.sentencePairs(contexts: contexts, targets: targets, count: found.count)
        var today = 0
        var results = Self.pairMargins.map { _ in (right: 0, revised: 0, fixed: 0, broken: 0) }
        for index in pairs {
            guard let firstWord = found[index].max(by: { $0.score < $1.score })?.spelling,
                  !found[index + 1].isEmpty else { continue }
            let isRight = { (word: String) in LexiconFormat.key(for: word) == targets[index] }
            today += isRight(firstWord) ? 1 : 0
            let revision = engine.revisePair(
                first: scores(swipeOnly[index]), firstWord: firstWord, second: scores(swipeOnly[index + 1]),
                before: contexts[index], margin: 0
            )
            for (slot, margin) in Self.pairMargins.enumerated() {
                let revised = revision.flatMap { $0.gain > margin ? $0.first : nil }
                let word = revised ?? firstWord
                results[slot].right += isRight(word) ? 1 : 0
                if let revised {
                    results[slot].revised += 1
                    results[slot].fixed += isRight(revised) && !isRight(firstWord) ? 1 : 0
                    results[slot].broken += isRight(firstWord) && !isRight(revised) ? 1 : 0
                }
            }
        }
        let total = Double(max(pairs.count, 1))
        let lines = zip(Self.pairMargins, results).map { margin, result in
            String(
                format: "%.1f: %.2f %% (%d revised, %d fixed, %d broken)",
                margin,
                Double(result.right) / total * 100,
                result.revised,
                result.fixed,
                result.broken
            )
        }
        print(String(
            format: "EVAL %@ %@ pairs (%d): first word today %.2f %%; ",
            set,
            model,
            pairs.count,
            Double(today) / total * 100
        ) + lines.joined(separator: "  "))
    }

    func score(
        _ evalSet: EvalSet, model: String, mode: String, ranks: [Int], seconds: (encode: Double?, search: Double)
    ) -> Score {
        let set = evalSet.name, added = evalSet.added, lengths = evalSet.searcher.targets.map(\.count)
        let encode = seconds.encode, search = seconds.search
        let count = Double(max(ranks.count, 1))
        func top(_ k: Int) -> Double {
            Double(ranks.count { $0 < k }) / count * 100
        }
        func top1(added wanted: Bool) -> Double {
            let picked = zip(ranks, added).filter { $0.1 == wanted }
            return Double(picked.count { $0.0 == 0 }) / Double(max(picked.count, 1)) * 100
        }
        // Per-swipe ranks for analysis in Python (`cursive_train.errors`): one byte each.
        if let directory = Self.directory {
            let file = URL(fileURLWithPath: directory).appending(path: "\(set)/ranks-\(model)-\(mode).u8")
            try? Data(ranks.map { UInt8(min($0, Self.ranksKept)) }).write(to: file)
        }
        var rankCounts = [Int](repeating: 0, count: Self.ranksKept + 1)
        for rank in ranks {
            rankCounts[min(rank, Self.ranksKept)] += 1
        }
        var byLength = [Int](repeating: 0, count: 14)
        var rightByLength = [Int](repeating: 0, count: 14)
        for (rank, length) in zip(ranks, lengths) {
            let bucket = min(length, 13)
            byLength[bucket] += 1
            rightByLength[bucket] += rank == 0 ? 1 : 0
        }
        let top1ByLength = (1 ... 13).map { Double(rightByLength[$0]) / Double(max(byLength[$0], 1)) * 100 }
        let score = Score(
            set: set, model: model, mode: mode, swipes: ranks.count, top1: top(1), top3: top(3), top10: top(10),
            top1KnownWords: top1(added: false), top1AddedWords: top1(added: true), addedWordSwipes: added.count { $0 },
            rankCounts: rankCounts, top1ByLength: top1ByLength, swipesByLength: Array(byLength[1...]),
            encodeMillisecondsPerSwipe: encode.map { $0 * 1000 / count },
            searchMillisecondsPerSwipe: search * 1000 / count
        )
        printScore(score, encode: encode, swipes: count)
        return score
    }

    func printScore(_ score: Score, encode: Double?, swipes count: Double) {
        let ranks = score.rankCounts
        print(String(
            format: "EVAL %@ %@ %@: %d swipes, top-1 %.2f %%, top-3 %.2f %%, top-10 %.2f %%; top-1 known "
                + "words %.2f %%, added words %.2f %% (%d swipes)%@, search %.2f ms/swipe (wall, parallel)",
            score.set, score.model, score.mode, score.swipes, score.top1, score.top3, score.top10,
            score.top1KnownWords, score.top1AddedWords, score.addedWordSwipes,
            encode.map { String(format: ", encoder %.2f ms/swipe", $0 * 1000 / count) } ?? "",
            score.searchMillisecondsPerSwipe
        ))
        let misses = Double(max(score.swipes - ranks[0], 1))
        print(String(
            format: "EVAL %@ %@ %@ misses: %d; ranked 2–3 %.1f %%, 4–10 %.1f %%, not in top 10 %.1f %%",
            score.set, score.model, score.mode, score.swipes - ranks[0], Double(ranks[1] + ranks[2]) / misses * 100,
            Double(ranks[3 ..< Self.ranksKept].reduce(0, +)) / misses * 100,
            Double(ranks[Self.ranksKept]) / misses * 100
        ))
    }
}
