@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// End-to-end integration tests for `SystemAccessibility` App-Group sync between the container
/// app and `KeyboardViewController` (verifying open-keyboard refresh, Reduce Motion trail/preview
/// suppression, Practice swiping Differentiate Without Color dashed borders, and Show Borders).
@MainActor
@Suite(.serialized)
struct SystemAccessibilitySyncTests {
    private final class StubDecoder: SwipeDecoder, @unchecked Sendable {
        private let lock = NSLock()
        private var previews = 0

        var previewCallCount: Int {
            lock.withLock { previews }
        }

        func decode(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            ["word", "work"]
        }

        func preview(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            lock.withLock { previews += 1 }
            return ["pre"]
        }
    }

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "sys-a11y-\(UUID().uuidString)")
    }

    private func keyCap(named letter: String, in view: KeyboardView) throws -> KeyCapView {
        try #require(view.keyViews.joined().first {
            if case let .character(char) = $0.spec.action {
                return char.lowercased() == letter.lowercased()
            }
            return false
        })
    }

    private func driveHorizontalSwipe(
        on view: KeyboardView,
        rowIndex: Int = 1,
        startTime: TimeInterval
    ) throws -> TimeInterval {
        let keys = Array(view.keyViews[rowIndex].prefix(5))
        let first = try #require(keys.first)
        let last = try #require(keys.last)
        let touchID = ObjectIdentifier(UIView())
        var sampleTime = startTime
        view.beginSwipeTracking(id: touchID, at: first.center, time: sampleTime, on: first)
        for step in 1 ... 8 {
            sampleTime += 0.03
            let fraction = CGFloat(step) / 8
            let point = CGPoint(
                x: first.center.x + (last.center.x - first.center.x) * fraction,
                y: first.center.y
            )
            _ = view.trackSwipe([(point, sampleTime)])
        }
        return sampleTime
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 500 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for asynchronous keyboard update")
    }

    @Test func systemAccessibilityFileRoundTripAndChangeDeduplication() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: SystemAccessibility.fileName)

        let initial = SystemAccessibility(
            reduceMotion: true,
            differentiateWithoutColor: true,
            buttonShapes: false,
            reduceTransparency: true,
            darkerSystemColors: false
        )
        #expect(SystemAccessibility.writeIfChanged(initial, to: url))
        #expect(SystemAccessibility.read(from: url) == initial)
        #expect(SystemAccessibility.modified(at: url) != nil)
        #expect(!SystemAccessibility.writeIfChanged(initial, to: url))

        var updated = initial
        updated.buttonShapes = true
        #expect(SystemAccessibility.writeIfChanged(updated, to: url))
        #expect(SystemAccessibility.read(from: url) == updated)
    }

    @Test func openKeyboardPicksUpReduceMotionFromAppGroupAndSuppressesTrailAndLivePreview() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a11yURL = dir.appending(path: SystemAccessibility.fileName)
        SystemAccessibility.writeIfChanged(SystemAccessibility(reduceMotion: true), to: a11yURL)

        let harness = try KeyboardHarness(text: "Try ")
        harness.environment.systemAccessibilityURL = a11yURL
        var settings = harness.environment.settings
        settings.liveSwipePreview = true
        harness.environment.settings = settings

        let view = harness.controller.keyboardView
        view.decodesInBackground = false
        let stub = StubDecoder()
        harness.controller.decoderEngine = nil
        view.swipeDecoder = stub
        harness.controller.reloadSettings()

        let endOne = try driveHorizontalSwipe(on: view, startTime: 10.0)
        try await Task.sleep(for: .milliseconds(30))
        #expect(view.reducesMotion)
        #expect(harness.controller.suggestionBar.reducesMotion)
        #expect(stub.previewCallCount == 0)
        #expect(view.trailView.segments(at: endOne).isEmpty)
        #expect(!harness.controller.suggestionBar.shownTitles.contains("pre"))

        if let tracking = view.swipeTracking {
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
        }
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.text == "Try word")
        #expect(harness.controller.suggestionBar.shownTitles.contains("word"))

        SystemAccessibility.writeIfChanged(SystemAccessibility(reduceMotion: false), to: a11yURL)
        harness.controller.settingsStatThrottle.reset()
        let endTwo = try driveHorizontalSwipe(on: view, startTime: 20.0)
        #expect(!view.reducesMotion)
        #expect(!view.trailView.segments(at: endTwo).isEmpty)
        try await waitUntil { harness.controller.suggestionBar.shownTitles.contains("pre") }
        #expect(stub.previewCallCount >= 1)
    }

    @Test func practiceSwipingKasrozRebuildDisplaysDashedBordersUnderDifferentiateWithoutColor() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a11yURL = dir.appending(path: SystemAccessibility.fileName)
        let hintURL = dir.appending(path: PracticeHint.fileName)
        let previousHintURL = PracticeHint.url
        PracticeHint.url = hintURL
        defer { PracticeHint.url = previousHintURL }

        SystemAccessibility.writeIfChanged(SystemAccessibility(differentiateWithoutColor: true), to: a11yURL)
        let harness = try KeyboardHarness()
        harness.environment.systemAccessibilityURL = a11yURL
        var settings = harness.environment.settings
        settings.letterLayout = .kasroz
        settings.uppercaseKeys = true
        harness.environment.settings = settings
        harness.environment.highContrastOverride = true
        harness.controller.reloadSettings()

        let view = harness.controller.keyboardView
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 240)
        view.layoutIfNeeded()

        PracticeHint.write(PracticeHint(keys: "kasr", start: "k"))
        harness.controller.checkPracticeHint()
        view.layoutIfNeeded()

        let keyK = try keyCap(named: "k", in: view)
        let keyA = try keyCap(named: "a", in: view)
        let keyS = try keyCap(named: "s", in: view)
        let keyR = try keyCap(named: "r", in: view)
        let keyO = try keyCap(named: "o", in: view)

        #expect(keyK.layer.borderWidth == 2.5)
        #expect(!keyK.showsPracticeDashBorder)
        for targetKey in [keyA, keyS, keyR] {
            #expect(targetKey.showsPracticeDashBorder)
            #expect(!targetKey.practiceDashPathBounds.isEmpty)
        }
        #expect(!keyO.showsPracticeDashBorder)
        #expect(keyO.layer.borderWidth == 1)

        view.setLayer(.numbers)
        view.setLayer(.letters)
        view.layoutIfNeeded()
        let rebuiltA = try keyCap(named: "a", in: view)
        #expect(rebuiltA.showsPracticeDashBorder)
        #expect(rebuiltA.labelText == "A")
    }

    @Test func openKeyboardPicksUpReduceTransparencyAndShowBordersOnNextTouch() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a11yURL = dir.appending(path: SystemAccessibility.fileName)
        SystemAccessibility.writeIfChanged(SystemAccessibility(), to: a11yURL)

        let harness = try KeyboardHarness()
        harness.environment.systemAccessibilityURL = a11yURL
        harness.controller.reloadSettings()
        #expect(harness.controller.theme.liquidGlass)
        #expect(!harness.controller.suggestionBar.showsButtonShapes)
        #expect(harness.controller.settingsButton.layer.borderWidth == 0)

        SystemAccessibility.writeIfChanged(
            SystemAccessibility(buttonShapes: true, reduceTransparency: true), to: a11yURL
        )
        harness.controller.settingsStatThrottle.reset()
        harness.controller.keyboardViewWillBeginInteraction(harness.controller.keyboardView)

        #expect(!harness.controller.theme.liquidGlass)
        #expect(!harness.controller.keyboardView.theme.liquidGlass)
        #expect(harness.controller.suggestionBar.showsButtonShapes)
        #expect(harness.controller.settingsButton.layer.borderWidth > 0)

        SystemAccessibility.writeIfChanged(
            SystemAccessibility(buttonShapes: false, reduceTransparency: false), to: a11yURL
        )
        harness.controller.settingsStatThrottle.reset()
        harness.controller.keyboardViewWillBeginInteraction(harness.controller.keyboardView)

        #expect(harness.controller.theme.liquidGlass)
        #expect(harness.controller.keyboardView.theme.liquidGlass)
        #expect(!harness.controller.suggestionBar.showsButtonShapes)
        #expect(harness.controller.settingsButton.layer.borderWidth == 0)
    }
}
