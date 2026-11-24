@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Fits the noisy-channel autocorrect's costs (2026-11-24): on the even pairs of rows of the evaluation
/// set (`AutocorrectEvaluationTests`; a clean row and a typo row alternate; the odd pairs stay for the final numbers), for each setting
/// of the costs, how many typos are fixed while doing no more harm (typos changed to the wrong
/// word, plus correct words changed) than the 0.3 rules at Balanced. Coordinate search; then the
/// threshold that matches the rules' harm at each strength. Skipped unless the test runner gets
/// `CURSIVE_AUTOCORRECT_TUNE=<the evaluation file>`.
@MainActor
struct AutocorrectTuningTests {
    nonisolated static let file = ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_TUNE"]

    typealias Row = AutocorrectEvaluationTests.Row

    struct Setup {
        let rows: [Row]
        let lexicon: Lexicon
        let ngram: NGramModel

        func context(_ row: Row) -> [String] {
            SwipeContext.words(before: row.before)
        }
    }

    /// The user's reports (the unit tests' cases, 2026-11-13 to 11-23), at Balanced: what must
    /// stay as typed (slang, speech, words that fit) and what must be corrected. Web text has
    /// almost no slang, so without these the fit would correct every unknown word.
    static let guards: [(typed: String, context: [String], expected: String?)] = [
        ("rizz", ["the"], nil), ("rizz", [], nil), ("yeet", ["just"], nil), ("yeet", [], nil), ("smol", ["so"], nil),
        ("brb", [], nil), ("omg", ["oh"], nil), ("lol", [], nil), ("srsly", [], nil), ("skrrt", [], nil),
        ("bae", ["my"], nil), ("grok", ["i"], nil), ("cringe", ["so"], nil), ("kinda", ["i"], nil),
        ("gonna", ["i'm"], nil), ("um", ["well"], nil), ("uh", ["and"], nil), ("id", ["your"], nil),
        ("its", [], nil), ("were", ["they"], nil), ("ill", ["i", "feel"], nil), ("ya", ["see"], nil),
        ("ok", ["is", "it"], nil), ("ox", ["an"], nil), ("quokka", ["a"], nil), ("inky", ["the"], nil),
        ("im", [], "I'm"), ("im", ["i", "think"], "I'm"), ("cant", ["i"], "can't"), ("wont", ["it"], "won't"),
        ("hes", ["and"], "he's"), ("ir", ["i", "think"], "it"), ("ir", ["make"], "it"), ("inly", ["the"], "only"),
        ("seemless", ["it", "felt"], "seamless"), ("forthe", ["thanks"], "for the"), ("alot", ["thanks"], "a lot"),
        ("upto", ["what", "are", "you"], "up to"), ("teh", [], "the"), ("builtin", ["a"], "built-in"),
        ("abd", ["you"], "and"), ("xray", [], "x-ray"), ("becuase", [], "because"), ("wnat", [], "what"),
    ]
    static let guardWeight = 40

