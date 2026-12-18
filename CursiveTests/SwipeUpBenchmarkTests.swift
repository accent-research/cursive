@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Quantitative benchmark measuring accuracy loss from the swipe-up capitalization tick and
/// recovery via `SwipeUpCapitalization.prepare` vs. legacy `1.0` `topRowMidY` excision.
///
/// Opt-in via `CURSIVE_SWIPEUP_EVAL_DIR=<path to swipe.futo.org>`:
/// - `CURSIVE_SWIPEUP_SPLIT`: `dev` (default), `test`, or `grid` (`ClearFlow` + `KASROZ`)
/// - `CURSIVE_SWIPEUP_LIMIT`: max evaluated swipes per split (default `3000`)
@MainActor
struct SwipeUpBenchmarkTests {
    nonisolated static let evalDir = ProcessInfo.processInfo.environment["CURSIVE_SWIPEUP_EVAL_DIR"]
    nonisolated static let splitName = ProcessInfo.processInfo.environment["CURSIVE_SWIPEUP_SPLIT"] ?? "dev"
    nonisolated static let limit = ProcessInfo.processInfo.environment["CURSIVE_SWIPEUP_LIMIT"].flatMap(Int.init)
        ?? 3000

    struct Metrics {
        var total = 0
        var top1 = 0
        var top3 = 0
        var twoLetterTotal = 0
        var twoLetterTop1 = 0
        var rowTotal = [0, 0, 0]
        var rowTop1 = [0, 0, 0]

        mutating func record(rank: Int?, secondRow: Int, isTwoLetter: Bool) {
            total += 1
            if rank == 0 { top1 += 1 }
            if let rank, rank < 3 { top3 += 1 }
            if isTwoLetter {
                twoLetterTotal += 1
                if rank == 0 { twoLetterTop1 += 1 }
            }
            if (0 ... 2).contains(secondRow) {
                rowTotal[secondRow] += 1
                if rank == 0 { rowTop1[secondRow] += 1 }
            }
        }

        func pct(_ num: Int, _ den: Int) -> Double {
            den > 0 ? 100.0 * Double(num) / Double(den) : 0
        }

        func summary(label: String, baselineTop1Pct: Double?) -> String {
            let top1Pct = pct(top1, total)
            let top3Pct = pct(top3, total)
            let row1 = pct(rowTop1[0], rowTotal[0])
            let row2 = pct(rowTop1[1], rowTotal[1])
            let row3 = pct(rowTop1[2], rowTotal[2])
            let twoLetterPct = pct(twoLetterTop1, twoLetterTotal)
            let delta = baselineTop1Pct.map { String(format: "%+.2f%%", top1Pct - $0) } ?? "   ref"
            return String(
                format: "%-16s n=%4d top1=%.2f%% (%@) top3=%.2f%% | R1=%.1f%% R2=%.1f%% R3=%.1f%% | 2L=%.1f%%",
                (label as NSString).utf8String ?? "",
                total, top1Pct, delta, top3Pct, row1, row2, row3, twoLetterPct
            )
        }
    }

    struct RegimeResults {
        var raw = Metrics()
        var legacy = Metrics()
        var improved = Metrics()
    }

    @Test(.enabled(if: evalDir != nil))
    func benchmarkUpwardTickErrorAndRecovery() throws {
        let root = URL(filePath: try #require(Self.evalDir))
        let lexicon = try #require(TestModels.sharedLexicon)
        let ngram = try #require(TestModels.sharedNGram)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: ngram))

        switch Self.splitName {
        case "dev":
            try evaluateQWERTY(file: root.appending(path: "dev.jsonl"), name: "swipe1-dev", engine: engine)
        case "test":
            try evaluateQWERTY(file: root.appending(path: "test.jsonl"), name: "swipe1-test", engine: engine)
        case "grid":
            let file = root.appending(path: "swipe-5/swipe5.jsonl")
            try evaluateGrid(file: file, layout: .clearflow, name: "swipe5-clearflow", engine: engine)
            try evaluateGrid(file: file, layout: .kasroz, name: "swipe5-kasroz", engine: engine)
        default:
            Issue.record("Unknown CURSIVE_SWIPEUP_SPLIT: \(Self.splitName)")
        }
    }
}

private extension SwipeUpBenchmarkTests {
    func evaluateQWERTY(file: URL, name: String, engine: SwipeDecoderEngine) throws {
        let view = makeKeyboard(layout: .qwerty, width: 430)
        let cases = try loadCases(
            file: file, layoutFilter: nil, lexicon: engine.lexicon, view: view, maxCount: Self.limit
        )
        runEvaluation(name: name, view: view, engine: engine, cases: cases)
        verifySingleLetterGraze(view: view)
    }

