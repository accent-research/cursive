@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Coverage for Roadmap §6.1a (full-hold backspace undo and drag-off abort) and §6.1b
/// (fast drag-off backspace swipe reinterpretation with trimmed letter-grid entry).
private final class FixedTouch: UITouch {
    var point: CGPoint
    var customPhase: UITouch.Phase = .began
    var customTimestamp: TimeInterval

    init(at point: CGPoint, time: TimeInterval = 0) {
        self.point = point
        customTimestamp = time
        super.init()
    }

    override func location(in _: UIView?) -> CGPoint { point }
    override var phase: UITouch.Phase { customPhase }
    override var timestamp: TimeInterval { customTimestamp }
}

private final class RecordingDecoder: SwipeDecoder, @unchecked Sendable {
    let candidates: [String]
    var paths: [SwipePath] = []

    init(candidates: [String]) { self.candidates = candidates }

    func decode(_ path: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
        paths.append(path)
        return candidates
    }
}

@MainActor
@Suite(.serialized)
struct BackspaceHoldUndoTests {

    private func makeHarness(
        text: String = "", configure: ((inout KeyboardSettings) -> Void)? = nil
    ) throws -> (KeyboardHarness, KeyCapView) {
        var settings = KeyboardHarness.testSettings
        configure?(&settings)
        let harness = try KeyboardHarness(text: text, settings: settings)
        let view = harness.controller.keyboardView
        view.decodesInBackground = false
        view.padKeyWidth = nil
        view.frame = CGRect(
            x: 0, y: 0, width: 393,
            height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let backspace = try #require(view.keyViews.joined().first { $0.spec.action == .backspace })
        return (harness, backspace)
    }

    private func beginTouch(_ view: KeyboardView, on key: KeyCapView, time: TimeInterval = 0) -> FixedTouch {
        let touch = FixedTouch(at: key.center, time: time)
        view.touchesBegan([touch], with: nil)
        return touch
    }

    private func moveTouch(
        _ touch: FixedTouch, in view: KeyboardView, to point: CGPoint, time: TimeInterval = 0
    ) {
        touch.point = point
        touch.customPhase = .moved
        touch.customTimestamp = time
        view.touchesMoved([touch], with: nil)
    }

    private func endTouch(_ touch: FixedTouch, in view: KeyboardView, time: TimeInterval = 0) {
        touch.customPhase = .ended
        touch.customTimestamp = time
        view.touchesEnded([touch], with: nil)
    }

    private func glideThrough(
        _ view: KeyboardView, from startKey: KeyCapView, letters: [String], stepPoints: Int = 8
    ) {
        let touch = beginTouch(view, on: startKey, time: 0)
        var time = 0.0
        let centres = letters.map { view.letterKey($0).center }
        if let first = centres.first {
            for step in 1 ... stepPoints {
                let tau = Double(step) / Double(stepPoints)
                let t = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                time += 0.012
                moveTouch(
                    touch, in: view,
                    to: CGPoint(
                        x: startKey.center.x + (first.x - startKey.center.x) * t,
                        y: startKey.center.y + (first.y - startKey.center.y) * t
                    ),
                    time: time
                )
            }
        }
        for (lhs, rhs) in zip(centres, centres.dropFirst()) {
            for step in 1 ... stepPoints {
                let tau = Double(step) / Double(stepPoints)
                let t = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                time += 0.012
                moveTouch(
                    touch, in: view,
                    to: CGPoint(x: lhs.x + (rhs.x - lhs.x) * t, y: lhs.y + (rhs.y - lhs.y) * t),
                    time: time
                )
            }
        }
        endTouch(touch, in: view, time: time + 0.012)
    }

    @Test func singleTapBackspaceDoesNotShowUndoChip() throws {
        let (keyboard, backspace) = try makeHarness(text: "hello")
        defer { keyboard.close() }
        let view = keyboard.controller.keyboardView
        let touch = beginTouch(view, on: backspace)
        endTouch(touch, in: view)

        #expect(keyboard.text == "hell")
        #expect(keyboard.controller.pendingWordDeleteUndo == nil)
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains { $0?.hasPrefix("Undo") == true })
    }

