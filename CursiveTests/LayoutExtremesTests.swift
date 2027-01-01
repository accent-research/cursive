@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Every letter layout, layer, supported iPhone and iPad screen size and orientation (and the
/// iPad's floating keyboard), at the smallest and largest
/// keyboard heights, with and without the narrowest one-handed keyboard (2026-11-13): keys in
/// bounds, not overlapping, big enough to hit, and pop-ups on screen.
@MainActor
struct LayoutExtremesTests {
    /// Every screen size (points, portrait) of the iPhones iOS 27.2 supports, read from the
    /// simulator's device profiles (2026-11-13): 12/13 mini; SE 2nd/3rd; 11 Pro; 12–14, 16e,
    /// 17e; 14 Pro, 15, 15 Pro, 16; 16 Pro, 17, 17 Pro, 18 Pro; 11, 11 Pro Max; Air; 12/13 Pro
    /// Max, 14 Plus; 14 Pro Max, 15 Plus/Pro Max, 16 Plus; 16–18 Pro Max; and the iPhone Duo (folded and unfolded).
    /// Landscape is the same screen turned: the height becomes the width.
    nonisolated static let screens: [CGSize] = [
        CGSize(width: 360, height: 780), CGSize(width: 375, height: 667), CGSize(width: 375, height: 812),
        CGSize(width: 390, height: 844), CGSize(width: 393, height: 852), CGSize(width: 402, height: 874),
        CGSize(width: 414, height: 896), CGSize(width: 420, height: 912), CGSize(width: 428, height: 926),
        CGSize(width: 430, height: 932), CGSize(width: 440, height: 956), CGSize(width: 466, height: 678),
        // The iPhone Duo's second, unfolded screen (its profile's "primary-1" display,
        // 2007 × 2853 px at 3×), still the iPhone idiom so the iPhone layout.
        CGSize(width: 669, height: 951),
    ]
    /// Every iPad screen size in the simulator's profiles (2026-11-13), portrait: mini 6th
    /// gen/A17 Pro; mini A20 Pro; 5th gen, mini 4/5; 7th–9th gen; 10th gen, A16, Air 11";
    /// Air 3rd gen, Pro 10.5"; Pro 11" 1st–4th gen; Pro 11" M4/M5; Air 13", Pro 12.9"; Pro 13".
    nonisolated static let padScreens: [CGSize] = [
        CGSize(width: 744, height: 1133), CGSize(width: 756, height: 1158), CGSize(width: 768, height: 1024),
        CGSize(width: 810, height: 1080), CGSize(width: 820, height: 1180), CGSize(width: 834, height: 1112),
        CGSize(width: 834, height: 1194), CGSize(width: 834, height: 1210), CGSize(width: 1024, height: 1366),
        CGSize(width: 1032, height: 1376),
    ]
    /// Representative layouts covering every unique structural row/key geometry get the full
    /// exact screen matrix; all other layouts check the extremes per idiom (floating, narrowest,
    /// standard, Duo, widest landscape, mini & Pro 13" iPad).
    nonisolated static let fullMatrixLayouts: Set<LetterLayout> = [
        .qwerty, .kasroz, .kazakhCyrillic, .armenian, .zhuyin,
        .japaneseKana, .devanagariInScript, .thaiKedmanee, .arabic, .korean2Beolsik,
    ]
    /// Set `CURSIVE_FULL_LAYOUT_MATRIX=1` (via `TEST_RUNNER_CURSIVE_FULL_LAYOUT_MATRIX=1` in
    /// `xcodebuild`) to run every layout on every intermediate screen size (nightly CI).
    nonisolated static let fullMatrixEnabled =
        ProcessInfo.processInfo.environment["CURSIVE_FULL_LAYOUT_MATRIX"] == "1"
    /// The iPhone Duo's inner screen, the one iPhone screen that can be split.
    nonisolated static let wideScreen = CGSize(width: 669, height: 951)
    /// The iPad's floating keyboard (phone-sized, laid out like the iPhone's).
    nonisolated static let floatingWidth: CGFloat = 320
    nonisolated static let portraitWidths = Array(Set(screens.map(\.width) + [floatingWidth])).sorted()
    nonisolated static let landscapeWidths = Array(Set(screens.map(\.height))).sorted()
    nonisolated static let extremePortraitWidths: [CGFloat] = [floatingWidth, 360, 393, 669]
    nonisolated static let extremeLandscapeWidths: [CGFloat] = [667, 956]
    nonisolated static let scales = [
        KeyboardSettings.keyboardHeightSpec.range.lowerBound,
        1.0,
        KeyboardSettings.keyboardHeightSpec.range.upperBound,
    ]

    struct LayoutLayer: CustomTestStringConvertible, Sendable {
        var layout: LetterLayout
        var layer: KeyboardLayer

        var testDescription: String {
            "\(layout.title) \(layer)"
        }
    }

    struct Case: CustomTestStringConvertible, Sendable {
        var layout: LetterLayout
        var layer: KeyboardLayer
        var width: CGFloat
        var landscape: Bool
        var scale: Double
        var oneHanded: Bool
        var padKeyWidth: PadKeyWidth?
        /// The iPhone Duo's inner screen with the split keyboard (landscape, and portrait since
        /// 2026-11-16).
        var wideSplit = false
        var isPad: Bool {
            padKeyWidth != nil
        }

        var isSplit: Bool {
            padKeyWidth == .split || wideSplit
        }

        var testDescription: String {
            (wideSplit ? "Duo Split " : "") + (padKeyWidth.map { "iPad \($0.title) " } ?? "")
                + "\(layout.title) \(layer) \(Int(width))\(landscape ? "L" : "P") ×\(scale)"
                + (oneHanded ? " one-handed" : "")
        }
    }

    nonisolated static let layoutLayers: [LayoutLayer] = {
        var all: [LayoutLayer] = []
        for layout in LetterLayout.allCases {
            for layer in [KeyboardLayer.letters, .numbers, .symbols, .math]
                where layer == .letters || layout == .qwerty || layout == .kasroz
            {
                all.append(LayoutLayer(layout: layout, layer: layer))
            }
        }
        return all
    }()

    nonisolated static func cases(
        for layout: LetterLayout,
        layer: KeyboardLayer,
        fullMatrix: Bool = fullMatrixEnabled
    ) -> [Case] {
        let isFull = fullMatrix || fullMatrixLayouts.contains(layout)
        let pWidths = isFull ? portraitWidths : extremePortraitWidths
        let lWidths = isFull ? landscapeWidths : extremeLandscapeWidths
        let iPads: [CGSize] = if isFull {
            padScreens
        } else {
            [padScreens.first, padScreens.last].compactMap(\.self)
        }
        var all: [Case] = []
        for scale in scales {
            for width in pWidths {
                all.append(Case(
                    layout: layout, layer: layer, width: width, landscape: false, scale: scale, oneHanded: false
                ))
                all.append(Case(
                    layout: layout, layer: layer, width: width, landscape: false, scale: scale, oneHanded: true
                ))
            }
            for width in lWidths {
                all.append(Case(
                    layout: layout, layer: layer, width: width, landscape: true, scale: scale, oneHanded: false
                ))
            }
            // The Duo's inner screen split, both orientations (one-handed is off there).
            for (width, landscape) in [(wideScreen.width, false), (wideScreen.height, true)] {
                all.append(Case(
                    layout: layout, layer: layer, width: width, landscape: landscape, scale: scale,
                    oneHanded: true, wideSplit: true
                ))
            }
            // The iPad: one-handed is off, whatever the setting says.
            for screen in iPads {
                for (width, landscape) in [(screen.width, false), (screen.height, true)] {
                    for padKeyWidth in PadKeyWidth.allCases {
                        all.append(Case(
                            layout: layout, layer: layer, width: width, landscape: landscape, scale: scale,
                            oneHanded: true, padKeyWidth: padKeyWidth
                        ))
                    }
                }
            }
        }
        return all
    }

    /// The smallest key worth having: Apple's guidance is 44 pt for controls; keyboards go
    /// smaller (the system keyboard's letters are about 32 × 42 on a 375 pt phone), so this is
    /// a floor against layouts collapsing, not a comfort target.
    static let minimumKeyWidth: CGFloat = KeyboardView.minimumKeyWidth - 4.5 // flexible keys may be ¾ wide
    static let minimumKeyHeight: CGFloat = KeyboardView.minimumKeyHeight - 0.5

    @Test func fullMatrixFlagRestoresAllIntermediateScreensForEveryLayout() {
        let representative = Self.cases(for: .qwerty, layer: .letters, fullMatrix: false).count
        let slim = Self.cases(for: .dvorak, layer: .letters, fullMatrix: false).count
        let full = Self.cases(for: .dvorak, layer: .letters, fullMatrix: true).count
        #expect(slim < representative)
        #expect(full == representative)
    }

    @Test(arguments: layoutLayers)
    func keysFitAndCanBeHit(_ combo: LayoutLayer) {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = combo.layout
        view.setLayer(combo.layer)
        var settings = KeyboardSettings.defaults
        settings.oneHandedWidth = KeyboardSettings.oneHandedWidthSpec.range.lowerBound
        view.settings = settings
        view.popupHeadroom = KeyboardView.topBarHeight

        for item in Self.cases(for: combo.layout, layer: combo.layer) {
            Self.configure(view, for: item)
            let desc = item.testDescription
            let keys = Array(view.keyViews.joined())
            for key in keys {
                #expect(
                    view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(key.frame),
                    "\(desc) out of bounds: \(key.spec.action)"
                )
                #expect(
                    key.frame.width >= Self.minimumKeyWidth,
                    "\(desc) too narrow: \(key.spec.action) \(key.frame.width)"
                )
                #expect(
                    key.frame.height >= Self.minimumKeyHeight,
                    "\(desc) too short: \(key.spec.action) \(key.frame.height)"
                )
            }
            let frames = keys.map { $0.frame.insetBy(dx: 0.5, dy: 0.5) }
            for (i, a) in frames.enumerated() {
                for b in frames[(i + 1)...] where a.intersects(b) {
                    Issue.record("\(desc) overlapping keys")
                }
            }
            if item.isPad || item.wideSplit {
                checkPadPlacement(view, keys: keys, item: item)
            }
            // Every key's centre hits that key.
            for key in keys {
                #expect(view.key(at: key.center) === key, "\(desc) centre of \(key.spec.action) hits another key")
            }
            // Pop-ups stay on screen and under the suggestions bar's top. The horizontal clamping
            // and the headroom check are scale-invariant, so only the middle scale pays for them
            // (roadmap 1.2.1); every scale keeps the key-frame, overlap and hit checks above.
            if item.scale == Self.scales[1] {
                checkPopups(view, keys: keys, desc: desc)
            }
        }
    }

    private func checkPopups(_ view: KeyboardView, keys: [KeyCapView], desc: String) {
        for key in keys {
            guard case let .character(char) = key.spec.action, view.holdOpensPopup(for: char) else { continue }
            view.showPopup(for: key, character: char, touch: ObjectIdentifier(view), fingerX: key.frame.midX)
            if let popup = view.popup {
                #expect(
                    popup.frame.minX >= 0 && popup.frame.maxX <= view.bounds.maxX,
                    "\(desc) \(char) pop-up off screen"
                )
                #expect(popup.frame.minY >= -view.popupHeadroom, "\(desc) \(char) pop-up above the bar")
            }
            view.dismissPopup()
        }
    }

    private static func configure(_ view: KeyboardView, for item: Case) {
        view.oneHandedSide = item.oneHanded ? .right : nil
        view.padKeyWidth = item.wideSplit ? .split : item.padKeyWidth
        view.isPadLandscape = item.isPad && item.landscape
        view.isWideScreen = item.wideSplit
        let height = KeyboardView.preferredHeight(
            isLandscape: item.landscape, layout: item.layout, scale: item.scale, isPad: item.isPad,
            isSplit: item.isSplit
        ) - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: item.width, height: height)
        view.layoutIfNeeded()
    }

    /// Centred and never one-handed; compact keys no wider than their block, full-width ones
    /// (but the grid's) across the screen with every row's ends lined up.
    private func checkPadPlacement(_ view: KeyboardView, keys: [KeyCapView], item: Case) {
        let desc = item.testDescription
        let left = keys.map(\.frame.minX).min() ?? 0
        let right = keys.map(\.frame.maxX).max() ?? 0
        #expect(
            abs(left - (view.bounds.width - right)) <= 1.5,
            "\(desc) keys not centred"
        ) // the block sits on whole points
        #expect(view.effectiveOneHandedSide == nil, "\(desc) one-handed on the iPad")
        if item.padKeyWidth == .compact {
            #expect(right - left <= KeyboardView.padKeyAreaWidth, "\(desc) keys spread wider than the iPad's block")
        } else if item.isSplit {
            // The halves at the edges and nothing in the middle but the space bar.
            #expect(left <= 4 && right >= view.bounds.width - 4, "\(desc) split halves not at the edges")
            for key in keys where key.frame.width < view.bounds.width / 4 {
                #expect(
                    !key.frame.insetBy(dx: 1, dy: 0).contains(CGPoint(x: view.bounds.midX, y: key.frame.midY)),
                    "\(desc) \(key.spec.action) in the split's gap"
                )
            }
            #expect(
                view.key(at: CGPoint(x: view.bounds.midX, y: view.bounds.height * 0.3)) == nil,
                "\(desc) a tap in the gap hits a key"
            )
        } else if !(item.layer == .letters && item.layout.usesCompactBlockOnWideScreens) {
            let maxMargin = view.usesPadRows ? 2 * view.activeSideInset + 2 : 8
            #expect(right - left >= view.bounds.width - maxMargin, "\(desc) full-width keys don't span the screen")
            for row in view.keyViews {
                let rowLeft = row.map(\.frame.minX).min() ?? 0
                let rowRight = row.map(\.frame.maxX).max() ?? 0
                #expect(abs(rowLeft - left) <= 1 && abs(rowRight - right) <= 1, "\(desc) row ends don't line up")
            }
        }
    }
}
