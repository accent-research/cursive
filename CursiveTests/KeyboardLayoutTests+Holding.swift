@testable import CursiveKeyboardKit
import Testing
import UIKit

extension KeyboardLayoutTests {
    // MARK: - Holding a key (user, 2026-11-12: a held "l" rolled into "ł" too easily)

    func hold(_ char: String, on view: KeyboardView) throws -> KeyCapView {
        let key = try #require(view.keyViews.joined().first { $0.spec.action == .character(char) })
        view.showPopup(for: key, character: char, touch: ObjectIdentifier(view), fingerX: key.frame.midX)
        return key
    }

    @Test func lettingGoOnTheHeldKeyTypesItsSymbolEvenAfterARoll() throws {
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try hold("l", on: view)
        #expect(key.heldText == "@", "the key shows what letting go types")
        let rolled = CGPoint(x: key.frame.maxX - 2, y: key.frame.minY + 3)
        #expect(view.releaseHeld(at: rolled) == "@")
        view.dismissPopup()
        #expect(key.heldText == nil)
    }

    @Test func anAccentIsChosenOnlyInsideThePopup() throws {
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try hold("l", on: view)
        let popup = try #require(view.popup)
        #expect(popup.selectedVariant == nil, "nothing chosen until the finger moves up")
        #expect(popup.variants == ["@", "ł", "ľ", "ĺ"], "the symbol letting go types, then the accents")
        // "l" is near the right edge, so its pop-up runs right to left: "ł" is one cell left.
        #expect(popup.isRightToLeft)
        let accentCell = CGPoint(x: popup.frame.maxX - 4 - key.bounds.width * 1.5, y: popup.frame.midY)
        #expect(view.releaseHeld(at: accentCell) == "ł")
        view.dismissPopup()
        _ = try hold("l", on: view)
        let between = CGPoint(x: key.frame.midX, y: key.frame.minY - 2)
        #expect(view.releaseHeld(at: between) == "@", "the gap above the key still counts as the key")
        view.dismissPopup()
    }

    @Test func lettingGoElsewhereTypesNothing() throws {
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try hold("m", on: view)
        #expect(view.popup?.variants == ["'"], "m has no accents: just its symbol, shown above the finger")
        #expect(view.releaseHeld(at: CGPoint(x: key.frame.midX, y: key.frame.maxY + 30)) == nil)
        view.dismissPopup()
        let lKey = try hold("e", on: view)
        #expect(view.releaseHeld(at: CGPoint(x: lKey.frame.maxX + 60, y: lKey.frame.midY)) == nil)
        view.dismissPopup()
    }

