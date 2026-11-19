@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Geometry of the real `KeyboardView`, laid out at portrait and landscape sizes. These
/// replace eyeballing screenshots: they run in about a second with no simulator UI.
@MainActor
struct KeyboardLayoutTests {
    /// Screen widths to check: a narrow iPhone and the 14 Pro Max, each way up.
    enum Size: CaseIterable, CustomStringConvertible {
        case narrowPortrait, maxPortrait, narrowLandscape, maxLandscape

        var width: CGFloat {
            switch self {
            case .narrowPortrait: 375
            case .maxPortrait: 430
            case .narrowLandscape: 812
            case .maxLandscape: 932
            }
        }

        var isLandscape: Bool {
            self == .narrowLandscape || self == .maxLandscape
        }

        /// The key area: the keyboard's height minus the top bar.
        var keyAreaHeight: CGFloat {
            KeyboardView.preferredHeight(isLandscape: isLandscape) - KeyboardView.topBarHeight
        }

        var description: String {
            "\(Int(width)) pt \(isLandscape ? "landscape" : "portrait")"
        }
    }

    static let layers: [KeyboardLayer] = [.letters, .numbers, .symbols, .math]

    private func makeKeyboard(_ size: Size, layer: KeyboardLayer = .letters, globe: Bool = true) -> KeyboardView {
        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: size.width, height: size.keyAreaHeight)
        view.popupHeadroom = KeyboardView.topBarHeight
        view.showGlobe = globe
        view.setLayer(layer)
        view.layoutIfNeeded()
        return view
    }

    private func key(_ action: KeyAction, in view: KeyboardView) -> KeyCapView? {
        view.keyViews.joined().first { $0.spec.action == action }
    }

    // MARK: - Every layer, size and globe setting

    @Test(arguments: Size.allCases, [true, false])
    func keysStayInsideAndDontOverlap(size: Size, globe: Bool) {
        for layer in Self.layers {
            let view = makeKeyboard(size, layer: layer, globe: globe)
            let keys = Array(view.keyViews.joined())
            for key in keys {
                #expect(view.bounds.contains(key.frame), "\(layer) \(key.spec.action) at \(size) is outside")
                #expect(key.frame.width > 0 && key.frame.height > 0)
            }
            for (index, first) in keys.enumerated() {
                for second in keys[(index + 1)...] {
                    #expect(
                        !first.frame.intersects(second.frame),
                        "\(first.spec.action) overlaps \(second.spec.action)"
                    )
                }
            }
        }
    }

    @Test(arguments: Size.allCases)
    func bottomRowSpansFullWidth(size: Size) {
        for layer in Self.layers {
            let view = makeKeyboard(size, layer: layer)
            let bottom = view.keyViews.last ?? []
            let minX = bottom.map(\.frame.minX).min() ?? 0
            let maxX = bottom.map(\.frame.maxX).max() ?? 0
            #expect(abs(minX - 3) < 0.5)
            #expect(abs(maxX - (size.width - 3)) < 0.5)
        }
    }

    // MARK: - Third row on 123, #+= and math

    /// The layer key (#+= on 123 and math, 123 on #+=) and backspace line up with shift and
    /// backspace on the letters layer.
    @Test(arguments: Size.allCases, [KeyboardLayer.numbers, .symbols, .math])
    func thirdRowEndsLineUpWithShiftRow(size: Size, layer: KeyboardLayer) throws {
        let letters = makeKeyboard(size)
        let shift = try #require(key(.shift, in: letters))
        let lettersBackspace = try #require(letters.keyViews[2].last)

        let other = makeKeyboard(size, layer: layer)
        let row = other.keyViews[2]
        let first = try #require(row.first)
        let last = try #require(row.last)
        #expect(first.spec.action == .switchLayer(layer == .symbols ? .numbers : .symbols))
        #expect(abs(first.frame.minX - shift.frame.minX) < 0.5, "\(layer) third row starts away from shift")
        #expect(abs(first.frame.width - shift.frame.width) < 0.5)
        #expect(last.spec.action == .backspace)
        #expect(abs(last.frame.maxX - lettersBackspace.frame.maxX) < 0.5)
    }

    /// The math layer (user, 2026-11-13): Greek letters on two rows, operators on the third,
    /// capitals and related symbols on holds.
    @Test func mathLayerHoldsCapitalsAndOperatorFamilies() {
        let rows = KeyboardLayout.rows(for: .math, showGlobe: false)
        #expect(rows[0].count == 10 && rows[1].count == 10)
        #expect(KeyboardLayout.popupCharacters(for: "σ", layer: .math) == ["Σ", "ς"])
        #expect(KeyboardLayout.popupCharacters(for: "∫", layer: .math) == ["∮", "∬", "∭"])
        #expect(KeyboardLayout.popupCharacters(for: "α", layer: .math) == nil, "Α looks like A")
        let offered = Set(rows.joined().compactMap { spec -> [String]? in
            guard case let .character(char) = spec.action else { return nil }
            return [char] + (KeyboardLayout.popupCharacters(for: char, layer: .math) ?? [])
        }.joined())
        for symbol in ["∇", "∈", "∀", "≤", "≠", "⇒", "²", "√", "Ω", "∞", "×"] {
            #expect(offered.contains(symbol), "missing \(symbol)")
        }
    }

    @Test(arguments: Size.allCases)
    func punctuationKeysAreWiderThanLetters(size: Size) throws {
        let numbers = makeKeyboard(size, layer: .numbers)
        let period = try #require(key(.character("."), in: numbers))
        let one = try #require(key(.character("1"), in: numbers))
        #expect(period.frame.width > one.frame.width * 1.2)
        let punctuation = numbers.keyViews[2].filter(\.spec.isFlexible)
        #expect(punctuation.count == 5)
        #expect(Set(punctuation.map { ($0.frame.width * 10).rounded() }).count == 1, "punctuation widths differ")
    }

    // MARK: - Height

    @Test func landscapeIsShorterThanPortrait() {
        #expect(KeyboardView.preferredHeight(isLandscape: false) == 270)
        #expect(KeyboardView.preferredHeight(isLandscape: true) == 200)
    }

    @Test(arguments: Size.allCases)
    func keysAreATappableHeight(size: Size) {
        let view = makeKeyboard(size)
        let minimum: CGFloat = size.isLandscape ? 30 : 40
        for key in view.keyViews.joined() {
            #expect(key.frame.height >= minimum, "\(key.spec.action) is \(key.frame.height) pt tall at \(size)")
        }
    }

    // MARK: - Pop-ups

    @Test(arguments: Size.allCases)
    func popupsStayInsideKeyboardAndHeadroom(size: Size) {
        for layer in Self.layers {
            let view = makeKeyboard(size, layer: layer)
            for key in view.keyViews.joined() {
                guard case let .character(char) = key.spec.action,
                      let variants = KeyboardLayout.popupCharacters(for: char, layer: layer) else { continue }
                let touch = NSObject()
                view.showPopup(
                    for: key, character: char, touch: ObjectIdentifier(touch), fingerX: key.frame.midX
                )
                guard let popup = view.popup else {
                    Issue.record("No pop-up for \(char)")
                    continue
                }
                #expect(popup.frame.minX >= 0, "\(char) pop-up runs off the left at \(size)")
                #expect(popup.frame.maxX <= size.width, "\(char) pop-up runs off the right at \(size)")
                #expect(popup.frame.minY >= -view.popupHeadroom, "\(char) pop-up is above the top bar")
                #expect(popup.variants == variants)
                view.dismissPopup()
            }
        }
    }

    @Test func everyVariantBelongsToAKeyOnSomeLayer() {
        let characters = Set(Self.layers.flatMap { layer in
            KeyboardLayout.rows(for: layer, showGlobe: true).joined().compactMap { spec -> String? in
                if case let .character(char) = spec.action {
                    return char
                }
                return nil
            }
        })
        for base in KeyboardLayout.variants.keys {
            #expect(characters.contains(base), "variants for \"\(base)\", but no such key")
        }
    }

    // MARK: - Symbols on the letters (Gboard's map, user 2026-11-12)

    @Test func everyLetterHasItsOwnSymbol() {
        let letters = "qwertyuiopasdfghjklzxcvbnm".map(String.init)
        let symbols = letters.compactMap { KeyboardLayout.letterSymbols[$0] }
        #expect(symbols.count == 26)
        #expect(Set(symbols).count == 26)
        func row(_ keys: String) -> String {
            keys.map { KeyboardLayout.letterSymbols[String($0)] ?? "" }.joined()
        }
        #expect(row("qwertyuiop") == "1234567890")
        // . , ? ! ' in the system 123 layer's order (user, 2026-11-12).
        #expect(row("zcvbm") == ".,?!'")
        // The 123 layer's second row, but its last key.
        #expect(row("asdfghjkl") == "-/:;()$&@")
    }

    // MARK: - Holding a key (user, 2026-11-12: a held "l" rolled into "ł" too easily)

    private func hold(_ char: String, on view: KeyboardView) throws -> KeyCapView {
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
        #expect(popup.variants == ["@", "ł"], "the symbol letting go types, then the accents")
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

    /// The iPad's bottom row has the emoji key after the globe, like Apple's.
    @Test func padBottomRowHasTheEmojiKey() {
        for layer in Self.layers {
            let bottom = KeyboardLayout.rows(for: layer, showGlobe: true, pad: true, dismissKey: true).last ?? []
            #expect(bottom.prefix(3).map(\.action) == [
                .switchLayer(layer == .letters ? .numbers : .letters), .nextKeyboard, .emoji,
            ], "\(layer)")
            #expect(abs(bottom.reduce(0) { $0 + $1.width } - KeyboardLayout.padRowUnits) < 0.01)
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
        #expect(KeyboardLayout.popupCharacters(for: "$", layer: .numbers) == ["€", "£", "¥", "¢", "₩"])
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
}