    func evaluateGrid(
        file: URL, layout: LetterLayout, name: String, engine: SwipeDecoderEngine
    ) throws {
        let filter = layout == .clearflow ? "clearflow" : "kasroz"
        let view = makeKeyboard(layout: layout, width: 430)
        let cases = try loadCases(
            file: file, layoutFilter: filter, lexicon: engine.lexicon, view: view, maxCount: Self.limit
        )
        runEvaluation(name: name, view: view, engine: engine, cases: cases)
    }

    func makeKeyboard(layout: LetterLayout, width: CGFloat) -> KeyboardView {
        let view = KeyboardView(theme: .amber)
        view.letterLayout = layout
        view.decodesInBackground = false
        view.settings.liveSwipePreview = false
        let height = KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        return view
    }

    func loadCases(
        file: URL,
        layoutFilter: String?,
        lexicon: Lexicon,
        view: KeyboardView,
        maxCount: Int
    ) throws -> [SwipeUpBenchmarkHelpers.BenchCase] {
        let keys = view.swipeKeys()
        let frame = try #require(LetterFrame(keys: keys))
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        var keyByLetter: [String: (key: KeyCapView, row: Int)] = [:]
        var centerByLetter: [String: CGPoint] = [:]
        for (rowIndex, row) in view.keyViews.enumerated() {
            for keyView in row {
                if case let .character(char) = keyView.spec.action, char.count == 1 {
                    keyByLetter[char.lowercased()] = (keyView, rowIndex)
                    centerByLetter[char.lowercased()] = keyView.center
                }
            }
        }
        var rawCandidates: [SwipeUpBenchmarkHelpers.RawRecord] = []
        let content = try String(contentsOf: file, encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        content.enumerateLines { line, _ in
            guard let data = line.data(using: .utf8),
                  let record = try? decoder.decode(SwipeUpBenchmarkHelpers.RawRecord.self, from: data),
                  record.dualFinger?.isSet != true,
                  record.language ?? "en" == "en",
                  layoutFilter == nil || record.layout == layoutFilter,
                  record.distance ?? 0 < 100_000,
                  record.data.count >= 4,
                  !lexicon.lookup(record.word.lowercased()).isEmpty
            else { return }
            rawCandidates.append(record)
        }
        let strideStep = max(1, rawCandidates.count / max(maxCount * 2, 1))
        var cases: [SwipeUpBenchmarkHelpers.BenchCase] = []
        for index in stride(from: 0, to: rawCandidates.count, by: strideStep) {
            if cases.count >= maxCount { break }
            if let item = buildCase(
                rawCandidates[index], frame: frame, view: view, keys: (keyByLetter, centerByLetter),
                topKeyMinY: topKeyMinY
            ) {
                cases.append(item)
            }
        }
        return cases
    }

    func buildCase(
        _ record: SwipeUpBenchmarkHelpers.RawRecord,
        frame: LetterFrame,
        view: KeyboardView,
        keys: ([String: (key: KeyCapView, row: Int)], [String: CGPoint]),
        topKeyMinY: CGFloat
    ) -> SwipeUpBenchmarkHelpers.BenchCase? {
        guard let letters = SwipeUpBenchmarkHelpers.asciiLetters(for: record.word),
              let firstInfo = keys.0[letters[0]],
              let secondInfo = keys.0[letters[1]]
        else { return nil }
        let samples = SwipeUpBenchmarkHelpers.mapToKeyboardView(record.data, frame: frame, bounds: view.bounds)
        let width = firstInfo.key.bounds.width
        guard hypot(samples[0].0.x - firstInfo.key.center.x, samples[0].0.y - firstInfo.key.center.y) <= 1.2 * width,
              let kL2 = SwipeUpBenchmarkHelpers.secondLetterIndex(
                  samples: samples, letters: letters, centers: keys.1, keyWidth: width
              )
        else { return nil }
        let capY = view.swipeUpCapY(for: firstInfo.key)
        let natural = SwipeUpBenchmarkHelpers.makeTickTrajectory(
            samples: samples,
            tickGeometry: .init(
                kL2: kL2, originKey: firstInfo.key, capY: capY, topKeyMinY: topKeyMinY, regime: .natural
            )
        )
        let fast = SwipeUpBenchmarkHelpers.makeTickTrajectory(
            samples: samples,
            tickGeometry: .init(
                kL2: kL2, originKey: firstInfo.key, capY: capY, topKeyMinY: topKeyMinY, regime: .fastFlick
            )
        )
        return SwipeUpBenchmarkHelpers.BenchCase(
            word: record.word.lowercased(),
            context: SwipeUpBenchmarkHelpers.contextWords(from: record),
            secondLetterRow: min(secondInfo.row, 2),
            isTwoLetter: letters.count == 2,
            originKey: firstInfo.key,
            baseline: samples,
            naturalTick: natural,
            fastFlickTick: fast
        )
    }

    func runEvaluation(
        name: String, view: KeyboardView, engine: SwipeDecoderEngine, cases: [SwipeUpBenchmarkHelpers.BenchCase]
    ) {
        let keys = view.swipeKeys()
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        let topRowMidY = view.keyViews.first?.first?.frame.midY ?? 20
        var baseMetrics = Metrics()
        var natResults = RegimeResults()
        var fastResults = RegimeResults()

        for item in cases {
            let geom = SwipeUpCapitalization.Geometry(
                originFrame: item.originKey.frame, originLetter: nil, topKeyMinY: topKeyMinY, topRowMidY: topRowMidY
            )
            let baseRank = decodeRank(item.baseline, item: item, view: view, keys: keys, engine: engine)
            baseMetrics.record(
                rank: baseRank, secondRow: item.secondLetterRow, isTwoLetter: item.isTwoLetter
            )
            evalRegime(item.naturalTick, item: item, geom: geom, view: view, keys: keys, engine: engine,
                       into: &natResults)
            evalRegime(item.fastFlickTick, item: item, geom: geom, view: view, keys: keys, engine: engine,
                       into: &fastResults)
        }
        let basePct = baseMetrics.pct(baseMetrics.top1, baseMetrics.total)
        print("BENCH \(name) (\(cases.count) swipes):")
        print("  " + baseMetrics.summary(label: "baseline", baselineTop1Pct: nil))
        print("  " + natResults.raw.summary(label: "nat_raw_tick", baselineTop1Pct: basePct))
        print("  " + natResults.legacy.summary(label: "nat_legacy_v1", baselineTop1Pct: basePct))
        print("  " + natResults.improved.summary(label: "nat_improved", baselineTop1Pct: basePct))
        print("  " + fastResults.raw.summary(label: "fast_raw_tick", baselineTop1Pct: basePct))
        print("  " + fastResults.legacy.summary(label: "fast_legacy_v1", baselineTop1Pct: basePct))
        print("  " + fastResults.improved.summary(label: "fast_improved", baselineTop1Pct: basePct))
    }

    // swiftlint:disable:next function_parameter_count
    func evalRegime(
        _ samples: [(CGPoint, TimeInterval)],
        item: SwipeUpBenchmarkHelpers.BenchCase,
        geom: SwipeUpCapitalization.Geometry,
        view: KeyboardView,
        keys: [SwipeKey],
        engine: SwipeDecoderEngine,
        into results: inout RegimeResults
    ) {
        let visitsOther: (Int) -> Bool = { start in
            samples[start...].contains { point, _ in view.key(at: point).map { $0 !== item.originKey } ?? false }
        }
        results.raw.record(
            rank: decodeRank(samples, item: item, view: view, keys: keys, engine: engine),
            secondRow: item.secondLetterRow, isTwoLetter: item.isTwoLetter
        )
        let legRank: Int? = if case let .word(pts) = SwipeUpBenchmarkHelpers.legacyPrepare(
            samples: samples, geometry: geom, visitsOtherKeyAfter: visitsOther
        ) {
            decodeRank(pts, item: item, view: view, keys: keys, engine: engine)
        } else { nil }
        results.legacy.record(rank: legRank, secondRow: item.secondLetterRow, isTwoLetter: item.isTwoLetter)

        var tracking = KeyboardView.SwipeTracking(
            touch: ObjectIdentifier(UIView()), origin: item.originKey.center, originKey: item.originKey,
            startTime: 0, samples: samples
        )
        tracking.capitalizedBySwipeUp = true
        let prepared = view.prepareSwipeJob(samples: samples, tracking: tracking)
        let impRank = prepared.singleLetter != nil
            ? nil : rank(of: item.word, in: engine.decode(prepared.path, keys: keys, context: item.context))
        results.improved.record(rank: impRank, secondRow: item.secondLetterRow, isTwoLetter: item.isTwoLetter)
    }

    func decodeRank(
        _ samples: [(CGPoint, TimeInterval)],
        item: SwipeUpBenchmarkHelpers.BenchCase,
        view: KeyboardView,
        keys: [SwipeKey],
        engine: SwipeDecoderEngine
    ) -> Int? {
        let path = view.normalizedPath(samples, startTime: 0)
        return rank(of: item.word, in: engine.decode(path, keys: keys, context: item.context))
    }

    func rank(of word: String, in candidates: [String]) -> Int? {
        candidates.firstIndex { $0.lowercased() == word }
    }

    func verifySingleLetterGraze(view: KeyboardView) {
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        let topRowMidY = view.keyViews.first?.first?.frame.midY ?? 20
        var legacySingle = 0
        var improvedSingle = 0
        var total = 0
        for keyView in view.keyViews.joined() {
            guard case let .character(letter) = keyView.spec.action, letter.count == 1,
                  ("a" ... "z").contains(letter)
            else { continue }
            total += 1
            let capY = view.swipeUpCapY(for: keyView)
            let grazeX = min(view.bounds.width - 12, keyView.center.x + keyView.bounds.width * 0.9)
            let samples: [(CGPoint, TimeInterval)] = [
                (keyView.center, 0.0),
                (CGPoint(x: keyView.center.x, y: capY - 8), 0.08),
                (CGPoint(x: grazeX, y: topKeyMinY + 2.0), 0.14),
            ]
            let geom = SwipeUpCapitalization.Geometry(
                originFrame: keyView.frame, originLetter: letter, topKeyMinY: topKeyMinY, topRowMidY: topRowMidY
            )
            let visitsOther: (Int) -> Bool = { start in
                samples[start...].contains { point, _ in view.key(at: point).map { $0 !== keyView } ?? false }
            }
            if case .singleLetter = SwipeUpBenchmarkHelpers.legacyPrepare(
                samples: samples, geometry: geom, visitsOtherKeyAfter: visitsOther
            ) { legacySingle += 1 }
            var tracking = KeyboardView.SwipeTracking(
                touch: ObjectIdentifier(UIView()), origin: keyView.center, originKey: keyView,
                startTime: 0, samples: samples
            )
            tracking.capitalizedBySwipeUp = true
            let job = view.prepareSwipeJob(samples: samples, tracking: tracking)
            if job.singleLetter == letter { improvedSingle += 1 }
        }
        print(
            "BENCH single_letter_graze (\(total) keys): legacy=\(legacySingle)/\(total) "
                + "improved=\(improvedSingle)/\(total)"
        )
    }
}
