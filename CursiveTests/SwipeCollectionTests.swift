@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// TEMPORARY: the swipe collection of the 0.3 test builds (remove with it in 0.3.1).
@MainActor
struct SwipeCollectionTests {
    private func scratch() throws -> (SwipeCollection, URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "collection-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: base.lastPathComponent))
        return (SwipeCollection(base: base, defaults: defaults), base)
    }

    private func lines(_ collection: SwipeCollection) throws -> [[String: Any]] {
        collection.flush()
        let text = try String(contentsOf: collection.fileURL, encoding: .utf8)
        return try text.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func storesOutsideBackupsAndDeletesEverything() throws {
        let (collection, base) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        collection.isEnabled = true
        let id = collection.nextID()
        collection.append(.init(id: id, t: collection.elapsed(), kind: .delete))
        collection.append(.init(id: id, t: collection.elapsed(), kind: .kept, word: "hello"))
        #expect(try lines(collection).map { $0["kind"] as? String } == ["delete", "kept"])
        let folder = collection.fileURL.deletingLastPathComponent()
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        collection.delete()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(collection.swipeCount == 0)
        #expect(collection.nextID() == 1)
    }

    /// A real swipe through the harness: stored with its context (two words), score parts that
    /// add up, and what happened to the word afterwards.
    @Test func aSwipeIsStoredWithItsScorePartsAndOutcomes() throws {
        let harness = try KeyboardHarness(text: "We said ")
        let controller = harness.controller
        let lexicon = try #require(controller.lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        controller.decoderEngine = engine
        let collection = KeyboardViewController.swipeCollection
        collection.isEnabled = true

        let (keys, points) = Self.helloSwipe()
        let path = SwipePath(points: points, width: 430, height: 230)

        let context = controller.keyboardViewSwipeContext(controller.keyboardView)
        let candidates = engine.decode(path, keys: keys, context: context)
        controller.keyboardView.lastSwipeCapture = KeyboardView.SwipeCapture(
            split: false, twoThumbs: false, touchSamples: points.count, maxDeliveryGap: 9, longDeliveryGaps: 0,
            keys: keys, width: 430, height: 230, liftTime: ProcessInfo.processInfo.systemUptime
        )
        controller.keyboardView(controller.keyboardView, didSwipe: path, candidates: candidates)
        controller.textDidChange(nil)
        let inserted = try #require(candidates.first)
        #expect(harness.text == "We said \(inserted)")
        // Finishing the next word confirms the swiped one.
        harness.type(" world ")

        let records = try lines(collection)
        let swipe = try #require(records.first { $0["type"] as? String == "swipe" })
        #expect(swipe["context"] as? [String] == ["We", "said"])
        #expect(swipe["inserted"] as? String == inserted)
        #expect((swipe["points"] as? [[Double]])?.count == points.count)
        #expect((swipe["keys"] as? [Any])?.count == 26)
        let alpha = try #require(swipe["alpha"] as? Double)
        let parts = try #require(swipe["candidates"] as? [[String: Any]])
        #expect(parts.first?["word"] as? String == inserted)
        for part in parts {
            let base = try #require(part["base"] as? Double)
            let context = part["lm"] as? Double ?? 0
            let score = try #require(part["score"] as? Double)
            #expect(abs(base + alpha * context - score) < 0.001)
        }
        let timing = try #require(swipe["timing"] as? [String: Any])
        #expect((timing["inference"] as? Double ?? 0) > 0)
        #expect(records.contains { $0["kind"] as? String == "kept" && $0["word"] as? String == inserted })
        #expect(collection.swipeCount == 1)
    }

    /// "hello" swiped through the key centres of a 430 × 230 keyboard, 10 samples a key.
    private static func helloSwipe() -> ([SwipeKey], [SwipePoint]) {
        let keyboard = KeyboardView(theme: .amber)
        keyboard.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        keyboard.layoutIfNeeded()
        let keys = keyboard.swipeKeys()
        let centers = "hello".compactMap { char in keys.first { $0.label == String(char) }?.center }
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
        return (keys, points)
    }

    @Test func nothingIsStoredInPrivateModeOrWhenOff() throws {
        let harness = try KeyboardHarness(text: "We said ")
        let collection = KeyboardViewController.swipeCollection
        collection.isEnabled = false
        #expect(!harness.controller.collectsSwipesHere)
        collection.isEnabled = true
        #expect(harness.controller.collectsSwipesHere)
        harness.controller.setPrivateMode(true)
        #expect(!harness.controller.collectsSwipesHere)
    }

    /// User report, 2026-11-19: swipes that left no trail and did nothing. Touches iOS
    /// cancelled are logged with their gesture recognizers' names (no positions or words), and
    /// so are touches whose end never arrived, which the keyboard now clears.
    @Test func oddTouchesAreLoggedWithoutContent() throws {
        let (collection, base) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        collection.isEnabled = true
        let keyboard = try KeyboardHarness(text: "")
        let saved = KeyboardViewController.swipeCollection
        KeyboardViewController.swipeCollection = collection
        defer { KeyboardViewController.swipeCollection = saved }
        let controller = keyboard.controller
        controller.keyboardView(controller.keyboardView, diagnostic: .cancelled(
            duration: 0.12, distance: 40, swiping: false, recognizers: ["UIPanGestureRecognizer:3"]
        ))
        controller.keyboardView(controller.keyboardView, diagnostic: .stale(age: 4))
        let rows = try lines(collection)
        #expect(rows.map { $0["kind"] as? String } == ["cancelled", "stale"])
        #expect(rows.allSatisfy { $0["type"] as? String == "touch" })
        #expect(rows[0]["recognizers"] as? [String] == ["UIPanGestureRecognizer:3"])
        #expect(Set(rows[0].keys) == ["type", "t", "kind", "duration", "distance", "swiping", "recognizers"])
        // Private mode: nothing.
        controller.setPrivateMode(true)
        controller.keyboardView(controller.keyboardView, diagnostic: .stale(age: 1))
        #expect(try lines(collection).count == 2)
    }

    /// A finger whose end never reached the keyboard no longer blocks the next swipe.
    @Test func aTouchThatNeverEndedIsClearedWhenTheNextLands() {
        let view = KeyboardView(theme: .light)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        final class Spy: KeyboardViewDelegate {
            var diagnostics: [TouchDiagnostic] = []
            func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
            func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
            func keyboardViewDeleteWord(_: KeyboardView) {}
            func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
            func keyboardView(_: KeyboardView, didSwipe _: SwipePath, candidates _: [String]) {}
            func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
                []
            }

            func keyboardView(_: KeyboardView, diagnostic: TouchDiagnostic) {
                diagnostics.append(diagnostic)
            }
        }
        let spy = Spy()
        view.delegate = spy
        let key = view.letterKey("w")
        let id = ObjectIdentifier(key)
        // Down, but the UITouch is gone without touchesEnded or touchesCancelled.
        view.activeTouches[id] = key
        key.isPressed = true
        view.touchRecords[id] = TouchRecord(
            touch: nil,
            origin: key.center,
            start: ProcessInfo.processInfo.systemUptime - 4
        )
        view.purgeEndedTouches()
        #expect(view.activeTouches.isEmpty && !key.isPressed, "the next finger starts a swipe again")
        #expect(view.touchRecords.isEmpty)
        if case let .stale(age)? = spy.diagnostics.first {
            #expect(age >= 4)
        } else {
            Issue.record("not reported")
        }
    }

