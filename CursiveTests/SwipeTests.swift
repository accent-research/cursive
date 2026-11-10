@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct SwipeTests {
    private func makeKeyboard() -> KeyboardView {
        let view = KeyboardView(theme: .darkYellow)
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        return view
    }

    /// A path through the centers of the given letters' keys, 10 samples per hop.
    private func path(through word: String, on view: KeyboardView) -> SwipePath {
        let keys = view.swipeKeys()
        let centers = word.map { char in keys.first { $0.label == String(char) }?.center ?? .zero }
        var points: [SwipePoint] = []
        for (index, (start, end)) in zip(centers, centers.dropFirst()).enumerated() {
            for step in 0 ..< 10 {
                let frac = Double(step) / 10
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac,
                    time: Double(index * 10 + step) * 0.01
                ))
            }
        }
        if let last = centers.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: Double(points.count) * 0.01))
        }
        return SwipePath(points: points, width: view.bounds.width, height: view.bounds.height)
    }

    @Test func swipeKeysAreTheLettersNormalised() {
        let keys = makeKeyboard().swipeKeys()
        #expect(keys.count == 26)
        for key in keys {
            #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(key.frame), "\(key.label)")
        }
    }

    @Test func stubDecoderReturnsKeysPassedThroughWithoutRepeats() {
        let view = makeKeyboard()
        // q → p runs along the whole top row.
        let candidates = KeySequenceDecoder().decode(path(through: "qp", on: view), keys: view.swipeKeys(), context: [])
        #expect(candidates == ["qwertyuiop"])
        // Straight down from t lands on g, then v.
        let down = KeySequenceDecoder.keySequence(path(through: "tgv", on: view), keys: view.swipeKeys())
        #expect(down == ["t", "g", "v"])
    }

    @Test func stubDecoderHandlesEmptyInput() {
        let empty = SwipePath(points: [], width: 430, height: 230)
        #expect(KeySequenceDecoder().decode(empty, keys: makeKeyboard().swipeKeys(), context: []).isEmpty)
        let lone = SwipePath(points: [SwipePoint(x: 0.5, y: 0.5, time: 0)], width: 430, height: 230)
        #expect(KeySequenceDecoder().decode(lone, keys: [], context: []).isEmpty)
    }

    @Test func normalisedPathScalesToTheKeyArea() {
        let view = makeKeyboard()
        let path = view.normalizedPath(
            [(CGPoint(x: 0, y: 0), 10), (CGPoint(x: 215, y: view.bounds.height), 10.25)], startTime: 10
        )
        #expect(path.points == [SwipePoint(x: 0, y: 0, time: 0), SwipePoint(x: 0.5, y: 1, time: 0.25)])
        #expect(path.width == 430)
    }

    // MARK: - Log

    private func makeLog() throws -> (SwipeLog, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwipeLogTests-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: "SwipeLogTests-\(UUID())"))
        return (SwipeLog(directory: folder, defaults: defaults), folder)
    }

    @Test func logIsOffByDefault() throws {
        let (log, _) = try makeLog()
        #expect(!log.isEnabled)
        log.isEnabled = true
        #expect(log.isEnabled)
    }

    @Test func logRoundTripsAndClears() throws {
        let (log, folder) = try makeLog()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = SwipePath(points: [SwipePoint(x: 0.1, y: 0.2, time: 0)], width: 430, height: 230)
        let first = SwipeLog.Entry(date: Date(timeIntervalSince1970: 1_000_000), path: path, candidates: ["qw"])
        let second = SwipeLog.Entry(date: Date(timeIntervalSince1970: 2_000_000), path: path, candidates: [])
        log.append(first)
        log.append(second)
        #expect(log.entries() == [first, second])
        let excluded = try folder.appending(path: "SwipeLog")
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        log.clear()
        #expect(log.entries().isEmpty)
    }
}

// MARK: - FUTO spike helpers

struct FUTOPreprocessingTests {
    @Test func greedyCTCMergesRepeatsAndDropsBlank() {
        // 3 classes: 0, 1, blank (2). Steps argmax: 0, 0, 2, 0, 1, 1, 2.
        let steps = [0, 0, 2, 0, 1, 1, 2]
        var logProbs: [Float] = []
        for best in steps {
            logProbs += (0 ..< 3).map { $0 == best ? 0 : -5 }
        }
        #expect(FUTOSwipeDecoder.greedyCTC(logProbs, steps: steps.count, classes: 3) == [0, 0, 1])
    }

    @Test func resampleGivesSixtyFourPointsEndToEnd() {
        let points = [
            SwipePoint(x: 0, y: 0, time: 0), SwipePoint(x: 1, y: 0.5, time: 0.5), SwipePoint(x: 1, y: 1, time: 1),
        ]
        let resampled = FUTOSwipeDecoder.resample(points)
        #expect(resampled.count == 64)
        #expect(resampled.first?.x == 0)
        #expect(abs((resampled.last?.y ?? 0) - 1) < 1e-9)
    }

    @MainActor @Test func letterFrameMatchesFUTOsQwertyCentres() throws {
        let view = KeyboardView(theme: .darkYellow)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let frame = try #require(LetterFrame(keys: keys))
        // FUTO's README frame: q (0.05, 1/6), p (0.95, 1/6), g (0.50, 0.5), z (0.20, 5/6).
        let expected: [String: (Double, Double)] = [
            "q": (0.05, 1.0 / 6), "p": (0.95, 1.0 / 6), "g": (0.50, 0.5), "z": (0.20, 5.0 / 6),
        ]
        for (label, target) in expected {
            let key = try #require(keys.first { $0.label == label })
            let mapped = frame.map(x: key.center.x, y: key.center.y, time: 0)
            #expect(abs(mapped.x - target.0) < 0.03, "\(label) x \(mapped.x)")
            #expect(abs(mapped.y - target.1) < 0.03, "\(label) y \(mapped.y)")
        }
    }
}