    @Test func characterOnlyHoldRestoresBackToInitialTouchDown() throws {
        let (keyboard, backspace) = try makeHarness(text: "alpha beta") { settings in
            settings.wordDeleteEnabled = false
        }
        defer { keyboard.close() }
        let view = keyboard.controller.keyboardView
        let touch = beginTouch(view, on: backspace)
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        #expect(keyboard.text == "alpha ")

        endTouch(touch, in: view)
        #expect(keyboard.controller.suggestionBar.shownTitles[1] == "Undo “beta”")
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "alpha beta")
    }

    @Test func mixedCharacterAndWordHoldRestoresEntireSpan() throws {
        let (keyboard, backspace) = try makeHarness(text: "one two three")
        defer { keyboard.close() }
        let view = keyboard.controller.keyboardView
        let touch = beginTouch(view, on: backspace)
        // Two character repeat ticks delete "r" and "e" (after touch-down deleted "e").
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        #expect(keyboard.text == "one two th")

        // Advance past keyRepeatDelay + wordDeleteDelay so subsequent ticks delete whole words.
        view.repeatNextTick = view.repeatStart + view.settings.keyRepeatDelay + view.settings.wordDeleteDelay + 0.05
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        #expect(keyboard.text == "one ")

        endTouch(touch, in: view)
        #expect(keyboard.controller.suggestionBar.shownTitles[1] == "Undo “two three”")
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "one two three")
    }

    @Test func holdAfterSwipeOrSelectionRestoresInitialText() throws {
        let (swiped, swipeBackspace) = try makeHarness(text: "hi ")
        defer { swiped.close() }
        swiped.swipe("hello")
        #expect(swiped.text == "hi hello")
        let sView = swiped.controller.keyboardView
        let sTouch = beginTouch(sView, on: swipeBackspace)
        sView.fireNextRepeatTick()
        sView.fireNextRepeatTick()
        #expect(swiped.text == "h")
        endTouch(sTouch, in: sView)
        #expect(swiped.controller.suggestionBar.shownTitles[1] == "Undo “i hello”")
        #expect(swiped.controller.suggestionBar.tapAction(at: 1))
        #expect(swiped.text == "hi hello")

        let (selected, selBackspace) = try makeHarness(text: "one target end")
        defer { selected.close() }
        try selected.select("target")
        let selView = selected.controller.keyboardView
        let selTouch = beginTouch(selView, on: selBackspace)
        selView.fireNextRepeatTick()
        #expect(selected.text == "one end")
        endTouch(selTouch, in: selView)
        #expect(selected.controller.suggestionBar.tapAction(at: 1))
        #expect(selected.text == "one target end")
    }

    @Test func holdUnderOneStepProxyLagRestoresExactText() throws {
        let (keyboard, backspace) = try makeHarness(text: "first second third")
        defer { keyboard.close() }
        keyboard.field.lagSteps = 1
        let view = keyboard.controller.keyboardView
        let touch = beginTouch(view, on: backspace)
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        #expect(keyboard.text == "first second th")

        view.repeatNextTick = view.repeatStart + view.settings.keyRepeatDelay + view.settings.wordDeleteDelay + 0.05
        view.fireNextRepeatTick()
        view.fireNextRepeatTick()
        #expect(keyboard.text == "first ")

        endTouch(touch, in: view)
        #expect(keyboard.controller.pendingWordDeleteUndo == "second third")
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "first second third")
    }

    @Test func dragOffCancelsRepeatShowsUndoAndDoesNotTypeLetter() throws {
        let (keyboard, backspace) = try makeHarness(text: "hello world")
        defer { keyboard.close() }
        let view = keyboard.controller.keyboardView
        let keyL = view.letterKey("l")
        let touch = beginTouch(view, on: backspace)

        // Small wobble inside `⌫` keeps repeat active.
        moveTouch(touch, in: view, to: CGPoint(x: backspace.center.x + 3, y: backspace.center.y - 3))
        #expect(view.repeatTimer != nil)
        #expect(backspace.isPressed)

        // Dragging onto `l` (past default `tapDriftThreshold`) aborts repeat and offers Undo.
        moveTouch(touch, in: view, to: keyL.center)
        #expect(view.repeatTimer == nil)
        #expect(!backspace.isPressed)
        #expect(keyboard.controller.pendingWordDeleteUndo == "d")
        #expect(keyboard.controller.suggestionBar.shownTitles[1] == "Undo “d”")

        // Lifting over `l` must not insert "l".
        endTouch(touch, in: view)
        #expect(keyboard.text == "hello worl")

        // Raised `tapDriftThreshold` keeps a modest drag-off within tolerance from aborting.
        let (tolerant, tolBackspace) = try makeHarness(text: "hello world") { settings in
            settings.tapDriftThreshold = 1.8
        }
        defer { tolerant.close() }
        let tView = tolerant.controller.keyboardView
        let shortest = min(tolBackspace.bounds.width, tolBackspace.bounds.height)
        let tTouch = beginTouch(tView, on: tolBackspace)
        let modestPoint = CGPoint(x: tolBackspace.center.x - shortest * 1.2, y: tolBackspace.center.y)
        moveTouch(tTouch, in: tView, to: modestPoint)
        #expect(tView.repeatTimer != nil)
        let farPoint = CGPoint(x: tolBackspace.center.x - shortest * 2.2, y: tolBackspace.center.y)
        moveTouch(tTouch, in: tView, to: farPoint)
        #expect(tView.repeatTimer == nil)
        endTouch(tTouch, in: tView)
    }

    @Test func privateModeSuppressesAndWipesHoldUndoChip() throws {
        let (priv, pBackspace) = try makeHarness(text: "secret words")
        defer { priv.close() }
        priv.controller.setPrivateMode(true)
        let pView = priv.controller.keyboardView
        let pTouch = beginTouch(pView, on: pBackspace)
        pView.fireNextRepeatTick()
        endTouch(pTouch, in: pView)
        #expect(priv.controller.pendingWordDeleteUndo == nil)
        #expect(priv.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })

        let (live, lBackspace) = try makeHarness(text: "alpha beta")
        defer { live.close() }
        let lView = live.controller.keyboardView
        let lTouch = beginTouch(lView, on: lBackspace)
        lView.fireNextRepeatTick()
        endTouch(lTouch, in: lView)
        #expect(live.controller.pendingWordDeleteUndo == "ta")
        live.controller.setPrivateMode(true)
        #expect(live.controller.pendingWordDeleteUndo == nil)
        #expect(live.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })
    }
}

