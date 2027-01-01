@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Hardware form-factor, dense/sparse UI quirk, and live transition matrix (roadmap §6.5).
/// Runs a fast smoke test on every PR; the exhaustive sweep runs nightly via
/// `TEST_RUNNER_CURSIVE_HARDWARE_MATRIX=1` in `.github/workflows/ui-nightly.yml`.
@MainActor
struct HardwareFormFactorMatrixTests {
    nonisolated static let fullHardwareMatrix =
        ProcessInfo.processInfo.environment["CURSIVE_HARDWARE_MATRIX"] == "1"

    fileprivate struct ScreenSpec {
        let name: String
        let width: CGFloat
        let landscape: Bool
        let padKeyWidth: PadKeyWidth?
        let isWideScreen: Bool
        let foldGap: CGRect?

        var isPad: Bool { padKeyWidth != nil && !isWideScreen }
        var isSplit: Bool { padKeyWidth == .split }
    }

    fileprivate struct TransitionStep {
        let idiom: UIUserInterfaceIdiom
        let hClass: UIUserInterfaceSizeClass
        let vClass: UIUserInterfaceSizeClass
        let size: CGSize
        var foldGap: CGRect?
    }

    private static let denseAndSparseLayouts: [LetterLayout] = [
        .thaiKedmanee, .zhuyin, .devanagariInScript, .kazakhCyrillic, .armenian,
        .georgianFull, .urdu, .qwerty, .dvorak, .japaneseKana, .kasroz, .clearflow,
    ]

    private static let matrixScreens: [ScreenSpec] = [
        .init(name: "float320", width: 320, landscape: false, padKeyWidth: nil, isWideScreen: false, foldGap: nil),
        .init(name: "mini360", width: 360, landscape: false, padKeyWidth: nil, isWideScreen: false, foldGap: nil),
        .init(name: "duoOuter466", width: 466, landscape: false, padKeyWidth: nil, isWideScreen: false, foldGap: nil),
        .init(name: "duoInner669", width: 669, landscape: false, padKeyWidth: nil, isWideScreen: true, foldGap: nil),
        .init(name: "duoSplit669", width: 669, landscape: false, padKeyWidth: .split, isWideScreen: true, foldGap: nil),
        .init(name: "duoLand951", width: 951, landscape: true, padKeyWidth: nil, isWideScreen: true, foldGap: nil),
        .init(name: "duoSplit951", width: 951, landscape: true, padKeyWidth: .split, isWideScreen: true, foldGap: nil),
        .init(
            name: "duoFold951", width: 951, landscape: true, padKeyWidth: nil,
            isWideScreen: true, foldGap: CGRect(x: 455, y: 0, width: 41, height: 260)
        ),
        .init(
            name: "padMiniP", width: 744, landscape: false,
            padKeyWidth: .fullWidth, isWideScreen: false, foldGap: nil
        ),
        .init(name: "padMiniS", width: 744, landscape: false, padKeyWidth: .split, isWideScreen: false, foldGap: nil),
        .init(name: "padProC", width: 1032, landscape: false, padKeyWidth: .compact, isWideScreen: false, foldGap: nil),
        .init(
            name: "padProFL", width: 1376, landscape: true,
            padKeyWidth: .fullWidth, isWideScreen: false, foldGap: nil
        ),
        .init(name: "padProSL", width: 1376, landscape: true, padKeyWidth: .split, isWideScreen: false, foldGap: nil),
    ]

