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

    static let layers: [KeyboardLayer] = [.letters, .numbers, .symbols]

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

    // MARK: - Third row on 123 and #+=

    @Test(arguments: Size.allCases, [KeyboardLayer.numbers, .symbols])
    func thirdRowEndsLineUpWithShiftRow(size: Size, layer: KeyboardLayer) throws {
        let letters = makeKeyboard(size)
        let shift = try #require(key(.shift, in: letters))
        let lettersBackspace = try #require(letters.keyViews[2].last)

        let other = makeKeyboard(size, layer: layer)
        let row = other.keyViews[2]
        let first = try #require(row.first)
        let last = try #require(row.last)
        #expect(abs(first.frame.minX - shift.frame.minX) < 0.5, "\(layer) third row starts away from shift")
        #expect(abs(first.frame.width - shift.frame.width) < 0.5)
        #expect(abs(last.frame.maxX - lettersBackspace.frame.maxX) < 0.5)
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
        #expect("qwertyuiop".map { KeyboardLayout.letterSymbols[String($0)] ?? "" }.joined() == "1234567890")
    }

    @Test func holdingALetterOffersItsSymbolFirstThenAccents() {
        #expect(KeyboardLayout.popupCharacters(for: "e", layer: .letters)?.prefix(2) == ["3", "è"])
        #expect(KeyboardLayout.popupCharacters(for: "q", layer: .letters) == ["1"])
        #expect(KeyboardLayout.popupCharacters(for: "-", layer: .numbers) == ["–", "—", "•"])
        #expect(KeyboardLayout.popupCharacters(for: "1", layer: .numbers) == nil)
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
