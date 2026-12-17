@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Accessibility coverage for §5.2.1–§5.2.4: VoiceOver activation and state, Voice Control
/// labels, Increase Contrast / Reduce Transparency themes, Reduce Motion, and privacy-safe
/// correction announcements.
@MainActor
@Suite(.serialized)
struct AccessibilityTests {
    private final class AccessibilityDelegate: KeyboardViewDelegate {
        var actions: [KeyAction] = []
        var advanceInputModeCount = 0
        var cursorOffsets: [Int] = []

        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            actions.append(action)
        }

        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}

        func keyboardViewAdvanceToNextInputMode(_: KeyboardView) {
            advanceInputModeCount += 1
        }

        func keyboardViewDeleteWord(_: KeyboardView) {}

        func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
            cursorOffsets.append(offset)
        }

        func keyboardView(_: KeyboardView, didSwipe _: SwipePath, candidates _: [String]) {}

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }
    }

    private func makeKeyboard(pad: PadKeyWidth? = nil) -> (KeyboardView, AccessibilityDelegate) {
        let view = KeyboardView(theme: .amber, showGlobe: true)
        view.padKeyWidth = pad
        view.frame = CGRect(x: 0, y: 0, width: pad == nil ? 393 : 1024, height: 220)
        view.layoutIfNeeded()
        let delegate = AccessibilityDelegate()
        view.delegate = delegate
        return (view, delegate)
    }

    @Test func keyCapActivateTypesAndAdvancesInputMode() throws {
        let (view, delegate) = makeKeyboard()
        view.shiftState = .off
        let letterE = try #require(view.key(withIdentifier: "key-e"))
        let globe = try #require(view.key(withIdentifier: "key-globe"))
        let backspace = try #require(view.key(withIdentifier: "key-backspace"))

        #expect(letterE.accessibilityActivate())
        #expect(backspace.accessibilityActivate())
        #expect(globe.accessibilityActivate())

        #expect(delegate.actions == [.character("e"), .backspace])
        #expect(delegate.advanceInputModeCount == 1)
    }

    @Test func shiftAndCapsLockExposeDynamicAccessibilityState() throws {
        let (view, _) = makeKeyboard(pad: .fullWidth)
        let shift = try #require(view.key(withIdentifier: "key-shift"))
        let caps = try #require(view.key(withIdentifier: "key-capslock"))
        let keyA = try #require(view.key(withIdentifier: "key-a"))

        view.shiftState = .off
        #expect(!shift.accessibilityTraits.contains(.selected))
        #expect(shift.accessibilityValue == nil)
        #expect(!caps.accessibilityTraits.contains(.selected))
        #expect(caps.accessibilityValue == "Off")
        #expect(keyA.accessibilityLabel == "a")

        view.shiftState = .once
        #expect(shift.accessibilityTraits.contains(.selected))
        #expect(shift.accessibilityValue == "Shifted")
        #expect(keyA.accessibilityLabel == "A")

        view.shiftState = .locked
        #expect(shift.accessibilityTraits.contains(.selected))
        #expect(shift.accessibilityValue == "Caps lock on")
        #expect(caps.accessibilityTraits.contains(.selected))
        #expect(caps.accessibilityValue == "On")
        #expect(keyA.accessibilityLabel == "A")
    }

    @Test func pronounceableSpokenAndVoiceControlLabelsCoverKeysAndToolbars() throws {
        let (view, _) = makeKeyboard()
        view.setLayer(.numbers)
        let period = try #require(view.key(withIdentifier: "key-."))
        let slash = try #require(view.key(withIdentifier: "key-/"))
        let symbols = try #require(view.key(withIdentifier: "key-layer-symbols"))
        let space = try #require(view.key(withIdentifier: "key-space"))
        let emoji = try #require(view.key(withIdentifier: "key-emoji"))

        #expect(period.accessibilityLabel == "period")
        #expect(period.accessibilityUserInputLabels.contains("Period"))
        #expect(period.accessibilityUserInputLabels.contains("Dot"))
        #expect(slash.accessibilityLabel == "slash")
        #expect(symbols.accessibilityUserInputLabels.contains("Symbols"))
        #expect(space.accessibilityUserInputLabels.contains("Space bar"))
        #expect(emoji.accessibilityUserInputLabels == ["Emoji"])

        view.oneHandedSide = .left
        view.layoutIfNeeded()
        let flip = try #require(view.oneHandedButtons.arrangedSubviews.first as? UIButton)
        let expand = try #require(view.oneHandedButtons.arrangedSubviews.last as? UIButton)
        #expect(flip.accessibilityUserInputLabels.contains("Move keyboard right"))
        #expect(expand.accessibilityUserInputLabels.contains("Full-width keyboard"))

        let harness = try KeyboardHarness()
        #expect(harness.controller.settingsButton.accessibilityUserInputLabels.contains("Settings"))
    }

    @Test func keyAndSuggestionCustomActionsTriggerAlternatesCursorAndLongPress() throws {
        let (view, delegate) = makeKeyboard()
        view.shiftState = .once
        let keyA = try #require(view.key(withIdentifier: "key-a"))
        let aActions = try #require(keyA.accessibilityCustomActions)
        let accented = try #require(aActions.first { $0.name.contains("À") })
        let accentedHandler = try #require(accented.actionHandler)
        #expect(accentedHandler(accented))
        #expect(delegate.actions.contains(.character("À")))

        let space = try #require(view.key(withIdentifier: "key-space"))
        let moveLeft = try #require(space.accessibilityCustomActions?.first { $0.name == "Move cursor left" })
        let moveLeftHandler = try #require(moveLeft.actionHandler)
        #expect(moveLeftHandler(moveLeft))
        #expect(delegate.cursorOffsets == [-1])

        let emoji = try #require(view.key(withIdentifier: "key-emoji"))
        let mathAction = try #require(emoji.accessibilityCustomActions?.first { $0.name == "Math symbols" })
        let mathHandler = try #require(mathAction.actionHandler)
        #expect(mathHandler(mathAction))
        #expect(delegate.actions.contains(.switchLayer(.math)))

        let bar = SuggestionBarView(theme: .amber)
        var longPressedWord: String?
        bar.onLongPress = { longPressedWord = $0 }
        bar.showTyping("teh", suggestions: ["the", "ten"], isKnown: false)
        let middleButton = try #require(bar.scroll.subviews.compactMap { $0 as? UIButton }.dropFirst().first)
        #expect(middleButton.accessibilityValue == "Current word")
        #expect(middleButton.accessibilityUserInputLabels.contains("teh"))
        let wordOptions = try #require(middleButton.accessibilityCustomActions?.first { $0.name == "Word options" })
        let wordOptionsHandler = try #require(wordOptions.actionHandler)
        #expect(wordOptionsHandler(wordOptions))
        #expect(longPressedWord == "teh")
    }

    @Test func emojiPickerBackspaceSkinTonesAndReduceMotionTrail() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "emoji-a11y-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = EmojiCatalog(
            tsv: "people\t👍\tthumbs up\thand|like\t👍🏻 👍🏼 👍🏽 👍🏾 👍🏿\npeople\t😀\tgrin\tsmile\t\n"
        )
        let picker = EmojiPickerView(theme: .amber, catalog: catalog, history: EmojiHistory(directory: directory))
        picker.frame = CGRect(x: 0, y: 0, width: 393, height: 260)
        picker.layoutIfNeeded()

        var downCount = 0
        var upCount = 0
        picker.onBackspaceDown = { downCount += 1 }
        picker.onBackspaceUp = { upCount += 1 }
        #expect(picker.backspaceButton.accessibilityActivate())
        #expect(downCount == 1 && upCount == 1)
        #expect(picker.lettersButton.accessibilityLabel == "Letters")
        #expect(picker.lettersButton.accessibilityUserInputLabels == ["Letters", "ABC"])

        let thumbsIndex = try #require(picker.sections.firstIndex { $0.emoji.contains("👍") })
        let cell = picker.collectionView(picker.grid, cellForItemAt: IndexPath(item: 0, section: thumbsIndex))
        let tonesAction = try #require(cell.accessibilityCustomActions?.first { $0.name == "Skin tones" })
        let tonesHandler = try #require(tonesAction.actionHandler)
        #expect(tonesHandler(tonesAction))
        let popup = try #require(picker.tonePopup)
        var pickedTone: String?
        popup.onChoose = { pickedTone = $0 }
        let toneLabel = try #require(popup.subviews.last { $0 is UILabel })
        #expect(toneLabel.accessibilityActivate())
        #expect(pickedTone != nil)

        let trail = SwipeTrailView(color: .systemOrange)
        trail.add([(CGPoint(x: 10, y: 10), 1.0), (CGPoint(x: 40, y: 20), 1.05)], newStroke: true)
        #expect(!trail.segments(at: 1.06).isEmpty)
        trail.finishStroke(reduceMotion: true)
        #expect(trail.segments(at: 1.06).isEmpty)
    }

    @Test func highContrastThemePassesWCAGAAAForAllPresetsAndUpdatesController() throws {
        for preset in KeyboardTheme.presets {
            let adapted = preset.adaptedForAccessibility(highContrast: true)
            #expect(!adapted.liquidGlass, "\(preset.name)")
            #expect(!adapted.usesLiquidGlass, "\(preset.name)")
            #expect(adapted[.barText].alpha == 1, "\(preset.name)")
            #expect(ThemeColor.contrast(adapted[.keyText], adapted[.keyFill]) >= 7.0, "\(preset.name) keyFill")
            #expect(
                ThemeColor.contrast(adapted[.keyText], adapted[.specialKeyFill]) >= 7.0,
                "\(preset.name) specialKeyFill"
            )
            #expect(ThemeColor.contrast(adapted[.barText], adapted[.background]) >= 7.0, "\(preset.name) barText")
        }

        let lowContrast = KeyboardTheme(id: "mud", name: "Mud", colors: [
            .background: ThemeColor(hex: 0x333333),
            .keyFill: ThemeColor(hex: 0x555555),
            .specialKeyFill: ThemeColor(hex: 0x606060),
            .pressedFill: ThemeColor(hex: 0x707070),
            .keyText: ThemeColor(hex: 0x888888),
            .barText: ThemeColor(hex: 0x777777, alpha: 0.5),
            .accent: ThemeColor(hex: 0x444444),
        ])
        let fixed = lowContrast.adaptedForAccessibility(highContrast: true)
        #expect(ThemeColor.contrast(fixed[.keyText], fixed[.keyFill]) >= 7.0)
        #expect(ThemeColor.contrast(fixed[.keyText], fixed[.specialKeyFill]) >= 7.0)
        #expect(ThemeColor.contrast(fixed[.barText], fixed[.background]) >= 7.0)
        #expect(ThemeColor.contrast(fixed[.accent], fixed[.background]) >= 3.0)

        let opaqueOnly = KeyboardTheme.amber.adaptedForAccessibility(highContrast: false, reduceTransparency: true)
        #expect(!opaqueOnly.liquidGlass)
        #expect(opaqueOnly[.keyFill] == KeyboardTheme.amber[.keyFill])

        let harness = try KeyboardHarness()
        harness.environment.highContrastOverride = true
        harness.controller.updateTheme()
        #expect(harness.controller.keyboardView.showsHighContrastBorders)
        #expect(!harness.controller.theme.liquidGlass)
    }

    @Test func autocorrectAnnouncementsFollowPrivacyAndSensitivityRules() throws {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let harness = try KeyboardHarness(text: "We said ", settings: settings)
        let lexicon = try #require(harness.controller.lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)

        harness.type("helo ")
        #expect(harness.environment.announcements == ["hello"])

        harness.environment.announcements.removeAll()
        harness.controller.setPrivateMode(true)
        harness.controller.announceCorrection(from: "helo", to: "hello")
        #expect(harness.environment.announcements.isEmpty)
        harness.controller.setPrivateMode(false)

        harness.field.isSecureTextEntry = true
        harness.controller.textDidChange(nil)
        harness.controller.announceCorrection(from: "helo", to: "hello")
        #expect(harness.environment.announcements.isEmpty)
        harness.field.isSecureTextEntry = false

        harness.field.keyboardType = .emailAddress
        harness.controller.textDidChange(nil)
        harness.controller.announceCorrection(from: "helo", to: "hello")
        #expect(harness.environment.announcements.isEmpty)

        harness.field.keyboardType = .default
        harness.field.autocorrectionType = .no
        harness.controller.textDidChange(nil)
        harness.controller.announceCorrection(from: "helo", to: "hello")
        #expect(harness.environment.announcements.isEmpty)
    }
}

private extension KeyboardView {
    func key(withIdentifier id: String) -> KeyCapView? {
        keyViews.joined().first { $0.accessibilityIdentifier == id }
    }
}