    @Test func prSmokeCoversSparseKanaPadBlockLivePopupDismissalAndFormFactorCycle() throws {
        let kanaView = KeyboardView(theme: .light)
        kanaView.showGlobe = true
        kanaView.letterLayout = .japaneseKana
        kanaView.padKeyWidth = .fullWidth
        kanaView.frame = CGRect(x: 0, y: 0, width: 1376, height: 280)
        kanaView.layoutIfNeeded()
        assertGeometryAndRatios(on: kanaView, isSplit: false, isWide: true, layer: .letters, label: "kana-iPad-1376")
        let kanaSpan = try spanWidth(of: kanaView)
        #expect(kanaSpan <= KeyboardView.landscapeGridMaxWidth + 1)

        let popupView = KeyboardView(theme: .light)
        popupView.frame = CGRect(x: 0, y: 0, width: 393, height: 230)
        popupView.layoutIfNeeded()
        let keyA = popupView.letterKey("a")
        popupView.showPopup(for: keyA, character: "a", touch: ObjectIdentifier(popupView), fingerX: keyA.center.x)
        #expect(popupView.popup != nil)
        popupView.frame = CGRect(x: 0, y: 0, width: 669, height: 230)
        popupView.layoutIfNeeded()
        #expect(popupView.popup == nil)

        let harness = try KeyboardHarness()
        let controller = harness.controller
        try applyFormFactor(
            controller,
            step: .init(idiom: .pad, hClass: .regular, vClass: .regular, size: .init(width: 1032, height: 310))
        )
        #expect(controller.keyboardView.hasDismissKey)
        #expect(controller.isSplitSlot)
        try applyFormFactor(
            controller,
            step: .init(idiom: .pad, hClass: .compact, vClass: .regular, size: .init(width: 320, height: 270))
        )
        #expect(!controller.keyboardView.hasDismissKey)
        try applyFormFactor(
            controller,
            step: .init(idiom: .phone, hClass: .regular, vClass: .regular, size: .init(width: 669, height: 270))
        )
        #expect(controller.topBar.frame.maxY <= controller.keyboardView.frame.minY + 1)
    }

    @Test(.enabled(if: fullHardwareMatrix))
    func nightlyDenseAndSparseArrangementsMeetGeometryLabelAndRatioInvariants() {
        let view = KeyboardView(theme: .light)
        view.popupHeadroom = KeyboardView.topBarHeight
        view.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge
        view.traitOverrides.legibilityWeight = .bold
        var settings = KeyboardSettings.defaults
        settings.uppercaseKeys = true
        settings.symbolHintsShown = true
        settings.oneHandedWidth = KeyboardSettings.oneHandedWidthSpec.range.lowerBound
        view.settings = settings

        for layout in Self.denseAndSparseLayouts {
            view.letterLayout = layout
            view.setLayer(.letters)
            for screen in Self.matrixScreens {
                view.showGlobe = screen.width == 320 || screen.width == 1376
                view.isMirrored = screen.width == 360 || screen.width == 744
                view.oneHandedSide = screen.width == 320 || screen.width == 360 ? .left : .right
                let fieldKeys: FieldKeys = screen.width == 360 ? .email : (screen.width == 320 ? .url : .standard)
                view.fieldKeys = fieldKeys
                configure(view, screen: screen, layout: layout, showDismiss: screen.isPad && screen.width >= 1024)
                let desc = "\(layout.title) \(screen.name)"
                assertGeometryAndRatios(
                    on: view, isSplit: screen.isSplit, isWide: screen.width >= 669, layer: .letters, label: desc
                )
                assertLabelsAndHintsInBounds(on: view, label: desc)
                if let fold = screen.foldGap {
                    let hits = view.keyViews.joined().filter {
                        $0.spec.action != .space && $0.frame.insetBy(dx: 0.5, dy: 0).intersects(fold)
                    }
                    #expect(hits.isEmpty, "\(desc) intersects fold")
                }
            }
        }
    }

    @Test(.enabled(if: fullHardwareMatrix))
    func nightlyLocalizedNonLetterLayersFitAcrossDenseAndSparseScreens() {
        let view = KeyboardView(theme: .light)
        view.showGlobe = true
        let languages: [KeyboardLanguage] = [.enUS, .es, .hi, .ar, .ja, .th]
        let layers: [KeyboardLayer] = [.numbers, .symbols, .math, .digits]
        let subset = Self.matrixScreens.filter {
            ["float320", "mini360", "duoSplit669", "duoSplit951", "padMiniP", "padProFL", "padProSL"].contains($0.name)
        }
        for language in languages {
            view.language = language
            view.letterLayout = language.defaultLayout
            for layer in layers {
                view.setLayer(layer)
                for screen in subset {
                    view.oneHandedSide = screen.name == "mini360" ? .right : nil
                    configure(view, screen: screen, layout: language.defaultLayout, showDismiss: screen.isPad)
                    let desc = "\(language.rawValue) \(layer) \(screen.name)"
                    assertGeometryAndRatios(
                        on: view, isSplit: screen.isSplit, isWide: screen.width >= 669, layer: layer, label: desc
                    )
                }
            }
        }
    }

