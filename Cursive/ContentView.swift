import CursiveKeyboardKit
import SwiftUI

struct ContentView: View {
    @State private var settings = KeyboardSettings.load()
    @State private var testText = UITestHook.initialText ?? ""
    @FocusState private var isTestFieldFocused: Bool
    @State private var isConfirmingDelete = false
    @State private var deleteRequested = false
    @State private var dictionary = PersonalDictionary.load()
    @State private var themes = ThemeLibrary.load()

    var body: some View {
        NavigationStack {
            Form {
                Section("Turn on the keyboard") {
                    Text("Settings → General → Keyboard → Keyboards → Add New Keyboard… → Cursive")
                    Text("Cursive never asks for Full Access and can't use the network.")
                        .foregroundStyle(.secondary)
                }

                Section("Try it") {
                    TextField("Type here", text: $testText, axis: .vertical)
                        .lineLimit(3 ... 6)
                        .accessibilityIdentifier("tryItField")
                        .focused($isTestFieldFocused)
                }

                Section {
                    themeLink(isDark: false)
                    themeLink(isDark: true)
                } header: {
                    Text("Theme")
                } footer: {
                    Text(
                        "The keyboard follows the iPhone's appearance. Choose the same theme for both "
                            + "to use it all the time. After switching between Light and Dark Mode, the keyboard "
                            + "changes the next time it opens."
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
                    SettingSlider(
                        title: "Space-bar cursor speed", value: $settings.spaceCursorSpeed,
                        spec: KeyboardSettings.spaceCursorSpeedSpec, step: 0.05, unit: .multiplier
                    )
                    Toggle("Show symbols on keys", isOn: $settings.symbolHintsShown)
                } header: {
                    Text("Long press")
                } footer: {
                    Text(
                        "Holding a key opens its pop-up after the hold time. Each letter's pop-up starts "
                            + "with a number or symbol (q–p are 1–0), already chosen, so hold and let go to "
                            + "type it; accents follow. Show symbols on keys marks each letter's symbol in its "
                            + "corner. Dragging the space bar, or holding it, moves the cursor left and right."
                    )
                }

                SwipeTrailSection(settings: $settings)

                Section {
                    Toggle("Suggest words while typing", isOn: $settings.typingSuggestionsEnabled)
                    Toggle("Correct typos automatically", isOn: $settings.autocorrectEnabled)
                    Picker("Correction strength", selection: $settings.correctionStrength) {
                        ForEach(CorrectionStrength.allCases, id: \.self) { strength in
                            Text(strength.title).tag(strength)
                        }
                    }
                    .disabled(!settings.autocorrectEnabled)
                    Toggle("Predict the next word", isOn: $settings.predictionsEnabled)
                    Toggle("Double space for period", isOn: $settings.doubleSpacePeriodEnabled)
                    Toggle("Smart punctuation", isOn: $settings.smartPunctuationEnabled)
                } header: {
                    Text("Suggestions")
                } footer: {
                    Text(
                        "While you tap out a word, the bar offers completions and fixes for typos; tap "
                            + "one to use it. Correcting typos automatically fixes a word the dictionary "
                            + "doesn't know when you finish it, if one fix is clearly likeliest (Cautious), also "
                            + "close calls (Balanced), or nearly any likely fix (Eager); the original "
                            + "stays in the bar, and backspace right after puts it back. It also fixes \"THe\" "
                            + "and capitalises days and months. Words you've added or kept are never changed. "
                            + "Next-word predictions are worked out from the words before the cursor, on this "
                            + "iPhone, so someone looking at the screen could guess at what you wrote. Swipe "
                            + "alternatives are always shown. Double space for period turns two spaces after a "
                            + "word (or after a closing bracket or quote) into a period and a space. Smart "
                            + "punctuation turns -- into —, ... into … and straight quotes into curly ones, except "
                            + "where an app or website turns it off for its field."
                    )
                }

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
                    Toggle("Learn my words", isOn: $settings.learningEnabled)
                        .accessibilityIdentifier("learnMyWordsToggle")
                    SettingSlider(
                        title: "Uses in a day to learn a likely typo", value: $settings.typoUsesPerDay,
                        spec: KeyboardSettings.typoUsesPerDaySpec, step: 1, unit: .count("uses")
                    )
                    .disabled(!settings.learningEnabled)
                    Toggle("Adapt to my swiping", isOn: $settings.swipeTuningEnabled)
                        .disabled(!settings.learningEnabled)
                        .accessibilityIdentifier("adaptToSwipingToggle")
                    Toggle("Include in device backups", isOn: $settings.learnedDataInBackups)
                        .disabled(!settings.learningEnabled)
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
                        Text("This can't be undone. Your settings stay as they are.")
                    }
                } header: {
                    Text("Learning")
                } footer: {
                    Text(learningFooter)
                }

                Section {
                    Toggle("Cursive swipe model", isOn: $settings.coreMLEncoderEnabled)
                        .accessibilityIdentifier("coreMLEncoderToggle")
                    Toggle("Cursive context model", isOn: $settings.ngramContextEnabled)
                        .accessibilityIdentifier("ngramContextToggle")
                } header: {
                    Text("Experimental")
                } footer: {
                    Text(
                        "Cursive's own models in place of FUTO's: the swipe model reads the path, the "
                            + "context model ranks words by the ones before them (built from web text). "
                            + "\"Adapt to my swiping\" pauses while either is on."
                    )
                }

                Section {
                    Button("Reset to defaults") {
                        settings = .defaults
                    }
                    .disabled(settings == .defaults)
                } footer: {
                    Text(
                        "Changes apply the next time the keyboard opens. The key click follows "
                            + "Settings → Sounds & Haptics → Keyboard Feedback → Sound."
                    )
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        LabeledContent("About", value: BuildInfo.version)
                    }
                    .accessibilityIdentifier("aboutLink")
                }
            }
            .navigationTitle("Cursive")
        }
        .onAppear {
            // Settings saved before the shared file existed reach the keyboard too.
            KeyboardSettings.writeSharedFile()
            // UI tests start with the cursor at the end of their preset text.
            if UITestHook.isActive {
                isTestFieldFocused = true
            }
        }
        .onChange(of: dictionary) { _, newValue in
            // The keyboard re-reads the file when its date changes.
            try? newValue.save()
        }
        .onChange(of: themes) { _, newValue in
            newValue.save()
            KeyboardSettings.writeSharedFile()
        }
        .onChange(of: settings) { _, newValue in
            newValue.save()
            KeyboardSettings.writeSharedFile()
        }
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

    private var learningFooter: String {
        var text = "The keyboard learns which words you use, and nothing else, to rank suggestions and "
            + "to offer new words after you've used them twice. A word one or two slips away from a "
            + "common word (\"spaxr\") needs the uses above within 24 hours instead, and tapping "
            + "Add “word” in the suggestions bar adds one at once. It stays on this iPhone; see and "
            + "edit it in the keyboard's settings (the sliders button above the keys), where "
            + "private mode pauses it. Backups: off keeps it out of iPhone backups; on lets an "
            + "encrypted backup carry it to a new phone."
            + "\n\nAdapt to my swiping (off by default) also keeps the shape of each swipe whose word you "
            + "kept, the words offered and the one you chose, and uses them to fit swipe ranking to how "
            + "you swipe, but only when that gets more of your own swipes right. Kept swipes are never "
            + "backed up; the keyboard's settings show how tuning is doing and delete them. "
            + "Delete learned data removes both."
        if deleteRequested {
            text += "\n\nDeletion requested: the keyboard deletes its learned data the next time it opens."
        }
        return text
    }
}

