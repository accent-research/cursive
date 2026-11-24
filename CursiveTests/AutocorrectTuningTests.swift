@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Fits the noisy-channel autocorrect's costs (2026-11-24): on the even pairs of rows of the
/// evaluation set (`AutocorrectEvaluationTests`; a clean row and a typo row alternate; the odd
/// pairs stay for the final numbers), for each setting of the costs, how many typos are fixed
/// while doing no more harm (typos changed to the wrong word, plus correct words changed) than the
/// 0.3 rules at Balanced, less a penalty per broken user case (`guards`). Coordinate search; then
/// the threshold that matches the rules' harm at each strength. Skipped unless the test runner
/// gets `CURSIVE_AUTOCORRECT_TUNE=<the evaluation file>`. The shipped thresholds and leads were
/// then set by the user's cases (`Autocorrection.ChannelModel`).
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
    struct Guard {
        var typed: String
        var context: [String]
        var expected: String?

        init(_ typed: String, _ context: [String], _ expected: String?) {
            (self.typed, self.context, self.expected) = (typed, context, expected)
        }
    }

    static let guards: [Guard] = [
        .init("rizz", ["the"], nil), .init("rizz", [], nil), .init("yeet", ["just"], nil), .init("yeet", [], nil),
        .init(
            "smol",
            ["so"],
            nil
        ),
        .init("brb", [], nil), .init("omg", ["oh"], nil), .init("lol", [], nil), .init("srsly", [], nil), .init(
            "skrrt",
            [],
            nil
        ),
        .init("bae", ["my"], nil), .init("grok", ["i"], nil), .init("cringe", ["so"], nil), .init("kinda", ["i"], nil),
        .init("gonna", ["i'm"], nil), .init("um", ["well"], nil), .init("uh", ["and"], nil), .init("id", ["your"], nil),
        .init("its", [], nil), .init("were", ["they"], nil), .init("ill", ["i", "feel"], nil), .init(
            "ya",
            ["see"],
            nil
        ),
        .init("ok", ["is", "it"], nil), .init("ox", ["an"], nil), .init("quokka", ["a"], nil), .init(
            "inky",
            ["the"],
            nil
        ),
        .init("im", [], "I'm"), .init("im", ["i", "think"], "I'm"), .init("cant", ["i"], "can't"), .init(
            "wont",
            ["it"],
            "won't"
        ),
        .init("hes", ["and"], "he's"), .init("ir", ["i", "think"], "it"), .init("ir", ["make"], "it"), .init(
            "inly",
            ["the"],
            "only"
        ),
        .init("seemless", ["it", "felt"], "seamless"), .init("forthe", ["thanks"], "for the"), .init(
            "alot",
            ["thanks"],
            "a lot"
        ),
        .init("upto", ["what", "are", "you"], "up to"), .init("teh", [], "the"), .init("builtin", ["a"], "built-in"),
        .init("abd", ["you"], "and"), .init("xray", [], "x-ray"), .init("becuase", [], "because"), .init(
            "wnat",
            [],
            "what"
        ),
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
                let extra = model.threshold(
                    .eager,
                    typedIsWord: decision.typedIsWord,
                    isContraction: decision.isContraction
                )
                    - model.threshold(.eager, typedIsWord: false)
                let passes = decision.logOdds - extra >= threshold && decision.lead >= model.lead(.balanced)
                out = passes ? decision.text : nil
            }
            return out?.lowercased() == item.expected?.lowercased() ? nil : "\(item.typed)→\(out ?? "-")"
        }
    }

    struct Score {
        var value: Int
        var failures: [String]
    }

    /// Typos fixed at the Balanced budget, less `guardWeight` per broken guard.
    func objective(_ setup: Setup, _ model: Autocorrection.ChannelModel, budget: Int) -> Score {
        let fitted = fixedAtBudget(outcomes(setup, model), budget: budget)
        let failures = guardFailures(setup, model, threshold: fitted.threshold)
        return Score(value: fitted.fixed - Self.guardWeight * failures.count, failures: failures)
    }

    struct Knob {
        var name: String
        var path: WritableKeyPath<Autocorrection.ChannelModel, Float>
        var steps: [Float]
        var range: ClosedRange<Float>
    }

    /// What web text can't teach is held within limits (2026-11-24): joins and space-bar slips
    /// cost at least a typo (the set only joins real neighbours, so it would make them free);
    /// real words keep a margin; an unknown word (slang, names) isn't made less likely than a
    /// rare word (the clean text has almost none). Apostrophes stay cheap (contractions typed
    /// without them are common, and the set has few).
    static let knobs: [Knob] = [
        Knob(
            name: "natsPerPenaltyPoint",
            path: \.natsPerPenaltyPoint,
            steps: [-0.02, 0.02, -0.01, 0.01],
            range: 0.02 ... 0.2
        ),
        Knob(name: "joinCost", path: \.joinCost, steps: [-1, 1, -0.5, 0.5], range: -8 ... -3),
        Knob(name: "spaceSlipCost", path: \.spaceSlipCost, steps: [-1, 1, -0.5, 0.5], range: -8 ... -3),
        Knob(name: "unknownWord", path: \.unknownWord, steps: [6, 4, -2, 2, -1, 1], range: -20 ... -8),
        Knob(
            name: "unknownWordPerLetter",
            path: \.unknownWordPerLetter,
            steps: [-1, -0.5, -0.3, 0.3, -0.1, 0.1],
            range: -4 ... 0
        ),
        Knob(name: "realWordExtra", path: \.realWordExtra, steps: [2, -1, 1, -0.5, 0.5], range: 1 ... 6),
        Knob(name: "contractionExtra", path: \.contractionExtra, steps: [-0.5, 0.5], range: 0.5 ... 3),
    ]

    /// Coordinate search from the shipped model.
    func search(_ dev: Setup, budget: Int) -> Autocorrection.ChannelModel {
        var model = Autocorrection.ChannelModel.standard
        let start = objective(dev, model, budget: budget)
        var best = start.value
        print("TUNE start: \(best), guards failing: \(start.failures)")
        for round in 1 ... 3 {
            var changed = false
            for knob in Self.knobs {
                for step in knob.steps {
                    var trial = model
                    trial[keyPath: knob.path] += step
                    guard knob.range.contains(trial[keyPath: knob.path]) else { continue }
                    let result = objective(dev, trial, budget: budget)
                    if result.value > best {
                        (best, model, changed) = (result.value, trial, true)
                        print("TUNE round \(round): \(knob.name) \(trial[keyPath: knob.path]) → \(result.value),"
                            + " failing \(result.failures)")
                    }
                }
            }
            if !changed {
                break
            }
        }
        return model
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
        let dev = Setup(
            rows: all.enumerated().filter { ($0.offset / 2) % 2 == 0 }.map(\.element),
            lexicon: lexicon,
            ngram: ngram
        )
        let test = Setup(
            rows: all.enumerated().filter { ($0.offset / 2) % 2 == 1 }.map(\.element),
            lexicon: lexicon,
            ngram: ngram
        )

        let budgets = Self.rulesHarmOnDev
        let model = try search(dev, budget: #require(budgets[.balanced]))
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
                + " rules on test: \(Self.rulesOnTest[strength].map { "\($0)" } ?? "?")")
        }
    }

    /// The 0.3 rules' harm (typos changed wrongly plus correct words changed) on the dev half,
    /// and what they fixed and harmed on the test half (measured 2026-11-24, before they were
    /// removed): the budgets the noisy channel is held to.
    static let rulesHarmOnDev: [CorrectionStrength: Int] = [.cautious: 167, .balanced: 267, .eager: 393]
    static let rulesOnTest: [CorrectionStrength: (fixed: Int, harm: Int)] = [
        .cautious: (3153, 162), .balanced: (3608, 284), .eager: (3708, 395),
    ]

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
            ), decision.lead >= model.lead(.balanced) else { return nil }
            let right = row.kind != "clean" && AutocorrectEvaluationTests.same(decision.text, row.meant)
            let extra = model.threshold(
                .eager,
                typedIsWord: decision.typedIsWord,
                isContraction: decision.isContraction
            )
                - model.threshold(.eager, typedIsWord: false)
            return Outcome(logOdds: decision.logOdds - extra, isRight: right)
        }
    }

    /// The lowest threshold (not below -1; ties are kept out by the lead, `outcomes`) whose
    /// harm stays within `budget`, and the typos it fixes.
    func fixedAtBudget(_ outcomes: [Outcome], budget: Int) -> (fixed: Int, threshold: Float) {
        let sorted = outcomes.filter { $0.logOdds >= -1 }.sorted { $0.logOdds > $1.logOdds }
        var fixed = 0, harm = 0, bestFixed = 0
        var threshold = sorted.first.map { $0.logOdds + 1 } ?? 0
        for outcome in sorted {
            if outcome.isRight {
                fixed += 1
            } else {
                harm += 1
            }
            if harm > budget {
                break
            }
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
