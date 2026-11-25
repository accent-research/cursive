@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Exploratory (2026-11-24): would a second, neural context model blended with the n-gram table
/// help the noisy-channel autocorrect? Measured with FUTO's model as a yardstick, scored outside
/// the app. Two steps, both on the evaluation set (`CURSIVE_AUTOCORRECT_TUNE`):
/// `CURSIVE_AUTOCORRECT_DUMP=<file>` writes every context query (row, context, words, pairs);
/// a script scores them; `CURSIVE_AUTOCORRECT_BLEND=<scores>` reruns with log-linear blends and
/// reports typos fixed at the 0.3 rules' harm (threshold refitted on the dev half per blend).
extension AutocorrectTuningTests {
    nonisolated static let dumpFile = ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_DUMP"]
    nonisolated static let blendFile = ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_BLEND"]

    struct Loaded {
        var all: [Row]
        var lexicon: Lexicon
        var ngram: NGramModel
    }

    func setups() throws -> Loaded {
        let all = try AutocorrectEvaluationTests.rows(path: Self.file)
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        let lexicon = try #require(Lexicon(contentsOf: base.appending(path: "en-US.lexicon")))
        let ngram = try #require(NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon))
        return Loaded(all: all, lexicon: lexicon, ngram: ngram)
    }

    @Test(.enabled(if: file != nil && dumpFile != nil))
    func dumpContextQueries() throws {
        let loaded = try setups()
        let (all, lexicon, ngram) = (loaded.all, loaded.lexicon, loaded.ngram)
        var lines: [String] = []
        for (index, row) in all.enumerated() {
            let context = SwipeContext.words(before: row.before)
            var words = Set<String>(), pairs = Set<String>()
            _ = Autocorrection.noisyChannelDecision(
                for: row.typed, lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                learnedUses: { _ in 0 },
                atSentenceStart: FinishedWord(textBeforeCursor: row.before + row.typed)?.atSentenceStart ?? true,
                contextLogProbabilities: { candidates in
                    words.formUnion(candidates)
                    return ngram.contextualLogProbabilities(of: candidates, after: context)
                },
                pairLogProbability: { first, second in
                    pairs.insert(first + " " + second)
                    return ngram.contextualLogProbabilities(of: [second], after: context + [first])?.first
                }
            )
            let object: [String: Any] = [
                "row": index, "context": context, "words": words.sorted(), "pairs": pairs.sorted(),
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            try lines.append(#require(String(bytes: data, encoding: .utf8)))
        }
        try lines.joined(separator: "\n").write(toFile: #require(Self.dumpFile), atomically: true, encoding: .utf8)
        print("BLEND dumped \(lines.count) rows")
    }

    /// "row<TAB>word" and "row<TAB>first second" → log P from the second model.
    static func secondModelScores() throws -> [String: Float] {
        var second: [String: Float] = [:]
        for line in try String(contentsOfFile: #require(blendFile), encoding: .utf8).split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            if fields.count == 3, let value = Float(fields[2]) {
                second["\(fields[0])\t\(fields[1])"] = value
            }
        }
        return second
    }

    @Test(.enabled(if: file != nil && blendFile != nil))
    func blendASecondContextModel() throws {
        let loaded = try setups()
        let (all, lexicon, ngram) = (loaded.all, loaded.lexicon, loaded.ngram)
        let second = try Self.secondModelScores()
        let indexed = Array(all.enumerated())
        let dev = indexed.filter { ($0.offset / 2) % 2 == 0 }
        let test = indexed.filter { ($0.offset / 2) % 2 == 1 }
        let model = Autocorrection.ChannelModel.standard
        for weight: Float in [0, 0.3, 0.5, 0.6, 0.7] {
            func outcomes(_ rows: [(offset: Int, element: Row)]) -> [Outcome] {
                rows.compactMap { index, row in
                    let context = SwipeContext.words(before: row.before)
                    func blend(_ base: Float, _ key: String) -> Float {
                        guard weight > 0, let other = second["\(index)\t\(key)"] else { return base }
                        return (1 - weight) * base + weight * max(other, -14)
                    }
                    guard let decision = Autocorrection.noisyChannelDecision(
                        for: row.typed, lexicons: [lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                        learnedUses: { _ in 0 },
                        atSentenceStart: FinishedWord(textBeforeCursor: row.before + row.typed)?.atSentenceStart
                            ?? true,
                        contextLogProbabilities: { candidates in
                            ngram.contextualLogProbabilities(of: candidates, after: context).map { values in
                                zip(candidates, values).map { blend($1, $0) }
                            }
                        },
                        pairLogProbability: { first, next in
                            ngram.contextualLogProbabilities(of: [next], after: context + [first])?.first
                                .map { blend($0, first + " " + next) }
                        },
                        model: model
                    ), decision.lead >= model.lead(.balanced) else { return nil }
                    let right = row.kind != "clean" && AutocorrectEvaluationTests.same(decision.text, row.meant)
                    let extra = model.threshold(
                        .eager, typedIsWord: decision.typedIsWord, isContraction: decision.isContraction
                    ) - model.threshold(.eager, typedIsWord: false)
                    return Outcome(logOdds: decision.logOdds - extra, isRight: right)
                }
            }
            let onDev = outcomes(dev), onTest = outcomes(test)
            for strength in CorrectionStrength.allCases {
                let fitted = fixedAtBudget(onDev, budget: Self.rulesHarmOnDev[strength] ?? 0)
                let result = tally(onTest, threshold: fitted.threshold)
                print("BLEND weight \(weight) \(strength): test fixed \(result.fixed), harm \(result.harm)"
                    + " (threshold \(fitted.threshold))")
            }
        }
    }
}