/// A labeled slider for one numeric setting, showing its current value.
struct SettingSlider: View {
    enum Unit {
        case seconds
        case perSecond(String)
        case perSecondSquared
        case multiplier
        case count(String)
        case points
        case percent
    }

    let title: String
    @Binding var value: Double
    let spec: NumericSettingSpec
    let step: Double
    let unit: Unit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                Text(formatted)
                    .monospacedDigit()
            }
            Slider(value: $value, in: spec.range, step: step)
        }
    }

    private var formatted: String {
        switch unit {
        case .seconds:
            "\(value.formatted(.number.precision(.fractionLength(2)))) s"
        case let .perSecond(noun):
            "\(Int(value.rounded())) \(noun)/s"
        case .perSecondSquared:
            "+\(Int(value.rounded())) words/s each second"
        case .multiplier:
            "\(value.formatted(.number.precision(.fractionLength(2))))×"
        case let .count(noun):
            "\(Int(value.rounded())) \(noun)"
        case .points:
            "\(Int(value.rounded())) pt"
        case .percent:
            "\(Int((value * 100).rounded()))%"
        }
    }
}

/// Lets UI tests set keyboard settings and the test text through launch arguments.
/// Debug builds only. Pass `-CursiveUITest YES`, any settings keys (for example
/// `-keyRepeatRate 40`), and optionally `-CursiveUITestText "…"`.
enum UITestHook {
    static var isActive: Bool {
        #if DEBUG
            UserDefaults.standard.bool(forKey: "CursiveUITest")
        #else
            false
        #endif
    }

    static var initialText: String? {
        isActive ? UserDefaults.standard.string(forKey: "CursiveUITestText") : nil
    }

    /// Applies settings from the launch arguments (unset keys get defaults) and saves them
    /// to the App Group so the keyboard sees them.
    static func applySettings() {
        guard isActive else { return }
        KeyboardSettings.load(from: .standard).save()
        KeyboardSettings.writeSharedFile()
    }
}

#Preview {
    ContentView()
}

/// The swipe trail's look (see `SwipeTrailView`).
struct SwipeTrailSection: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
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
                    + "the finger; the line narrows to nothing behind it over the fade time. Touch points marks each position iOS reported for your finger, to show how "
                    + "finely a swipe is followed."
            )
        }
    }
}
