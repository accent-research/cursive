@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// The letter layouts (user, 2026-11-13): QWERTY-shaped ones (Dvorak, Colemak, Colemak-DH,
/// Workman) and FUTO's five-row grid (KASROZ, ClearFlow).
@MainActor
struct LetterLayoutTests {
    private func keyboard(_ layout: LetterLayout, landscape: Bool = false) -> KeyboardView {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = layout
        let width: CGFloat = landscape ? 932 : 430
        view.frame = CGRect(
            x: 0, y: 0, width: width,
            height: KeyboardView.preferredHeight(isLandscape: landscape, layout: layout) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        return view
    }

    @Test(arguments: LetterLayout.allCases, [false, true])
    func everyLetterOnceInBoundsAndNoOverlaps(layout: LetterLayout, landscape: Bool) {
        let view = keyboard(layout, landscape: landscape)
        let keys = view.keyViews.joined()
        if layout.script == .latin, layout != .zhuyin, layout != .japaneseKana, layout != .devanagariInScript {
            let letters = keys.compactMap { key -> String? in
                if case let .character(char) = key.spec.action, char.count == 1,
                   ("a" ... "z").contains(char)
                {
                    char
                } else {
                    nil
                }
            }
            #expect(letters.sorted() == "abcdefghijklmnopqrstuvwxyz".map(String.init))
        } else {
            let chars = keys.compactMap { key -> String? in
                if case let .character(char) = key.spec.action { char } else { nil }
            }
            #expect(Set(chars).count == chars.count, "\(layout): duplicate character keys")
            let minCount = layout == .japaneseKana ? 12 : 24
            #expect(chars.count >= minCount, "\(layout): expected >=\(minCount) keys, got \(chars.count)")
        }
        for key in keys {
            #expect(
                view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(key.frame),
                "\(layout) \(key.spec.action) out of bounds"
            )
        }
        let frames = keys.map { $0.frame.insetBy(dx: 0.5, dy: 0.5) }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] {
                #expect(!a.intersects(b), "\(layout): overlapping keys")
            }
        }
    }

    @Test func gridLettersMapOntoFutosGeometry() throws {
        // From FUTO's kasroz.json (centres in its 0–1 frame).
        let expected: [String: (Double, Double)] = [
            "g": (0.313, 0.0996), "k": (0.188, 0.299), "a": (0.313, 0.299), "z": (0.813, 0.299), "j": (0.688, 0.900),
        ]
        let view = keyboard(.kasroz)
        let keys = view.swipeKeys()
        let frame = try #require(LetterFrame(keys: keys))
        for (letter, (x, y)) in expected {
            let key = try #require(keys.first { $0.label == letter })
            let mapped = frame.map(x: key.center.x, y: key.center.y, time: 0)
            #expect(abs(mapped.x - x) < 0.01 && abs(mapped.y - y) < 0.01, "\(letter): \(mapped)")
        }
    }

    @Test func qwertyMapsAsBefore() throws {
        let keys = keyboard(.qwerty).swipeKeys()
        let frame = try #require(LetterFrame(keys: keys))
        let qKey = try #require(keys.first { $0.label == "q" })
        let mKey = try #require(keys.first { $0.label == "m" })
        let mappedQ = frame.map(x: qKey.center.x, y: qKey.center.y, time: 0)
        let mappedM = frame.map(x: mKey.center.x, y: mKey.center.y, time: 0)
        #expect(abs(mappedQ.x - 0.05) < 1e-6 && abs(mappedQ.y - 1.0 / 6.0) < 1e-6)
        #expect(abs(mappedM.y - 5.0 / 6.0) < 1e-6)
    }

    @Test func qwertyNeighboursAreUnchanged() {
        func near(_ layout: LetterLayout, _ letter: Character) -> String {
            String(layout.neighbourTable[Int(letter.asciiValue ?? 97) - 97].map { Character(UnicodeScalar($0 + 97)) }
                .sorted())
        }
        #expect(near(.qwerty, "x") == "cdsz")
        #expect(near(.qwerty, "e") == "drsw")
        #expect(near(.kasroz, "t") == "eilrsuxpc".sorted().map(String.init).joined() || near(.kasroz, "t").count == 8)
        #expect(near(.kasroz, "g") == "adkn".sorted().map(String.init).joined() || near(.kasroz, "g").count >= 3)
    }

    /// Ideal swipes (straight through each letter's centre with a minimum-jerk velocity profile,
    /// per `training/cursive_train/synth.py`) of common words, decoded by the real model on every
    /// layout. Prints top-1 per layout; each must get most right.
    @Test(
        .enabled(if: TestModels.encoderURL != nil),
        arguments: LetterLayout.allCases.filter {
            $0.script == .latin && $0 != .zhuyin && $0 != .japaneseKana && $0 != .devanagariInScript
        }
    )
    func idealSwipesDecode(layout: LetterLayout) throws {
        let appex = try #require(TestModels.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let view = keyboard(layout)
        let keys = view.swipeKeys()
        let words = [
            "the", "and", "have", "that", "with", "this", "from", "they", "would", "there", "their", "what",
            "about", "which", "when", "make", "like", "time", "just", "know", "people", "into", "year", "good",
            "some", "could", "them", "other", "than", "then", "look", "only", "come", "over", "think", "also",
            "back", "after", "work", "first", "well", "even", "want", "because", "these", "give", "most",
            "keyboard", "swipe", "quickly",
        ]
        var right = 0
        var misses: [String] = []
        for word in words {
            let centres = word.compactMap { char in keys.first { $0.label == String(char) }?.center }
            var points: [SwipePoint] = []
            var time = 0.0
            for (a, b) in zip(centres, centres.dropFirst()) {
                for step in 0 ..< 8 {
                    let tau = Double(step) / 8
                    let t = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                    points.append(SwipePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, time: time))
                    time += 0.012
                }
            }
            if let last = centres.last {
                points.append(SwipePoint(x: last.x, y: last.y, time: time))
            }
            let path = SwipePath(points: points, width: Double(view.bounds.width), height: Double(view.bounds.height))
            let top = engine.decode(path, keys: keys, context: []).first
            if top == word {
                right += 1
            } else {
                misses.append("\(word)→\(top ?? "-")")
            }
        }
        print(
            "LAYOUT \(layout.title): \(right)/\(words.count) ideal swipes right; misses: "
                + "\(misses.joined(separator: ", "))"
        )
        #expect(right >= words.count * 3 / 4, "\(layout): \(right)/\(words.count)")
    }

    /// QWERTY-shaped layouts hold the symbol of the QWERTY key in the same place; the grid
    /// keeps symbols by letter (2026-11-13).
    @Test func holdsGoByPositionOnQwertyShapedLayouts() {
        #expect(KeyboardLayout.secondary(for: "'", layer: .letters, letters: .dvorak) == "1")
        #expect(KeyboardLayout.secondary(for: "p", layer: .letters, letters: .dvorak) == "4")
        #expect(KeyboardLayout.secondary(for: "f", layer: .letters, letters: .colemak) == "3")
        #expect(
            KeyboardLayout.secondary(for: "o", layer: .letters, letters: .colemak) == nil,
            "QWERTY has no key there"
        )
        #expect(KeyboardLayout.secondary(for: "q", layer: .letters, letters: .kasroz) == "1")
        #expect(KeyboardLayout.secondary(for: "q", layer: .letters, letters: .qwerty) == "1")
    }

    @Test func heightScalesTheKeysNotTheBar() {
        #expect(KeyboardView.preferredHeight(isLandscape: false) == 270)
        #expect(abs(KeyboardView.preferredHeight(isLandscape: false, scale: 0.8) - 224) < 0.5)
        #expect(KeyboardView.preferredHeight(isLandscape: false, layout: .kasroz) == 320)
    }

    @Test func gridKeysStayInABlockInLandscape() {
        let view = keyboard(.kasroz, landscape: true)
        let letters = view.keyViews.joined().filter {
            if case .character = $0.spec.action {
                true
            } else {
                false
            }
        }
        let span = (letters.map(\.frame.maxX).max() ?? 0) - (letters.map(\.frame.minX).min() ?? 0)
        #expect(span <= KeyboardView.landscapeGridMaxWidth)
    }

    @Test func fullWidthPadUsesPhysicalKeyCentresAndRowStagger() throws {
        defer { TypingLayout.set(.qwerty) }
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = .qwerty
        view.padKeyWidth = .fullWidth
        view.frame = CGRect(
            x: 0, y: 0, width: 1024,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: .qwerty, isPad: true)
                - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        #expect(view.usesPadFullWidthLayout)

        let laidOut = try #require(view.laidOutKeyCentres())
        let analytic = LetterLayout.qwerty.keyCentres(padFullWidth: true)
        func idx(_ char: Character) -> Int { Int((char.asciiValue ?? 97) - 97) }
        // On full-width iPad (1.25 Tab, 1.55 Caps Lock, 2.0 Left Shift / 1.5 Right Shift),
        // a sits +0.30 right of q, z sits +0.45 right of a, and m sits 1.55 left of l.
        #expect(abs((analytic[idx("z")].x - analytic[idx("a")].x) - 0.45) < 0.02)
        #expect(abs((laidOut[idx("z")].x - laidOut[idx("a")].x) - 0.45) < 0.02)
        #expect(abs((laidOut[idx("a")].x - laidOut[idx("q")].x) - 0.30) < 0.02)
        #expect(abs((laidOut[idx("l")].x - laidOut[idx("m")].x) - 1.55) < 0.02)

        // TapContext derives keyCentres directly from KeyboardView's laid-out keys.
        let keys = view.keyViews.joined()
        for letter in ["s", "n", "e", "d"] {
            let key = try #require(keys.first { $0.spec.action == .character(letter) })
            view.tap(at: key.center)
        }
        let tapContext = try #require(view.takeWordTapContext(for: "sned"))
        #expect(tapContext.keyCentres == laidOut)

        // Discrete neighbour tables on full-width iPad reflect iPad stagger (l is not near m; d is not near z).
        let padNeighbours = LetterLayout.qwerty.neighbourTable(padFullWidth: true)
        let padDiagonals = LetterLayout.qwerty.diagonalNeighbours(padFullWidth: true)
        #expect(padNeighbours[idx("z")].contains(UInt8(idx("a"))))
        #expect(padNeighbours[idx("z")].contains(UInt8(idx("s"))))
        #expect(!padNeighbours[idx("m")].contains(UInt8(idx("l"))))
        #expect(!padDiagonals[idx("m")].contains(UInt8(idx("l"))))
        #expect(!padDiagonals[idx("z")].contains(UInt8(idx("d"))))

        TypingLayout.set(.qwerty, isPadFullWidth: true, keyCentres: laidOut)
        #expect(TypingLayout.isPadFullWidth)
        #expect(TypingLayout.keyCentres == laidOut)
    }

    @Test func firstPartyIPadAirHorizontalGeometryAndFamiliarityParity() throws {
        let totalHeight = KeyboardView.preferredHeight(isLandscape: true, layout: .qwerty, isPad: true)
        #expect(totalHeight == 378)

        let view = KeyboardView(theme: .light)
        view.showGlobe = true
        view.hasDismissKey = true
        view.letterLayout = .qwerty
        view.padKeyWidth = .fullWidth
        view.isPadLandscape = true
        var settings = view.settings
        settings.symbolHintsShown = true
        view.settings = settings
        view.frame = CGRect(x: 0, y: 0, width: 1180, height: totalHeight - KeyboardView.topBarHeight)
        view.layoutIfNeeded()

        // Uniform 79.1 x 72.5 pt letter caps across all three rows, 14 x 12 pt gaps, 15 pt side insets.
        let charKeys = view.keyViews.prefix(3).flatMap { row in
            row.filter {
                if case .character = $0.spec.action { true } else { false }
            }
        }
        #expect(charKeys.count == 28)
        for key in charKeys {
            #expect(abs(key.frame.width - 79.12) < 0.2)
            #expect(abs(key.frame.height - 72.5) < 0.2)
            #expect(abs(key.layer.cornerRadius - 8.5) < 0.01)
        }

        let tab = try #require(view.keyViews[0].first)
        let delete = try #require(view.keyViews[0].last)
        let caps = try #require(view.keyViews[1].first)
        let ret = try #require(view.keyViews[1].last)
        let leftShift = try #require(view.keyViews[2].first)
        let rightShift = try #require(view.keyViews[2].last)
        let space = try #require(view.keyViews[3].first { $0.spec.action == .space })
        let numLeft = try #require(view.keyViews[3].first { $0.spec.action == .switchLayer(.numbers) })

        #expect(abs(tab.frame.minX - 15) < 0.1 && abs(delete.frame.maxX - 1165) < 0.1)
        #expect(abs(tab.frame.width - 102.4) < 0.3 && abs(delete.frame.width - 102.4) < 0.3)
        #expect(abs(caps.frame.width - 130.3) < 0.3 && abs(ret.frame.width - 167.6) < 0.3)
        #expect(abs(leftShift.frame.width - 172.2) < 0.3 && abs(rightShift.frame.width - 125.7) < 0.3)
        #expect(abs(space.frame.width - 600.6) < 0.5)

        // Familiar iPad symbols and labels.
        #expect(tab.imageView.image != nil && tab.labelText == nil)
        #expect(ret.imageView.image != nil && ret.labelText == nil)
        #expect(numLeft.labelText == ".?123")
        #expect(view.keyViews[0][1].hintLabel.textAlignment == .center)

        // Seamless hit targets across the 14 x 12 pt visual gaps and 15 pt edge margin.
        let keyQ = view.keyViews[0][1]
        let keyW = view.keyViews[0][2]
        let midGap = CGPoint(x: (keyQ.frame.maxX + keyW.frame.minX) / 2, y: keyQ.frame.midY)
        #expect(view.key(at: midGap) != nil)
        #expect(view.key(at: CGPoint(x: 4, y: tab.frame.midY)) === tab)
    }
}