    @Test(.enabled(if: fullHardwareMatrix))
    func nightlyLiveControllerTransitionsSurviveMidInteractionInterrupts() throws {
        let harness = try KeyboardHarness()
        let controller = harness.controller
        let view = controller.keyboardView
        let transitions: [TransitionStep] = [
            .init(idiom: .pad, hClass: .regular, vClass: .regular, size: .init(width: 1032, height: 310)),
            .init(idiom: .pad, hClass: .compact, vClass: .regular, size: .init(width: 320, height: 270)),
            .init(idiom: .phone, hClass: .compact, vClass: .regular, size: .init(width: 466, height: 270)),
            .init(idiom: .phone, hClass: .regular, vClass: .regular, size: .init(width: 669, height: 270)),
            .init(
                idiom: .phone, hClass: .regular, vClass: .compact,
                size: .init(width: 951, height: 200), foldGap: CGRect(x: 455, y: 0, width: 41, height: 200)
            ),
        ]
        for step in transitions {
            let keyA = view.letterKey("a")
            view.showPopup(for: keyA, character: "a", touch: ObjectIdentifier(view), fingerX: keyA.center.x)
            try applyFormFactor(controller, step: step)
            #expect(view.popup == nil)
            #expect(controller.topBar.frame.maxY <= view.frame.minY + 1)
            #expect((controller.heightConstraint?.constant ?? 0) > 0)
        }
        try runMidInteractionInterrupts(harness: harness)
        controller.endSession()
    }

    @Test(.enabled(if: fullHardwareMatrix))
    func nightlyNonQwertySplitAndFoldCoordinatesAndTwoThumbHandoff() throws {
        let layouts: [LetterLayout] = [
            .qwerty, .dvorak, .kasroz, .clearflow, .kazakhCyrillic, .arabic, .korean2Beolsik, .thaiKedmanee,
        ]
        for layout in layouts {
            let view = KeyboardView(theme: .light)
            view.showGlobe = false
            view.letterLayout = layout
            view.isWideScreen = true
            view.padKeyWidth = .split
            for (width, landscape) in [(CGFloat(669), false), (CGFloat(951), true), (CGFloat(1376), true)] {
                let height = KeyboardView.preferredHeight(isLandscape: landscape, layout: layout, isSplit: true)
                    - KeyboardView.topBarHeight
                view.frame = CGRect(x: 0, y: 0, width: width, height: height)
                view.layoutIfNeeded()
                #expect(view.splitShift != nil, "\(layout.title) \(Int(width))")
                #expect(view.key(at: CGPoint(x: width / 2, y: height * 0.3)) == nil)
                if !layout.hasFourLetterRows && layout.script.hasCase {
                    let keys = view.keyViews.joined().filter {
                        if case .character = $0.spec.action { true } else { false }
                    }
                    if let leftKey = keys.first(where: { $0.frame.maxX < width * 0.4 }),
                       let rightKey = keys.last(where: { $0.frame.minX > width * 0.6 })
                    {
                        let left = NSObject(), right = NSObject()
                        view.beginSwipeTracking(id: ObjectIdentifier(left), at: leftKey.center, time: 0, on: leftKey)
                        #expect(view.joinSwipe(id: ObjectIdentifier(right), at: rightKey.center, time: 0.1))
                        view.swipeTracking = nil
                    }
                }
            }
        }
    }
}

private extension HardwareFormFactorMatrixTests {
    func runMidInteractionInterrupts(harness: KeyboardHarness) throws {
        let controller = harness.controller
        let view = controller.keyboardView
        let swipeTouch = harness.beginTouch(at: view.letterKey("a").center, time: 0)
        harness.moveTouch(swipeTouch, to: view.letterKey("d").center, time: 0.05)
        try applyFormFactor(
            controller,
            step: .init(idiom: .phone, hClass: .compact, vClass: .regular, size: .init(width: 393, height: 270))
        )
        harness.cancelTouch(swipeTouch)
        controller.showEmojiPicker()
        controller.beginEmojiSearch()
        try applyFormFactor(
            controller,
            step: .init(idiom: .pad, hClass: .regular, vClass: .compact, size: .init(width: 1376, height: 230))
        )
        controller.showPanel()
        controller.beginPanelSearch()
        try applyFormFactor(
            controller,
            step: .init(idiom: .pad, hClass: .compact, vClass: .regular, size: .init(width: 320, height: 270))
        )
        #expect(controller.topBar.frame.maxY <= view.frame.minY + 1)
    }

