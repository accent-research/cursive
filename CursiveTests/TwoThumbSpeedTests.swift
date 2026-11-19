@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Fast two-thumb words (user, 2026-11-17: "will the lockout limit the speed of an adept
/// user?"). A 0.15 s lock-out on the lead held back thumbs moving faster than about
/// 1400 pt/s: "they" read "the", "pens" "pen", "broth" "brought", letters dropped or out of
/// order. Each word must cross between the halves exactly as often as its letters do.
@MainActor
struct TwoThumbSpeedTests {
    final class Recorder: KeyboardViewDelegate {
        var swipes: [SwipePath] = []
        var candidates: [[String]] = []
        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
            swipes.append(path)
            self.candidates.append(candidates)
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }
    }

    private let leftFinger = NSObject()
    private let rightFinger = NSObject()

    @Test(
        .enabled(if: TestModels.encoderURL != nil),
        arguments: ["they", "pens", "broth", "cold", "coldhands"], [700, 1400, 2400] as [CGFloat]
    )
    func fastWordsKeepEveryJump(word: String, speed: CGFloat) throws {
        let appex = try #require(TestModels.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.padKeyWidth = .split
        view.frame = CGRect(x: 0, y: 0, width: 1080, height: 230)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        var settings = KeyboardSettings.defaults
        settings.liveSwipePreview = false
        view.settings = settings
        view.swipeDecoder = try #require(TestModels.engine(lexicon: lexicon))
        let sides = word.map { letter in
            let key = view.keyViews.joined().first { $0.spec.action == .character(String(letter)) }
            return (key?.center.x ?? 0) < view.bounds.midX
        }
        let expected = zip(sides, sides.dropFirst()).filter { $0 != $1 }.count
        var driver = TwoThumbDriver(
            view: view, fingers: (ObjectIdentifier(leftFinger), ObjectIdentifier(rightFinger)), seed: 1
        )
        driver.jitter = 3
        driver.speed = speed
        driver.dwell = 0
        driver.swipe(word)
        let path = try #require(recorder.swipes.first)
        let mid = try #require(view.splitShift).mid
        let pathSides = path.points.map { $0.x * view.bounds.width >= mid }
        #expect(zip(pathSides, pathSides.dropFirst()).filter { $0 != $1 }.count == expected)
        // The reading is the model's: "coldhands" isn't one word in the dictionary, "cold" at
        // speed also reads "child", "pens" swiped slowly "peons". Lock-out on, the others
        // fell out of the top 3 from 1400 pt/s.
        if ["they", "broth"].contains(word) || (word == "pens" && speed > 700) {
            let words = try #require(recorder.candidates.first)
            #expect(words.prefix(3).contains(word), "\(words.prefix(3))")
        }
    }
}