    /// How many guards this model breaks at its Balanced threshold.
    func guardFailures(_ setup: Setup, _ model: Autocorrection.ChannelModel, threshold: Float) -> [String] {
        Self.guards.compactMap { item in
            let decision = Autocorrection.noisyChannelDecision(
                for: item.typed, lexicons: [setup.lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                learnedUses: { _ in 0 }, atSentenceStart: item.context.isEmpty,
                contextLogProbabilities: { setup.ngram.contextualLogProbabilities(of: $0, after: item.context) },
                pairLogProbability: {
                    setup.ngram.contextualLogProbabilities(of: [$1], after: item.context + [$0])?.first
                },
                model: model
            )
            var out: String?
            if let decision {
                let extra = model.threshold(.eager, typedIsWord: decision.typedIsWord, isContraction: decision.isContraction)
                    - model.threshold(.eager, typedIsWord: false)
                out = decision.logOdds - extra >= threshold ? decision.text : nil
            }
            return out?.lowercased() == item.expected?.lowercased() ? nil : "\(item.typed)→\(out ?? "-")"
        }
    }

    /// Typos fixed at the Balanced budget, less `guardWeight` per broken guard.
    func objective(_ setup: Setup, _ model: Autocorrection.ChannelModel, budget: Int) -> (score: Int, failures: [String]) {
        let fitted = fixedAtBudget(outcomes(setup, model), budget: budget)
        let failures = guardFailures(setup, model, threshold: fitted.threshold)
        return (fitted.fixed - Self.guardWeight * failures.count, failures)
    }

    /// One row's outcome if corrected: the effective log-odds (less the real-word extra) and
    /// whether the change would be right.
    struct Outcome {
        var logOdds: Float
        var isRight: Bool
    }

    @Test(.enabled(if: file != nil))
    func fitTheNoisyChannel() throws {
        let all = try AutocorrectEvaluationTests.rows(path: Self.file)
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        let lexicon = try #require(Lexicon(contentsOf: base.appending(path: "en-US.lexicon")))
        let ngram = try #require(NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon))
        let dev = Setup(rows: all.enumerated().filter { ($0.offset / 2) % 2 == 0 }.map(\.element), lexicon: lexicon, ngram: ngram)
        let test = Setup(rows: all.enumerated().filter { ($0.offset / 2) % 2 == 1 }.map(\.element), lexicon: lexicon, ngram: ngram)

        let budgets = Dictionary(uniqueKeysWithValues: CorrectionStrength.allCases.map { ($0, rulesHarm(dev, $0)) })
        print("TUNE rules harm on dev: \(budgets.sorted { "\($0.key)" < "\($1.key)" }.map { "\($0.key) \($0.value)" })")
        let budget = try #require(budgets[.balanced])

        var model = Autocorrection.ChannelModel.standard
        let start = objective(dev, model, budget: budget)
        var best = start.score
        print("TUNE start: \(best), guards failing: \(start.failures)")
        // What web text can't teach is held within limits (2026-11-24): joins and space-bar slips
        // cost at least a typo (the set only joins real neighbours, so it would make them free);
        // real words keep at least a nat's margin; an unknown word (slang, names) isn't made
        // less likely than a rare word (the clean text has almost none). Apostrophes stay cheap
        // (contractions typed without them are common, and the set has few).
        let knobs: [(String, WritableKeyPath<Autocorrection.ChannelModel, Float>, [Float], ClosedRange<Float>)] = [
            ("natsPerPenaltyPoint", \.natsPerPenaltyPoint, [-0.02, 0.02, -0.01, 0.01], 0.02 ... 0.2),
            ("joinCost", \.joinCost, [-1, 1, -0.5, 0.5], -8 ... -3),
            ("spaceSlipCost", \.spaceSlipCost, [-1, 1, -0.5, 0.5], -8 ... -3),
            ("unknownWord", \.unknownWord, [6, 4, -2, 2, -1, 1], -20 ... -8),
            ("unknownWordPerLetter", \.unknownWordPerLetter, [-1, -0.5, -0.3, 0.3, -0.1, 0.1], -4 ... 0),
            ("realWordExtra", \.realWordExtra, [2, -1, 1, -0.5, 0.5], 2 ... 6),
            ("contractionExtra", \.contractionExtra, [-0.5, 0.5], 0.5 ... 3),
        ]
        for round in 1 ... 3 {
            var changed = false
            for (name, path, steps, range) in knobs {
                for step in steps {
                    var trial = model
                    trial[keyPath: path] += step
                    guard range.contains(trial[keyPath: path]) else { continue }
                    let result = objective(dev, trial, budget: budget)
                    if result.score > best {
                        best = result.score
                        model = trial
                        changed = true
                        print("TUNE round \(round): \(name) \(trial[keyPath: path]) → \(result.score), failing \(result.failures)")
                    }
                }
            }
            if !changed { break }
        }
        print("TUNE model: \(model)")
        // Thresholds per strength at the rules' harm, then the held-out half.
        let devOutcomes = outcomes(dev, model)
        let testOutcomes = outcomes(test, model)
        for strength in CorrectionStrength.allCases {
            let budget = budgets[strength] ?? 0
            let fitted = fixedAtBudget(devOutcomes, budget: budget)
            let onTest = tally(testOutcomes, threshold: fitted.threshold)
            print("TUNE \(strength): threshold \(fitted.threshold), dev fixed \(fitted.fixed) (harm ≤ \(budget));"
                + " test fixed \(onTest.fixed), harm \(onTest.harm) of \(test.rows.count) rows;"
                + " rules on test: \(rulesTally(test, strength))")
        }
    }

    /// The rules' harm (typos changed wrongly plus clean words changed) on these rows.
    func rulesHarm(_ setup: Setup, _ strength: CorrectionStrength) -> Int {
        rulesTally(setup, strength).harm
    }

    func rulesTally(_ setup: Setup, _ strength: CorrectionStrength) -> (fixed: Int, harm: Int) {
        var fixed = 0, harm = 0
        for row in setup.rows {
            let out = AutocorrectEvaluationTests.correct(row, lexicon: setup.lexicon, model: setup.ngram, strength: strength)
            guard let out, !AutocorrectEvaluationTests.same(out, row.typed) else { continue }
            if row.kind != "clean", AutocorrectEvaluationTests.same(out, row.meant) {
                fixed += 1
            } else {
                harm += 1
            }
        }
        return (fixed, harm)
    }

    func outcomes(_ setup: Setup, _ model: Autocorrection.ChannelModel) -> [Outcome] {
        setup.rows.compactMap { row in
            let context = setup.context(row)
            let atStart = FinishedWord(textBeforeCursor: row.before + row.typed)?.atSentenceStart ?? true
            guard let decision = Autocorrection.noisyChannelDecision(
                for: row.typed, lexicons: [setup.lexicon], isUserWord: { _ in false }, isDemoted: { _ in false },
                learnedUses: { _ in 0 }, atSentenceStart: atStart,
                contextLogProbabilities: { setup.ngram.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { setup.ngram.contextualLogProbabilities(of: [$1], after: context + [$0])?.first },
                model: model
            ) else { return nil }
            let right = row.kind != "clean" && AutocorrectEvaluationTests.same(decision.text, row.meant)
            let extra = model.threshold(.eager, typedIsWord: decision.typedIsWord, isContraction: decision.isContraction)
                - model.threshold(.eager, typedIsWord: false)
            return Outcome(logOdds: decision.logOdds - extra, isRight: right)
        }
    }

    /// The lowest threshold (never below zero: a correction must be likelier than every other
    /// reading together) whose harm stays within `budget`, and the typos it fixes.
    func fixedAtBudget(_ outcomes: [Outcome], budget: Int) -> (fixed: Int, threshold: Float) {
        let sorted = outcomes.filter { $0.logOdds >= 0 }.sorted { $0.logOdds > $1.logOdds }
        var fixed = 0, harm = 0, bestFixed = 0
        var threshold = sorted.first.map { $0.logOdds + 1 } ?? 0
        for outcome in sorted {
            if outcome.isRight { fixed += 1 } else { harm += 1 }
            if harm > budget { break }
            if fixed >= bestFixed {
                bestFixed = fixed
                threshold = outcome.logOdds
            }
        }
        return (bestFixed, threshold)
    }

    func tally(_ outcomes: [Outcome], threshold: Float) -> (fixed: Int, harm: Int) {
        let changed = outcomes.filter { $0.logOdds >= threshold }
        return (changed.count { $0.isRight }, changed.count { !$0.isRight })
    }
}
