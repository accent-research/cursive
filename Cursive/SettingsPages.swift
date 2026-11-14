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
                        + "on this iPhone, so someone looking at the screen could guess at what you wrote. "
                        + "Swipe alternatives are always shown."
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
                        + "are never changed."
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

    var body: some View {
        Form {
            Section {
                Picker("Vibrate on key press", selection: $settings.keyHaptics) {
                    ForEach(KeyHaptics.allCases, id: \.self) { haptics in
                        Text(haptics.title).tag(haptics)
                    }
                }
                .accessibilityIdentifier("keyHapticsPicker")
                if settings.keyHaptics == .adjustable {
                    SettingSlider(
                        title: "Vibration strength", value: $settings.keyHapticsStrength,
                        spec: KeyboardSettings.keyHapticsStrengthSpec, step: 0.05, unit: .percent
                    )
                }
            } header: {
                Text("Feedback")
            } footer: {
                Text(
                    "A tap when a finger lands on a key, once per swipe. Third-party keyboards "
                        + "can't follow the iPhone's own Keyboard Feedback → Haptic setting, so it's "
                        + "set here. Adjustable can be made as light as the system keyboard's tap; "
                        + "Light and Firm are stronger. The key click follows Settings → Sounds & "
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
                SettingSlider(
                    title: "Keyboard height", value: $settings.keyboardHeight,
                    spec: KeyboardSettings.keyboardHeightSpec, step: 0.05, unit: .percent
                )
            } header: {
                Text("Layout")
            } footer: {
                Text(
                    "Swiping works with every layout, and Adapt to my swiping learns each one separately. "
                        + "KASROZ and ClearFlow are FUTO's five-row grid, designed for swiping, on a taller "
                        + "keyboard. On QWERTY-shaped layouts a key's hold has the symbol of the QWERTY key "
                        + "in its place (the top row is 1–0). Keyboard height scales the keys. Credits are in About."
                        + (isPad
                            ? " iPad keys: Full width spreads them across the screen, with tab, caps lock and a "
                            + "hide-keyboard key; Compact keeps them to a block in the middle, shorter to swipe across."
                            : "")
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
                            + "keyboard's settings (the sliders button above the keys), next to its hide button. Beside the narrowed keys, one "
                            + "button moves them across and the other widens them again. Portrait only."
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

/// The swipe trail and how the swipe model runs.
struct SwipingSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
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
                Toggle("Show touch points", isOn: $settings.trailPointsShown)
            } header: {
                Text("Swipe trail")
            } footer: {
                Text(
                    "The line your finger leaves while swiping, in the theme's accent color. Width is at "
                        + "the finger; the line narrows to nothing behind it over the fade time. Touch "
                        + "points marks each position iOS reported for your finger, to show how finely "
                        + "a swipe is followed."
                )
            }

            Section {
                Toggle("Use the Neural Engine", isOn: $settings.neuralEngineEnabled)
                    .accessibilityIdentifier("neuralEngineToggle")
            } header: {
                Text("Advanced")
            } footer: {
                Text(
                    "Lets the swipe model run on the Neural Engine as well as the CPU. Off is faster "
                        + "on current iPhones for this small model, and loads it quicker after a restart."
                )
            }
        }
        .navigationTitle("Swiping")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Learned words, swipe adaptation, backups, the personal dictionary and deleting it all.
struct LearningSettingsView: View {
    @Binding var settings: KeyboardSettings
    @Binding var dictionary: PersonalDictionary
    @Binding var deleteRequested: Bool
    @State private var isConfirmingDelete = false

    var body: some View {
        Form {
            Section {
                Toggle("Learn my words", isOn: $settings.learningEnabled)
                    .accessibilityIdentifier("learnMyWordsToggle")
            } footer: {
                Text(
                    "The keyboard learns which words you use, and nothing else, to rank suggestions and "
                        + "to offer new words. It stays on this iPhone; see and edit it in the keyboard's "
                        + "settings (the sliders button above the keys), where private mode pauses it."
                )
            }

            Group {
                Section {
                    SettingSlider(
                        title: "Uses in a day to learn a likely typo", value: $settings.typoUsesPerDay,
                        spec: KeyboardSettings.typoUsesPerDaySpec, step: 1, unit: .count("uses")
                    )
                } header: {
                    Text("New words")
                } footer: {
                    Text(
                        "A new word is offered after you've used it twice. A word one or two slips away "
                            + "from a common word (\"spaxr\") needs the uses above within 24 hours instead. "
                            + "Tapping Add “word” in the suggestions bar adds one at once."
                    )
                }

                Section {
                    Toggle("Adapt to my swiping", isOn: $settings.swipeTuningEnabled)
                        .accessibilityIdentifier("adaptToSwipingToggle")
                } footer: {
                    Text(
                        "Off by default. When on, the keyboard also keeps the shape of each swipe whose word "
                            + "you kept, the words offered and the one you chose, and uses them to fit swipe "
                            + "ranking to how you swipe, but only when that gets more of your own swipes "
                            + "right. Kept swipes are never backed up; the keyboard's settings show how "
                            + "tuning is doing and delete them."
                    )
                }

                Section {
                    Toggle("Include in device backups", isOn: $settings.learnedDataInBackups)
                } footer: {
                    Text(
                        "Off keeps learned words out of iPhone backups; on lets an encrypted backup carry "
                            + "them to a new phone."
                    )
                }
            }
            .disabled(!settings.learningEnabled)

            Section {
                NavigationLink {
                    PersonalDictionaryView(dictionary: $dictionary)
                } label: {
                    LabeledContent("Personal dictionary", value: dictionary.words.count.formatted())
                }
                .accessibilityIdentifier("personalDictionaryLink")
            } footer: {
                Text(
                    "Words you add on purpose, or import from a file: always swipeable, never "
                        + "corrected. Export them to move them to another phone."
                )
            }

            Section {
                Button("Delete learned data", role: .destructive) {
                    isConfirmingDelete = true
                }
                .confirmationDialog(
                    "Delete everything the keyboard has learned?", isPresented: $isConfirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete learned data", role: .destructive) {
                        KeyboardSettings.requestLearnedDataWipe()
                        KeyboardSettings.writeSharedFile()
                        deleteRequested = true
                    }
                } message: {
                    Text("This can't be undone. Your settings and personal dictionary stay as they are.")
                }
            } footer: {
                Text(
                    deleteRequested
                        ? "Deletion requested: the keyboard deletes its learned data the next time it opens."
                        : "Removes learned words and kept swipes. Your personal dictionary stays."
                )
            }
        }
        .navigationTitle("Learning")
        .navigationBarTitleDisplayMode(.inline)
    }
}