    /// User, 2026-11-19: with #+= only on holds (2026-11-13), muscle memory from the system
    /// keyboard broke. 123 → #+= is back where the system keyboard has it, every #+= symbol
    /// one tap away. The emoji key sits where Apple's does on every layer (after 123 or ABC
    /// and the globe); holding it opens math.
    @Test(arguments: Size.allCases)
    func symbolsAreOneTapAwayLikeTheSystemKeyboard(size: Size) throws {
        let numbers = makeKeyboard(size, layer: .numbers)
        let symbolsKey = try #require(numbers.keyViews[2].first)
        #expect(symbolsKey.spec.action == .switchLayer(.symbols))
        let symbols = KeyboardLayout.rows(for: .symbols, showGlobe: false)
        #expect(symbols[0].map(\.action) == KeySpec.chars("[]{}#%^*+=").map(\.action))
        #expect(symbols[1].map(\.action) == KeySpec.chars("_\\|~<>€£¥•").map(\.action))
        let thirdRow: [KeyAction] = [.switchLayer(.numbers)] + KeySpec.chars(".,?!'").map(\.action) + [.backspace]
        #expect(symbols[2].map(\.action) == thirdRow)
        for layer in Self.layers {
            for globe in [true, false] {
                let bottom = makeKeyboard(size, layer: layer, globe: globe).keyViews.last?.map(\.spec.action) ?? []
                let layerKey: KeyAction = .switchLayer(layer == .letters ? .numbers : .letters)
                let want: [KeyAction] = [layerKey] + (globe ? [.nextKeyboard] : []) + [.emoji, .space, .returnKey]
                #expect(bottom == want, "\(layer), globe \(globe)")
            }
        }
        #expect(!Self.layers.contains { layer in
            makeKeyboard(size, layer: layer).keyViews.joined().contains { $0.spec.action == .switchLayer(.math) }
        }, "math has no key of its own: hold the emoji key")
        // #+= keys hold their related character, as before 2026-11-13.
        #expect(KeyboardLayout.popupCharacters(for: "%", layer: .symbols) == ["‰"])
    }

    /// The iPad's bottom row leads with the globe, `.?123`, and emoji keys, like Apple's.
    @Test func padBottomRowHasTheEmojiKey() {
        for layer in Self.layers {
            let layerKey: KeyAction = .switchLayer(layer == .letters ? .numbers : .letters)
            let bottom = KeyboardLayout.rows(for: layer, showGlobe: true, pad: true, dismissKey: true).last ?? []
            #expect(bottom.prefix(3).map(\.action) == [.nextKeyboard, layerKey, .emoji], "\(layer)")
            #expect(abs(bottom.reduce(0) { $0 + $1.width } - KeyboardLayout.padRowUnits) < 0.01)

            let noGlobe = KeyboardLayout.rows(for: layer, showGlobe: false, pad: true, dismissKey: true).last ?? []
            #expect(noGlobe.prefix(2).map(\.action) == [layerKey, .emoji], "\(layer) no globe")
            #expect(abs(noGlobe.reduce(0) { $0 + $1.width } - KeyboardLayout.padRowUnits) < 0.01)
        }
    }

    /// Holding the emoji key opens math (user, 2026-11-19); on math, it goes back to 123.
    /// Its hint says so, with symbol hints on.
    @Test func holdingTheEmojiKeyOpensMath() throws {
        let harness = try KeyboardHarness(text: "")
        let view = harness.controller.keyboardView
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        func hold() throws {
            let key = try #require(view.keyViews.joined().first { $0.spec.action == .emoji })
            let id = ObjectIdentifier(key)
            view.activeTouches[id] = key
            view.startHold(touch: id, at: key.center)
            view.holdFired()
            #expect(view.activeTouches[id] == nil, "letting go types nothing")
        }
        try hold()
        #expect(view.currentLayer == .math)
        #expect(harness.controller.emojiPicker?.isHidden != false, "the picker didn't open")
        try hold()
        #expect(view.currentLayer == .numbers)
        var settings = view.settings
        settings.symbolHintsShown = true
        view.settings = settings
        view.setLayer(.letters)
        let key = try #require(view.keyViews.joined().first { $0.spec.action == .emoji })
        #expect(key.hint == "π∫")
        #expect(harness.text.isEmpty)
    }

    @Test func numberKeysHoldTheSymbolsLayer() throws {
        // User, 2026-11-12: the #+= symbols as alternates on the 123 keys, by position (kept
        // alongside the #+= layer since 2026-11-19).
        let formerSymbols = Array("[]{}#%^*+=_\\|~<>€£¥•").map(String.init)
        let numberKeys = KeyboardLayout.rows(for: .numbers, showGlobe: true).joined().compactMap { spec in
            if case let .character(char) = spec.action {
                char
            } else {
                nil
            }
        }
        let offered = Set(numberKeys.flatMap { KeyboardLayout.popupCharacters(for: $0, layer: .numbers) ?? [] })
        #expect(
            formerSymbols.allSatisfy(offered.contains),
            "missing: \(formerSymbols.filter { !offered.contains($0) })"
        )
        let related = ["⟨", "⟩", "«", "»", "№", "‰", "°", "×", "±", "≠", "÷", "≈", "≤", "≥", "·"]
        #expect(related.allSatisfy(offered.contains), "missing: \(related.filter { !offered.contains($0) })")
        let view = makeKeyboard(.maxPortrait, layer: .numbers)
        let key = try hold("-", on: view)
        #expect(key.heldText == "_")
        #expect(view.releaseHeld(at: CGPoint(x: key.frame.midX, y: key.frame.midY)) == "_")
        view.dismissPopup()
        _ = try hold("-", on: view)
        let popup = try #require(view.popup)
        let dashCell = CGPoint(x: popup.frame.minX + 4 + key.bounds.width * 1.5, y: popup.frame.midY)
        #expect(view.releaseHeld(at: dashCell) == "–")
        view.dismissPopup()
    }

    @Test func numberKeysOfferTheirSymbolsRelatedCharacterNext() {
        // Holding 6 offers % (letting go), then ‰ further along the pop-up.
        #expect(KeyboardLayout.popupCharacters(for: "6", layer: .numbers) == ["%", "‰"])
        #expect(KeyboardLayout.popupCharacters(for: "$", layer: .numbers) == ["€", "£", "¥", "¢", "₩", "₺", "₫"])
    }

    @Test func sectionSignIsOfferedAcrossAllThreeKeyboards() {
        #expect(KeyboardLayout.popupCharacters(for: "s", layer: .letters)?.contains("§") == true)
        #expect(KeyboardLayout.popupCharacters(for: "&", layer: .numbers)?.contains("§") == true)
        #expect(KeyboardLayout.popupCharacters(for: "5", layer: .numbers)?.contains("§") == true)
        #expect(KeyboardLayout.popupCharacters(for: "#", layer: .symbols)?.contains("§") == true)
    }

    /// Near the right edge the pop-up runs right to left from above the key, so its first
    /// cells are next to the finger (user, 2026-11-13: holding " was unusable).
    @Test func rightEdgePopupsStartOverTheKey() throws {
        let view = makeKeyboard(.maxPortrait, layer: .numbers)
        let key = try hold("\"", on: view)
        let popup = try #require(view.popup)
        #expect(popup.isRightToLeft)
        #expect(abs(popup.frame.maxX - (key.frame.maxX + 4)) <= 4, "should end over the key")
        // Up from the key: the first cell (the symbol), then one cell left the next.
        let above = popup.frame.midY
        view.updateHeld(at: CGPoint(x: key.frame.midX, y: above))
        #expect(popup.selectedVariant == popup.variants[0])
        view.updateHeld(at: CGPoint(x: key.frame.midX - key.bounds.width, y: above))
        #expect(popup.selectedVariant == popup.variants[1])
        view.dismissPopup()
        // A key on the left still runs left to right.
        let one = try hold("1", on: view)
        #expect(view.popup?.isRightToLeft == false)
        #expect(abs((view.popup?.frame.minX ?? 0) - (one.frame.minX - 4)) <= 4)
        view.dismissPopup()
    }

    @Test func theBubbleShowsWhatLettingGoTypes() throws {
        // User, 2026-11-12: "how do I know that q will be 1 when released?"
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try hold("q", on: view)
        let popup = try #require(view.popup)
        #expect(popup.variants == ["1"])
        #expect(popup.frame.maxY < key.frame.midY, "above the finger (on the top row it overlaps the key's top edge)")
        #expect(popup.isOnKey && popup.keyIndex == 0, "shown as the choice while on the key")
        view.updateHeld(at: CGPoint(x: key.frame.midX, y: key.frame.maxY + 40))
        #expect(!popup.isOnKey, "off the key: nothing will be typed")
        view.dismissPopup()
    }

    @Test func aHeldKeyIsNotLeftPressedAfterLettingGo() throws {
        // User report, 2026-11-12: after a long press the key still looked pressed.
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try hold("l", on: view)
        key.isPressed = true
        _ = view.releaseHeld(at: CGPoint(x: key.frame.midX, y: key.frame.midY))
        view.dismissPopup()
        #expect(!key.isPressed)
    }

    @Test func holdingALetterOffersItsSymbolFirstThenAccents() {
        #expect(KeyboardLayout.popupCharacters(for: "e", layer: .letters)?.prefix(2) == ["3", "è"])
        #expect(KeyboardLayout.popupCharacters(for: "q", layer: .letters) == ["1"])
        #expect(KeyboardLayout.popupCharacters(for: "-", layer: .numbers) == ["_", "–", "—", "•"])
        #expect(KeyboardLayout.popupCharacters(for: "1", layer: .numbers) == ["[", "⟨"])
    }

    /// Every letter opens its pop-up when held, not only the ones with accents (user report,
    /// 2026-11-12: holding "m" did nothing).
    @Test func everyLetterCanBeHeld() {
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        for letter in "qwertyuiopasdfghjklzxcvbnm".map(String.init) {
            #expect(view.holdOpensPopup(for: letter), "\(letter)")
        }
    }

    /// User report, 2026-11-19: swipes stalled at random until the finger lifted. A long
    /// press timer due while the main thread was busy (a word just went in) fired before the
    /// touch moves queued behind it, so the symbol pop-up took the swipe. A late timer now
    /// waits for those moves; a hold that really stayed put still opens the pop-up.
    @Test func aLateHoldTimerWaitsForTheMovesItWasQueuedBehind() async throws {
        let view = makeKeyboard(.maxPortrait, layer: .letters)
        let key = try #require(view.keyViews.joined().first { $0.spec.action == .character("s") })
        let id = ObjectIdentifier(key)
        view.activeTouches[id] = key
        let delay = view.settings.longPressDelay
        // The timer runs half a second late.
        view.holdCandidate = .init(
            touch: id,
            origin: key.center,
            start: ProcessInfo.processInfo.systemUptime - delay - 0.5
        )
        view.holdFired()
        #expect(view.popup == nil, "not yet: moves may be waiting")
        #expect(view.holdCandidate != nil)
        // The queued move arrives: the finger had left the key, so it's a swipe after all.
        view.cancelHold()
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.popup == nil)
        // A late timer for a finger that did stay put opens the pop-up once the wait is over.
        view.activeTouches[id] = key
        view.holdCandidate = .init(
            touch: id,
            origin: key.center,
            start: ProcessInfo.processInfo.systemUptime - delay - 0.5
        )
        view.holdFired()
        for _ in 0 ..< 50 where view.popup == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.popup != nil)
        view.dismissPopup()
        // On time, it opens at once, as before.
        view.activeTouches[id] = key
        view.holdCandidate = .init(touch: id, origin: key.center, start: ProcessInfo.processInfo.systemUptime - delay)
        view.holdFired()
        #expect(view.popup != nil)
        view.dismissPopup()
    }
}
