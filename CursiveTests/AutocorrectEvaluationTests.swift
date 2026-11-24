@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Autocorrect on public text with thumb-style typos (2026-11-24, the noisy-channel refactor):
/// the set from `training/cursive_train/typo_eval.py` (a held-out C4 shard, half the rows with
/// one typo, half clean). Skipped unless the test runner gets `CURSIVE_AUTOCORRECT_EVAL`:
///
///     TEST_RUNNER_CURSIVE_AUTOCORRECT_EVAL=$PWD/training/data/eval/autocorrect/c4-00063.tsv \
///         xcodebuild test … -only-testing:CursiveTests/AutocorrectEvaluationTests
///
/// Calls autocorrect as the keyboard does (the bundled dictionary and context model, the words
/// before in the sentence, sentence starts as the keyboard sees them; no learned words) and
/// prints `AUTOCORRECT` lines per strength and typo kind: fixed, wrong (changed to something
/// else), missed (left), and for clean words how many were changed. `CURSIVE_AUTOCORRECT_LIMIT`
/// takes the first N rows.
@MainActor
struct AutocorrectEvaluationTests {
    nonisolated static let file = ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_EVAL"]
    nonisolated static let limit = ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_LIMIT"].flatMap { Int($0) }
    /// `noisy`: the noisy-channel autocorrect instead of the rules.
    nonisolated static let engine: Autocorrection.Engine =
        ProcessInfo.processInfo.environment["CURSIVE_AUTOCORRECT_ENGINE"] == "noisy" ? .noisyChannel : .rules

    struct Row {
        var before: String
        var typed: String
        var meant: String
        var kind: String
    }

    struct Tally {
        var fixed = 0, wrong = 0, missed = 0
        var total: Int {
            fixed + wrong + missed
        }
    }

    @Test(.enabled(if: file != nil))
    func autocorrectOnPublicText() throws {
        let rows = try Self.rows()
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        let lexicon = try #require(Lexicon(contentsOf: base.appending(path: "en-US.lexicon")))
        let model = try #require(NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon))
        for strength in CorrectionStrength.allCases {
            var tallies: [String: Tally] = [:]
            let started = Date()
            for row in rows {
                let out = Self.correct(row, lexicon: lexicon, model: model, strength: strength) ?? row.typed
                var tally = tallies[row.kind, default: Tally()]
                if Self.same(out, row.meant) {
                    if row.kind == "clean" || !Self.same(row.typed, row.meant) {
                        tally.fixed += 1
                    } else {
                        tally.missed += 1
                    }
                } else if Self.same(out, row.typed) {
                    tally.missed += 1
                } else {
                    tally.wrong += 1
                }
                tallies[row.kind] = tally
            }
            let perWord = Date().timeIntervalSince(started) * 1000 / Double(rows.count)
            Self.report(tallies, strength: strength, perWord: perWord)
        }
    }

    /// For a clean row, "fixed" counts words left alone and "wrong" words changed.
    static func report(_ tallies: [String: Tally], strength: CorrectionStrength, perWord: Double) {
        var typos = Tally()
        for (kind, tally) in tallies.sorted(by: { $0.key < $1.key }) {
            print("AUTOCORRECT \(strength) \(kind): \(tally.total) rows, fixed \(tally.fixed),"
                + " wrong \(tally.wrong), missed \(tally.missed)")
            if kind != "clean" {
                typos.fixed += tally.fixed
                typos.wrong += tally.wrong
                typos.missed += tally.missed
            }
        }
        let clean = tallies["clean", default: Tally()]
        let fixedShare = Double(typos.fixed) / Double(max(typos.total, 1)) * 100
        let wrongShare = Double(typos.wrong) / Double(max(typos.total, 1)) * 100
        let changedShare = Double(clean.wrong) / Double(max(clean.total, 1)) * 100
        print(String(
            format: "AUTOCORRECT %@ TOTAL: typos fixed %.2f %%, typos wrong %.2f %%,"
                + " clean words changed %.2f %% (%d), %.2f ms a word",
            "\(strength)", fixedShare, wrongShare, changedShare, clean.wrong, perWord
        ))
    }

    static func correct(_ row: Row, lexicon: Lexicon, model: NGramModel, strength: CorrectionStrength) -> String? {
        let context = SwipeContext.words(before: row.before)
        let atSentenceStart = FinishedWord(textBeforeCursor: row.before + row.typed)?.atSentenceStart ?? true
        return Autocorrection.correction(
            for: row.typed, lexicons: [lexicon], strength: strength, atSentenceStart: atSentenceStart,
            contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
            pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first },
            engine: engine
        )
    }

    /// Apostrophes either way, and a sentence-start capital the keyboard adds itself.
    static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.replacingOccurrences(of: "’", with: "'") == rhs.replacingOccurrences(of: "’", with: "'")
    }

    static func rows(path: String? = file) throws -> [Row] {
        let text = try String(contentsOfFile: try #require(path), encoding: .utf8)
        let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line -> Row? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            return Row(before: fields[0], typed: fields[1], meant: fields[2], kind: fields[3])
        }
        return limit.map { Array(rows.prefix($0)) } ?? rows
    }
}
