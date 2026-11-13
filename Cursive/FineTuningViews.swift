import CursiveKeyboardKit
import SwiftUI

// The fine-tuning pages under the main screen's Fine-tuning section: every slider and the
// less everyday switches, so the main screen keeps only the everyday choices
// (`docs/design-notes.md` → item 15). They edit the main screen's settings, which saves them.

/// Key repeat, word delete, hold time and the space-bar cursor.
struct KeysSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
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
                SettingSlider(
                    title: "Space-bar cursor speed", value: $settings.spaceCursorSpeed,
                    spec: KeyboardSettings.spaceCursorSpeedSpec, step: 0.05, unit: .multiplier
                )
            } header: {
                Text("Long press")
            } footer: {
                Text(
                    "Holding a key opens its pop-up after the hold time. Each letter's pop-up starts "
                        + "with a number or symbol (q–p are 1–0), already chosen, so hold and let go to "
                        + "type it; accents follow. Dragging the space bar, or holding it, moves the "
                        + "cursor left and right."
                )
            }
        }
        .navigationTitle("Keys & long press")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The swipe trail's look (see `SwipeTrailView`).
struct SwipeTrailSettingsView: View {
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
            } footer: {
                Text(
                    "The line your finger leaves while swiping, in the theme's accent color. Width is at "
                        + "the finger; the line narrows to nothing behind it over the fade time. Touch "
                        + "points marks each position iOS reported for your finger, to show how finely "
                        + "a swipe is followed."
                )
            }
        }
        .navigationTitle("Swipe trail")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// How sure an automatic correction must be.
struct CorrectionsSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            Section {
                Picker("Correction strength", selection: $settings.correctionStrength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { strength in
                        Text(strength.title).tag(strength)
                    }
                }
                .pickerStyle(.inline)
                .disabled(!settings.autocorrectEnabled)
            } footer: {
                Text(
                    (settings.autocorrectEnabled ? "" : "Correct typos automatically is off.\n\n")
                        + "When you finish a word the dictionary doesn't know, it's fixed if one fix is "
                        + "clearly likeliest (Cautious), also on close calls (Balanced), or for nearly any "
                        + "likely fix (Eager). The original stays in the bar, and backspace right after puts "
                        + "it back. Corrections also fix \"THe\" and capitalise days and months. Words "
                        + "you've added or kept are never changed."
                )
            }
        }
        .navigationTitle("Corrections")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The learning switches beyond Learn my words.
struct LearningDetailsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            Section {
                SettingSlider(
                    title: "Uses in a day to learn a likely typo", value: $settings.typoUsesPerDay,
                    spec: KeyboardSettings.typoUsesPerDaySpec, step: 1, unit: .count("uses")
                )
            } header: {
                Text("New words")
            } footer: {
                Text(
                    (settings.learningEnabled ? "" : "Learn my words is off.\n\n")
                        + "A new word is offered after you've used it twice. A word one or two slips away "
                        + "from a common word (\"spaxr\") needs the uses above within 24 hours instead. "
                        + "Tapping Add “word” in the suggestions bar adds one at once."
                )
            }

            Section {
                Toggle("Adapt to my swiping", isOn: $settings.swipeTuningEnabled)
                    .accessibilityIdentifier("adaptToSwipingToggle")
            } footer: {
                Text(
                    "Off by default. When on, the keyboard also keeps the shape of each swipe whose word you kept, the words "
                        + "offered and the one you chose, and uses them to fit swipe ranking to how you "
                        + "swipe, but only when that gets more of your own swipes right. Kept swipes are "
                        + "never backed up; the keyboard's settings show how tuning is doing and delete them."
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
        .navigationTitle("Learning details")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings most people never need.
struct AdvancedSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            Section {
                Toggle("Use the Neural Engine", isOn: $settings.neuralEngineEnabled)
                    .accessibilityIdentifier("neuralEngineToggle")
            } footer: {
                Text(
                    "Lets the swipe model run on the Neural Engine as well as the CPU. Off is faster "
                        + "on current iPhones for this small model, and loads it quicker after a restart."
                )
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}
