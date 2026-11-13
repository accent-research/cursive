@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Every letter layout, layer, supported iPhone screen size and orientation, at the smallest and largest
/// keyboard heights, with and without the narrowest one-handed keyboard (2026-11-13): keys in
/// bounds, not overlapping, big enough to hit, and pop-ups on screen.
@MainActor
struct LayoutExtremesTests {
    /// Every screen size (points, portrait) of the iPhones iOS 27.2 supports, read from the
    /// simulator's device profiles (2026-11-13): 12/13 mini; SE 2nd/3rd; 11 Pro; 12–14, 16e,
    /// 17e; 14 Pro, 15, 15 Pro, 16; 16 Pro, 17, 17 Pro, 18 Pro; 11, 11 Pro Max; Air; 12/13 Pro
    /// Max, 14 Plus; 14 Pro Max, 15 Plus/Pro Max, 16 Plus; 16–18 Pro Max; and the iPhone Duo.
    /// Landscape is the same screen turned: the height becomes the width.
    nonisolated static let screens: [CGSize] = [
        CGSize(width: 360, height: 780), CGSize(width: 375, height: 667), CGSize(width: 375, height: 812),
        CGSize(width: 390, height: 844), CGSize(width: 393, height: 852), CGSize(width: 402, height: 874),
        CGSize(width: 414, height: 896), CGSize(width: 420, height: 912), CGSize(width: 428, height: 926),
        CGSize(width: 430, height: 932), CGSize(width: 440, height: 956), CGSize(width: 466, height: 678),
    ]
    nonisolated static let portraitWidths = Array(Set(screens.map(\.width))).sorted()
    nonisolated static let landscapeWidths = Array(Set(screens.map(\.height))).sorted()
    nonisolated static let scales = [KeyboardSettings.keyboardHeightSpec.range.lowerBound, 1.0,
                         KeyboardSettings.keyboardHeightSpec.range.upperBound]

    struct Case: CustomTestStringConvertible, Sendable {
        var layout: LetterLayout
        var layer: KeyboardLayer
        var width: CGFloat
        var landscape: Bool
        var scale: Double
        var oneHanded: Bool
        var testDescription: String {
            "\(layout.title) \(layer) \(Int(width))\(landscape ? "L" : "P") ×\(scale)\(oneHanded ? " one-handed" : "")"
        }
    }

    nonisolated static let cases: [Case] = {
        var all: [Case] = []
        for layout in LetterLayout.allCases {
            for layer in [KeyboardLayer.letters, .numbers, .math] where layer == .letters || layout == .qwerty || layout == .kasroz {
                for scale in scales {
                    for width in portraitWidths {
                        all.append(Case(layout: layout, layer: layer, width: width, landscape: false, scale: scale, oneHanded: false))
                        all.append(Case(layout: layout, layer: layer, width: width, landscape: false, scale: scale, oneHanded: true))
                    }
                    for width in landscapeWidths {
                        all.append(Case(layout: layout, layer: layer, width: width, landscape: true, scale: scale, oneHanded: false))
                    }
                }
            }
        }
        return all
    }()

    /// The smallest key worth having: Apple's guidance is 44 pt for controls; keyboards go
    /// smaller (the system keyboard's letters are about 32 × 42 on a 375 pt phone), so this is
    /// a floor against layouts collapsing, not a comfort target.
    static let minimumKeyWidth: CGFloat = KeyboardView.minimumKeyWidth - 4.5 // flexible keys may be ¾ wide
    static let minimumKeyHeight: CGFloat = KeyboardView.minimumKeyHeight - 0.5

    @Test(arguments: cases)
    func keysFitAndCanBeHit(_ item: Case) throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = item.layout
        view.setLayer(item.layer)
        var settings = KeyboardSettings.defaults
        settings.oneHandedWidth = KeyboardSettings.oneHandedWidthSpec.range.lowerBound
        view.settings = settings
        view.oneHandedSide = item.oneHanded ? .right : nil
        view.popupHeadroom = KeyboardView.topBarHeight
        let height = KeyboardView.preferredHeight(isLandscape: item.landscape, layout: item.layout, scale: item.scale)
            - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: item.width, height: height)
        view.layoutIfNeeded()

        let keys = Array(view.keyViews.joined())
        for key in keys {
            #expect(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(key.frame), "out of bounds: \(key.spec.action)")
            #expect(key.frame.width >= Self.minimumKeyWidth, "too narrow: \(key.spec.action) \(key.frame.width)")
            #expect(key.frame.height >= Self.minimumKeyHeight, "too short: \(key.spec.action) \(key.frame.height)")
        }
        let frames = keys.map { $0.frame.insetBy(dx: 0.5, dy: 0.5) }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] where a.intersects(b) {
                Issue.record("overlapping keys")
            }
        }
        // Every key's centre hits that key.
        for key in keys {
            #expect(view.key(at: key.center) === key, "centre of \(key.spec.action) hits another key")
        }
        // Pop-ups stay on screen and under the suggestions bar's top.
        for key in keys {
            guard case let .character(char) = key.spec.action, view.holdOpensPopup(for: char) else { continue }
            view.showPopup(for: key, character: char, touch: ObjectIdentifier(view), fingerX: key.frame.midX)
            if let popup = view.popup {
                #expect(popup.frame.minX >= 0 && popup.frame.maxX <= view.bounds.maxX, "\(char) pop-up off screen")
                #expect(popup.frame.minY >= -view.popupHeadroom, "\(char) pop-up above the bar")
            }
            view.dismissPopup()
        }
    }
}
