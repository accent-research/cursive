import CursiveKeyboardKit
import SwiftUI

/// Key repeat, word delete, long press and the space-bar cursor.
struct KeysSettingsView: View {
    @Binding var settings: KeyboardSettings
    /// The iPad has its own key width choice and no one-handed keyboard.
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// An iPhone with a wide screen (the iPhone Duo unfolded); only then is its setting shown.
    private var isWidePhone: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        let size = screenSize
        return min(size.width, size.height) >= 600
    }

    /// The iPhone Duo folded, where two-thumb swiping is on unless turned off.
    private var isDuoOuterScreen: Bool {
        KeyboardSettings.isDuoOuterScreen(
            isPhone: UIDevice.current.userInterfaceIdiom == .phone, screen: screenSize
        )
    }

    /// The screen the app is on (`UIScreen.main` is deprecated in iOS 26).
    private var screenSize: CGSize {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first?.bounds.size ?? .zero
    }

    /// The switch shows what applies on this screen until the user sets it.
    private var twoThumbSwiping: Binding<Bool> {
        Binding(
            get: { settings.usesTwoThumbs(isDuoOuterScreen: isDuoOuterScreen) },
            set: { settings.twoThumbSwiping = $0 }
        )
    }

    var body: some View {
        Form {
            feedbackSection
            layoutSection
            twoThumbsSection
            keyRepeatSection
            wordDeleteSection
            longPressSection
            stickyKeysSection
            handSection
            cursorSection
        }
        .navigationTitle("Keys")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension KeysSettingsView {
    var feedbackSection: some View {
        Section {
            Toggle("Vibrate on key press", isOn: $settings.keyHapticsEnabled)
                .accessibilityIdentifier("keyHapticsToggle")
        } header: {
            Text("Feedback")
        } footer: {
            Text("""
                A tap when a finger lands on a key (once per swipe) and for each word a held delete \
                removes. Third-party keyboards can't follow the iPhone's own Keyboard Feedback → \
                Haptic setting, so it's set here. The key click follows Settings → Sounds & \
                Haptics → Keyboard Feedback → Sound.
                """)
        }
    }

    var layoutSection: some View {
        Section {
            Picker(
                "Layout",
                selection: Binding(
                    get: { settings.layout(for: settings.primaryLanguage) },
                    set: { settings.setLayout($0, for: settings.primaryLanguage) }
                )
            ) {
                ForEach(settings.primaryLanguage.allowedLayouts, id: \.self) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            .accessibilityIdentifier("layoutPicker")
            if isPad {
                Picker("iPad keys", selection: $settings.padKeyWidth) {
                    ForEach(PadKeyWidth.allCases, id: \.self) { width in
                        Text(width.title).tag(width)
                    }
                }
                .accessibilityIdentifier("padKeyWidthPicker")
            }
            if isWidePhone {
                Picker("Wide screen in landscape", selection: $settings.wideScreenKeys) {
                    ForEach(WideScreenKeys.allCases, id: \.self) { keys in
                        Text(keys.title).tag(keys)
                    }
                }
                .accessibilityIdentifier("wideScreenKeysPicker")
                Picker("Wide screen in portrait", selection: $settings.wideScreenPortraitKeys) {
                    ForEach(WideScreenKeys.allCases, id: \.self) { keys in
                        Text(keys.title).tag(keys)
                    }
                }
                .accessibilityIdentifier("wideScreenPortraitKeysPicker")
            }
            SettingSlider(
                title: "Keyboard height", value: $settings.keyboardHeight,
                spec: KeyboardSettings.keyboardHeightSpec, step: 0.05, unit: .percent
            )
            Toggle("Always show uppercase keys", isOn: $settings.uppercaseKeys)
                .accessibilityIdentifier("uppercaseKeysToggle")
        } header: {
            Text("Layout")
        } footer: {
            Text(layoutFooterText)
        }
    }

    var layoutFooterText: String {
        var parts = [
            String(localized: """
                Swiping works with every layout. KASROZ and ClearFlow (English) are five-row grids designed for \
                swiping, on a taller keyboard. On QWERTY-shaped layouts a key's hold has the symbol of \
                the QWERTY key in its place (the top row is 1–0). Keyboard height scales the keys. \
                Always show uppercase keys keeps letter key caps in A–Z block capitals even when \
                unshifted without changing what typing inserts. Credits are in About.
                """, bundle: AppStrings.bundle),
        ]
        if isPad {
            parts.append(String(localized: """
                iPad keys: Full width spreads them across the screen, with tab, caps lock and a \
                hide-keyboard key; Compact keeps them to a block in the middle, shorter to swipe \
                across; Split puts half at each edge for your thumbs (swipe across the gap as if it \
                weren't there).
                """, bundle: AppStrings.bundle))
        }
        if isWidePhone {
            parts.append(String(localized: """
                Wide screen (the iPhone Duo unfolded): Split puts half the keys at each edge for two \
                thumbs; a thumb on the other half carries on the word you're swiping. Half open, use \
                the keyboard's split button: keyboards can't tell the iPhone is folded.
                """, bundle: AppStrings.bundle))
        }
        return parts.joined(separator: " ")
    }

    var twoThumbsSection: some View {
        Section {
            Toggle("Two-thumb swiping", isOn: twoThumbSwiping)
                .accessibilityIdentifier("twoThumbSwipingToggle")
        } header: {
            Text("Two thumbs")
        } footer: {
            Text("""
                While you swipe a word, a thumb landing on a letter carries the word on: swipe with \
                both thumbs, each taking its side of the keyboard. A finger brushing a key while \
                the other thumb is moving is ignored. Taps aren't affected. On by default on the iPhone \
                Duo folded, off elsewhere; split keys always take both thumbs.
                """)
        }
    }

    var keyRepeatSection: some View {
        Section {
            SettingSlider(
                title: "Delay before repeat", value: $settings.keyRepeatDelay,
                spec: KeyboardSettings.keyRepeatDelaySpec, step: 0.05, unit: .seconds
            )
            SettingSlider(
                title: "Repeat rate", value: $settings.keyRepeatRate,
                spec: KeyboardSettings.keyRepeatRateSpec, step: 1, unit: .lettersPerSecond
            )
        } header: {
            Text("Key repeat")
        } footer: {
            Text("""
                Holding backspace repeats it; letting go offers Undo in the bar, \
                and sliding off the key stops repeating.
                """)
        }
    }

    var wordDeleteSection: some View {
        Section {
            Toggle("Delete whole words", isOn: $settings.wordDeleteEnabled)
            Group {
                SettingSlider(
                    title: "Switch to words after", value: $settings.wordDeleteDelay,
                    spec: KeyboardSettings.wordDeleteDelaySpec, step: 0.05, unit: .seconds
                )
                SettingSlider(
                    title: "Starting rate", value: $settings.wordDeleteStartRate,
                    spec: KeyboardSettings.wordDeleteStartRateSpec, step: 1, unit: .wordsPerSecond
                )
                SettingSlider(
                    title: "Acceleration", value: $settings.wordDeleteAcceleration,
                    spec: KeyboardSettings.wordDeleteAccelerationSpec, step: 1, unit: .perSecondSquared
                )
                SettingSlider(
                    title: "Top rate", value: $settings.wordDeleteMaxRate,
                    spec: KeyboardSettings.wordDeleteMaxRateSpec, step: 1, unit: .wordsPerSecond
                )
            }
            .disabled(!settings.wordDeleteEnabled)
        } header: {
            Text("Word delete")
        } footer: {
            Text("""
                After letters have repeated for a while, backspace deletes whole words, \
                speeding up from the starting rate to the top rate. \
                A top rate below the starting rate is ignored.
                """)
        }
    }

    var longPressSection: some View {
        Section {
            SettingSlider(
                title: "Hold time", value: $settings.longPressDelay,
                spec: KeyboardSettings.longPressDelaySpec, step: 0.05, unit: .seconds
            )
            Toggle("Show symbols on keys", isOn: $settings.symbolHintsShown)
        } header: {
            Text("Long press")
        } footer: {
            Text("""
                Holding a key opens its pop-up after the hold time. Each letter's pop-up starts \
                with a number or symbol (q–p are 1–0), already chosen, so hold and let go to \
                type it; accents follow. Show symbols on keys marks each letter's symbol in its \
                corner.
                """)
        }
    }

    var stickyKeysSection: some View {
        Section {
            Toggle("Sticky Shift", isOn: $settings.stickyShift)
                .accessibilityIdentifier("stickyShiftToggle")
            Toggle("Sticky 123", isOn: $settings.stickyNumbers)
                .accessibilityIdentifier("stickyNumbersToggle")
        } header: {
            Text("Sticky keys")
        } footer: {
            Text("""
                Sticky Shift locks Caps Lock on a second tap at any speed, without a quick double-tap. \
                Sticky 123 returns to letters automatically after one number or symbol; hold 123 \
                to lock numbers until Space or ABC.
                """)
        }
    }

    var handSection: some View {
        Section {
            Picker("Hand", selection: $settings.hand) {
                ForEach(Hand.allCases, id: \.self) { hand in
                    Text(hand.title).tag(hand)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("handPicker")
            if !isPad {
                SettingSlider(
                    title: "One-handed width", value: $settings.oneHandedWidth,
                    spec: KeyboardSettings.oneHandedWidthSpec, step: 0.05, unit: .percent
                )
            }
        } header: {
            Text("Hand")
        } footer: {
            if isPad {
                Text("Left moves the keyboard's settings button, its panel's buttons and return to the left.")
            } else {
                Text("""
                    Left moves the keyboard's settings button, its panel's buttons and return to the \
                    left. One-handed narrows the keys toward this hand: turn it on and off in the \
                    keyboard's settings (the sliders button above the keys), next to its hide \
                    button. Beside the narrowed keys, one button moves them across and the other \
                    widens them again. Portrait only.
                    """)
            }
        }
    }

    var cursorSection: some View {
        Section {
            SettingSlider(
                title: "Space-bar cursor speed", value: $settings.spaceCursorSpeed,
                spec: KeyboardSettings.spaceCursorSpeedSpec, step: 0.05, unit: .multiplier
            )
        } header: {
            Text("Cursor")
        } footer: {
            Text("Dragging the space bar, or holding it, moves the cursor left and right.")
        }
    }
}
