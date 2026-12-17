import CursiveKeyboardKit
import SwiftUI

// One page per settings area, opened from the main screen (`docs/design-notes.md` → item 15).
// Each page keeps a setting's fine details next to it. They edit the main screen's state, which
// saves it.

/// The keyboard's theme for Light and Dark Mode.
struct ThemeSettingsView: View {
    @Binding var themes: ThemeLibrary

    var body: some View {
        Form {
            Section {
                themeLink(isDark: false)
                themeLink(isDark: true)
            } footer: {
                Text(
                    "The keyboard follows the iPhone's appearance. Choose the same theme for both "
                        + "to use it all the time. After switching between Light and Dark Mode, the keyboard "
                        + "changes the next time it opens."
                )
            }
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func themeLink(isDark: Bool) -> some View {
        NavigationLink {
            ThemePickerView(library: $themes, isDark: isDark)
        } label: {
            HStack(spacing: 12) {
                ThemeSwatch(theme: themes.theme(isDark: isDark))
                LabeledContent(isDark ? "Dark Mode" : "Light Mode", value: themes.theme(isDark: isDark).name)
            }
        }
        .accessibilityIdentifier(isDark ? "darkThemeLink" : "lightThemeLink")
    }
}

/// Suggestions, corrections and punctuation.
struct TypingSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            Section {
                Toggle("Suggest words while typing", isOn: $settings.typingSuggestionsEnabled)
                Toggle("Predict the next word", isOn: $settings.predictionsEnabled)
            } header: {
                Text("Suggestions")
            } footer: {
                Text(
                    "While you tap out a word, the bar offers completions and fixes for typos; tap one "
                        + "to use it. Next-word predictions are worked out from the words before the cursor, "
                        + "on this \(UIDevice.current.model), so someone looking at the screen could guess "
                        + "at what you wrote. Swipe alternatives are always shown."
                )
            }

            Section {
                Toggle("Correct typos automatically", isOn: $settings.autocorrectEnabled)
                Picker("Strength", selection: $settings.correctionStrength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { strength in
                        Text(strength.title).tag(strength)
                    }
                }
                .disabled(!settings.autocorrectEnabled)
            } header: {
                Text("Corrections")
            } footer: {
                Text(
                    "When you finish a word the dictionary doesn't know, it's fixed if one fix is clearly "
                        + "likeliest (Cautious), also on close calls (Balanced), or for nearly any likely fix "
                        + "(Eager). The original stays in the bar, and backspace right after puts it back. "
                        + "It also fixes \"THe\" and capitalises days and months. Words you've added or kept "
                        + "are never changed. Two swiped words in a row are also read together: the second can "
                        + "change the first (\"in sorry\" → \"I'm sorry\") when the pair is clearly likelier, "
                        + "more readily the stronger the setting; backspace right after puts both back."
                )
            }

            Section {
                Toggle("Double space for period", isOn: $settings.doubleSpacePeriodEnabled)
                Toggle("Smart punctuation", isOn: $settings.smartPunctuationEnabled)
            } header: {
                Text("Punctuation")
            } footer: {
                Text(
                    "Double space for period turns two spaces after a word (or after a closing bracket or "
                        + "quote) into a period and a space. Smart punctuation turns -- into —, ... into … and "
                        + "straight quotes into curly ones, except where an app or website turns it off for "
                        + "its field."
                )
            }
        }
        .navigationTitle("Typing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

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
            Section {
                Toggle("Vibrate on key press", isOn: $settings.keyHapticsEnabled)
                    .accessibilityIdentifier("keyHapticsToggle")
            } header: {
                Text("Feedback")
            } footer: {
                Text(
                    "A tap when a finger lands on a key (once per swipe) and for each word a held delete "
                        + "removes. Third-party keyboards can't follow the iPhone's own Keyboard Feedback → "
                        + "Haptic setting, so it's set here. The key click follows Settings → Sounds & "
                        + "Haptics → Keyboard Feedback → Sound."
                )
            }

            Section {
                Picker("Layout", selection: $settings.letterLayout) {
                    ForEach(LetterLayout.allCases, id: \.self) { layout in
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
            } header: {
                Text("Layout")
            } footer: {
                Text(
                    "Swiping works with every layout. "
                        + "KASROZ and ClearFlow are five-row grids designed for swiping, on a taller "
                        + "keyboard. On QWERTY-shaped layouts a key's hold has the symbol of the QWERTY key "
                        + "in its place (the top row is 1–0). Keyboard height scales the keys. Credits are in About."
                        + (isPad
                            ? " iPad keys: Full width spreads them across the screen, with tab, caps lock and a "
                            + "hide-keyboard key; Compact keeps them to a block in the middle, shorter to "
                            + "swipe across; Split puts half at each edge for your thumbs (swipe across the "
                            + "gap as if it weren't there)."
                            : "")
                        + (isWidePhone
                            ? " Wide screen (the iPhone Duo unfolded): Split puts half the keys at each "
                            + "edge for two thumbs; a thumb on the other half carries on the word you're swiping. "
                            + "Half open, use the keyboard's split button: keyboards can't tell the iPhone is folded."
                            : "")
                )
            }

            Section {
                Toggle("Two-thumb swiping", isOn: twoThumbSwiping)
                    .accessibilityIdentifier("twoThumbSwipingToggle")
            } header: {
                Text("Two thumbs")
            } footer: {
                Text(
                    "While you swipe a word, a thumb landing on a letter carries the word on: swipe with "
                        + "both thumbs, each taking its side of the keyboard. A finger brushing a key while "
                        + "the other thumb is moving is ignored. Taps aren't affected. On by default on the iPhone "
                        + "Duo folded, off elsewhere; split keys always take both thumbs."
                )
            }

            Section {
                SettingSlider(
                    title: "Delay before repeat", value: $settings.keyRepeatDelay,
                    spec: KeyboardSettings.keyRepeatDelaySpec, step: 0.05, unit: .seconds
                )
                SettingSlider(
                    title: "Repeat rate", value: $settings.keyRepeatRate,
                    spec: KeyboardSettings.keyRepeatRateSpec, step: 1, unit: .perSecond("letters")
                )
            } header: {
                Text("Key repeat")
            } footer: {
                Text("Holding backspace repeats it.")
            }

            Section {
                Toggle("Delete whole words", isOn: $settings.wordDeleteEnabled)
                Group {
                    SettingSlider(
                        title: "Switch to words after", value: $settings.wordDeleteDelay,
                        spec: KeyboardSettings.wordDeleteDelaySpec, step: 0.05, unit: .seconds
                    )
                    SettingSlider(
                        title: "Starting rate", value: $settings.wordDeleteStartRate,
                        spec: KeyboardSettings.wordDeleteStartRateSpec, step: 1, unit: .perSecond("words")
                    )
                    SettingSlider(
                        title: "Acceleration", value: $settings.wordDeleteAcceleration,
                        spec: KeyboardSettings.wordDeleteAccelerationSpec, step: 1, unit: .perSecondSquared
                    )
                    SettingSlider(
                        title: "Top rate", value: $settings.wordDeleteMaxRate,
                        spec: KeyboardSettings.wordDeleteMaxRateSpec, step: 1, unit: .perSecond("words")
                    )
                }
                .disabled(!settings.wordDeleteEnabled)
            } header: {
                Text("Word delete")
            } footer: {
                Text(
                    "After letters have repeated for a while, backspace deletes whole words, "
                        + "speeding up from the starting rate to the top rate. "
                        + "A top rate below the starting rate is ignored."
                )
            }

            Section {
                SettingSlider(
                    title: "Hold time", value: $settings.longPressDelay,
                    spec: KeyboardSettings.longPressDelaySpec, step: 0.05, unit: .seconds
                )
                Toggle("Show symbols on keys", isOn: $settings.symbolHintsShown)
            } header: {
                Text("Long press")
            } footer: {
                Text(
                    "Holding a key opens its pop-up after the hold time. Each letter's pop-up starts "
                        + "with a number or symbol (q–p are 1–0), already chosen, so hold and let go to "
                        + "type it; accents follow. Show symbols on keys marks each letter's symbol in its "
                        + "corner."
                )
            }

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
                    Text(
                        "Left moves the keyboard's settings button, its panel's buttons and return to the "
                            + "left. One-handed narrows the keys toward this hand: turn it on and off in the "
                            + "keyboard's settings (the sliders button above the keys), next to its hide "
                            + "button. Beside the narrowed keys, one button moves them across and the other "
                            + "widens them again. Portrait only."
                    )
                }
            }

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
        .navigationTitle("Keys")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The swipe trail and the live preview.
struct SwipingSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            Section {
                Toggle("Live preview", isOn: $settings.liveSwipePreview)
                    .accessibilityIdentifier("liveSwipePreviewToggle")
                Toggle("Swipe up to capitalize", isOn: $settings.swipeUpToCapitalize)
                    .accessibilityIdentifier("swipeUpToCapitalizeToggle")
            } footer: {
                Text(
                    "While you swipe, the suggestions bar shows, greyed out, the word you'd get if you "
                        + "let go now. It becomes the real suggestions when you lift your finger. "
                        + "Swipe up to capitalize lets you slide from a word's first letter up into the "
                        + "suggestions bar and back onto the keys to capitalize its first letter, or lift "
                        + "above the keys to type that capital letter."
                )
            }

            Section {
                SettingSlider(
                    title: "Fade time", value: $settings.trailFadeDuration,
                    spec: KeyboardSettings.trailFadeDurationSpec, step: 0.05, unit: .seconds
                )
                SettingSlider(
                    title: "Width", value: $settings.trailWidth,
                    spec: KeyboardSettings.trailWidthSpec, step: 1, unit: .points
                )
                SettingSlider(
                    title: "Opacity", value: $settings.trailOpacity,
                    spec: KeyboardSettings.trailOpacitySpec, step: 0.05, unit: .percent
                )
            } header: {
                Text("Swipe trail")
            } footer: {
                Text(
                    "The line your finger leaves while swiping, in the theme's accent color. Width is at "
                        + "the finger; the line narrows to nothing behind it over the fade time."
                )
            }
        }
        .navigationTitle("Swiping")
        .navigationBarTitleDisplayMode(.inline)
    }
}