    /// Where lift-to-text goes (item 19, 2026-11-19): five stages that add up to the whole.
    @Test func liftToTextIsBrokenDownByStage() throws {
        let now = ProcessInfo.processInfo.systemUptime
        var capture = KeyboardView.SwipeCapture(
            split: false, twoThumbs: false, touchSamples: 10, maxDeliveryGap: 0, longDeliveryGaps: 0,
            keys: [], width: 430, height: 230, liftTime: now - 0.030
        )
        capture.decodeStart = now - 0.028
        capture.decodeEnd = now - 0.020
        capture.onMain = now - 0.018
        let marks: [(name: String, time: TimeInterval)] = [("settings", now - 0.016), ("insertText", now - 0.010)]
        let stages = try #require(KeyboardViewController.liftStages(capture, textIn: now - 0.010, marks: marks))
        #expect(abs((stages["insert.settings"] ?? 0) - 2) < 0.5 && abs((stages["insert.insertText"] ?? 0) - 6) < 0.5)
        #expect(Set(stages.keys) == [
            "wait", "decode", "toMain", "insert", "after", "insert.settings", "insert.insertText",
        ])
        #expect(abs((stages["wait"] ?? 0) - 2) < 0.5 && abs((stages["decode"] ?? 0) - 8) < 0.5)
        #expect(abs((stages["toMain"] ?? 0) - 2) < 0.5 && abs((stages["insert"] ?? 0) - 8) < 0.5)
        #expect(["wait", "decode", "toMain", "insert", "after"].compactMap { stages[$0] }.reduce(0, +) >= 29)
        capture.decodeStart = 0
        #expect(KeyboardViewController.liftStages(capture, textIn: now) == nil, "decoded on the main thread")
    }
}