    func configure(_ view: KeyboardView, screen: ScreenSpec, layout: LetterLayout, showDismiss: Bool) {
        view.isWideScreen = screen.isWideScreen
        view.padKeyWidth = screen.padKeyWidth
        view.isPadLandscape = screen.isPad && screen.landscape
        view.hasDismissKey = showDismiss
        view.testFoldGap = screen.foldGap
        let height = KeyboardView.preferredHeight(
            isLandscape: screen.landscape, layout: layout, isPad: screen.isPad, isSplit: screen.isSplit
        ) - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: screen.width, height: height)
        view.layoutIfNeeded()
    }

    func applyFormFactor(_ controller: KeyboardViewController, step: TransitionStep) throws {
        controller.keyboardView.testFoldGap = step.foldGap
        controller.traitOverrides.userInterfaceIdiom = step.idiom
        controller.traitOverrides.horizontalSizeClass = step.hClass
        controller.traitOverrides.verticalSizeClass = step.vClass
        let input = try #require(controller.inputView)
        input.frame = CGRect(origin: .zero, size: step.size)
        controller.viewWillLayoutSubviews()
        input.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
    }

    func spanWidth(of view: KeyboardView) throws -> CGFloat {
        let keys = view.keyViews.joined()
        return try #require(keys.map(\.frame.maxX).max()) - #require(keys.map(\.frame.minX).min())
    }

    func assertGeometryAndRatios(
        on view: KeyboardView, isSplit: Bool, isWide: Bool, layer: KeyboardLayer, label: String
    ) {
        let keys = Array(view.keyViews.joined())
        for key in keys {
            #expect(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(key.frame), "\(label) OOB \(key.spec.action)")
            #expect(key.frame.width >= LayoutExtremesTests.minimumKeyWidth, "\(label) narrow \(key.spec.action)")
            #expect(key.frame.height >= LayoutExtremesTests.minimumKeyHeight, "\(label) short \(key.spec.action)")
            #expect(view.key(at: key.center) === key, "\(label) hit mismatch \(key.spec.action)")
        }
        let frames = keys.map { $0.frame.insetBy(dx: 0.5, dy: 0.5) }
        for (idx, first) in frames.enumerated() {
            for second in frames[(idx + 1)...] where first.intersects(second) {
                Issue.record("\(label) overlapping keys")
            }
        }
        if layer == .letters, !isSplit {
            let charWidths = keys.compactMap {
                if case .character = $0.spec.action { $0.frame.width } else { nil }
            }.sorted()
            if !charWidths.isEmpty {
                let median = charWidths[charWidths.count / 2]
                for key in keys where key.spec.action != .space && key.spec.action != .returnKey {
                    #expect(key.frame.width <= median * 3.5, "\(label) wide modifier \(key.spec.action)")
                }
            }
            if isWide, !isSplit, view.letterLayout.usesCompactBlockOnWideScreens, view.foldGap == nil {
                let span = (keys.map(\.frame.maxX).max() ?? 0) - (keys.map(\.frame.minX).min() ?? 0)
                #expect(span <= KeyboardView.landscapeGridMaxWidth + 1, "\(label) compact block stretched")
            }
        }
    }

    func assertLabelsAndHintsInBounds(on view: KeyboardView, label: String) {
        for key in view.keyViews.joined() {
            if let text = key.label.text, !text.isEmpty {
                #expect(key.bounds.insetBy(dx: -1, dy: -1).contains(key.label.frame), "\(label) label clip")
                #expect(key.labelFont.pointSize > 0, "\(label) zero font")
            }
            if !key.hintLabel.isHidden {
                #expect(key.bounds.insetBy(dx: -1, dy: -1).contains(key.hintLabel.frame), "\(label) hint clip")
            }
        }
    }
}