extension BackspaceHoldUndoTests {
    private func dragLetters(_ touch: FixedTouch, in view: KeyboardView, letters: [String]) {
        for (idx, letter) in letters.enumerated() {
            moveTouch(touch, in: view, to: view.letterKey(letter).center, time: Double(idx + 1) * 0.03)
        }
        endTouch(touch, in: view, time: Double(letters.count + 1) * 0.03)
    }

    @Test func dragOffOntoLettersAndSwipeRestoresDeletionAndTrimsBackspaceEntry() throws {
        let (keyboard, backspace) = try makeHarness(text: "hello")
        defer { keyboard.close() }
        let view = keyboard.controller.keyboardView
        let decoder = RecordingDecoder(candidates: ["like"])
        view.swipeDecoder = decoder

        let touch = beginTouch(view, on: backspace, time: 0)
        #expect(keyboard.text == "hell")
        dragLetters(touch, in: view, letters: ["l", "i", "k", "e"])

        #expect(keyboard.text == "hello like")
        #expect(keyboard.controller.pendingWordDeleteUndo == nil)
        let first = try #require(decoder.paths.first?.points.first)
        let keyL = view.letterKey("l")
        let normalizedL = CGPoint(x: keyL.center.x / view.bounds.width, y: keyL.center.y / view.bounds.height)
        #expect(abs(first.x - normalizedL.x) < 0.05 && abs(first.y - normalizedL.y) < 0.05)
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func dragOffSwipeReinterpretationWorksWithRealEncoderOnMissedLAndM() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon))

        let (missedL, bsL) = try makeHarness(text: "hello")
        defer { missedL.close() }
        missedL.controller.decoderEngine = engine
        missedL.controller.keyboardView.swipeDecoder = engine
        glideThrough(missedL.controller.keyboardView, from: bsL, letters: ["l", "i", "k", "e"])
        #expect(missedL.text == "hello like")

        let (missedM, bsM) = try makeHarness(text: "")
        defer { missedM.close() }
        missedM.field.autocapitalizationType = .sentences
        missedM.controller.decoderEngine = engine
        missedM.controller.keyboardView.swipeDecoder = engine
        glideThrough(missedM.controller.keyboardView, from: bsM, letters: ["m", "a", "k", "e"])
        #expect(missedM.text == "Make")

        let (missedP, _) = try makeHarness(text: "hello")
        defer { missedP.close() }
        let padView = missedP.controller.keyboardView
        padView.padKeyWidth = .fullWidth
        let padHeight = KeyboardView.preferredHeight(isLandscape: false, layout: .qwerty, isPad: true)
            - KeyboardView.topBarHeight
        padView.frame = CGRect(x: 0, y: 0, width: 1024, height: padHeight)
        padView.layoutIfNeeded()
        let bsP = try #require(padView.keyViews.joined().first { $0.spec.action == .backspace })
        missedP.controller.decoderEngine = engine
        padView.swipeDecoder = engine
        glideThrough(padView, from: bsP, letters: ["p", "e", "o", "p", "l", "e"])
        #expect(missedP.text == "hello people")
    }

    @Test func dragOffSwipeReinterpretationRestoresDeletedSwipeAndHandlesProxyLag() throws {
        let (keyboard, backspace) = try makeHarness(text: "hi ")
        defer { keyboard.close() }
        keyboard.swipe("hello")
        #expect(keyboard.text == "hi hello")
        keyboard.field.lagSteps = 1
        let view = keyboard.controller.keyboardView
        view.swipeDecoder = RecordingDecoder(candidates: ["like"])

        let touch = beginTouch(view, on: backspace, time: 0)
        #expect(keyboard.text == "hi ")
        dragLetters(touch, in: view, letters: ["l", "i", "k", "e"])
        #expect(keyboard.text == "hi hello like")
    }

    @Test func dragOffDoesNotReinterpretAfterRepeatOrWindowOrPrivateModeOrNumbers() throws {
        let (repeated, rBS) = try makeHarness(text: "hello")
        defer { repeated.close() }
        let rDec = RecordingDecoder(candidates: ["like"])
        let rView = repeated.controller.keyboardView
        rView.swipeDecoder = rDec
        let rTouch = beginTouch(rView, on: rBS, time: 0)
        rView.fireNextRepeatTick()
        dragLetters(rTouch, in: rView, letters: ["l", "i", "k", "e"])
        #expect(rDec.paths.isEmpty && repeated.text == "hel")

        let (late, lBS) = try makeHarness(text: "hello")
        defer { late.close() }
        let lDec = RecordingDecoder(candidates: ["like"])
        let lView = late.controller.keyboardView
        lView.swipeDecoder = lDec
        let lTouch = beginTouch(lView, on: lBS, time: 0)
        lView.backspaceHold?.startUptime -= 0.35
        dragLetters(lTouch, in: lView, letters: ["l", "i", "k", "e"])
        #expect(lDec.paths.isEmpty && late.controller.pendingWordDeleteUndo == "o")

        let (priv, pBS) = try makeHarness(text: "hello")
        defer { priv.close() }
        priv.controller.setPrivateMode(true)
        let pDec = RecordingDecoder(candidates: ["like"])
        priv.controller.keyboardView.swipeDecoder = pDec
        glideThrough(priv.controller.keyboardView, from: pBS, letters: ["l", "i", "k", "e"], stepPoints: 2)
        #expect(pDec.paths.isEmpty)

        let (nums, nBS) = try makeHarness(text: "123")
        defer { nums.close() }
        let nDec = RecordingDecoder(candidates: ["like"])
        let nView = nums.controller.keyboardView
        nView.swipeDecoder = nDec
        nView.setLayer(.numbers)
        let numKeys = nView.keyViews.joined().filter { if case .character = $0.spec.action { true } else { false } }
        let touch = beginTouch(nView, on: nBS, time: 0)
        for (idx, key) in numKeys.suffix(3).enumerated() {
            moveTouch(touch, in: nView, to: key.center, time: Double(idx + 1) * 0.03)
        }
        endTouch(touch, in: nView, time: 0.15)
        #expect(nDec.paths.isEmpty)
    }
}
