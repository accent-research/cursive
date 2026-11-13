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
                    Toggle("Suggest words while typing", isOn: $settings.typingSuggestionsEnabled)
                    Toggle("Correct typos automatically", isOn: $settings.autocorrectEnabled)
                    Toggle("Predict the next word", isOn: $settings.predictionsEnabled)
                    Toggle("Double space for period", isOn: $settings.doubleSpacePeriodEnabled)
                    Toggle("Smart punctuation", isOn: $settings.smartPunctuationEnabled)
                    Toggle("Show symbols on keys", isOn: $settings.symbolHintsShown)
                } header: {
                    Text("Typing")
                } footer: {
                    Text(
                        "While you tap out a word, the bar offers completions and fixes for typos; tap "
                            + "one to use it. Correcting typos automatically fixes a word the dictionary "
                            + "doesn't know when you finish it (how sure it must be: Fine-tuning → "
                            + "Corrections). Next-word predictions are worked out from the words before the "
                            + "cursor, on this iPhone, so someone looking at the screen could guess at what "
                            + "you wrote. Swipe alternatives are always shown. Double space for period turns "
                            + "two spaces after a word into a period and a space. Smart punctuation turns -- "
                            + "into —, ... into … and straight quotes into curly ones. Show symbols on keys "
                            + "marks the number or symbol each letter types when held."
                    )
                }

                Section {
                    Toggle("Learn my words", isOn: $settings.learningEnabled)
                        .accessibilityIdentifier("learnMyWordsToggle")
                    NavigationLink {
                        PersonalDictionaryView(dictionary: $dictionary)
                    } label: {
                        LabeledContent("Personal dictionary", value: dictionary.words.count.formatted())
                    }
                    .accessibilityIdentifier("personalDictionaryLink")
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
                    NavigationLink("Keys & long press") { KeysSettingsView(settings: $settings) }
                    NavigationLink("Swipe trail") { SwipeTrailSettingsView(settings: $settings) }
                    NavigationLink {
                        CorrectionsSettingsView(settings: $settings)
                    } label: {
                        LabeledContent(
                            "Corrections",
                            value: settings.autocorrectEnabled ? settings.correctionStrength.title : "Off"
                        )
                    }
                    NavigationLink {
                        LearningDetailsView(settings: $settings)
                    } label: {
                        Text("Learning details")
                    }
                    .accessibilityIdentifier("learningDetailsLink")
                    NavigationLink("Advanced") { AdvancedSettingsView(settings: $settings) }
                } header: {
                    Text("Fine-tuning")
                } footer: {
                    Text(
                        "Key repeat, word delete, hold time, the swipe trail, correction strength, "
                            + "swipe adaptation and backups."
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
            + "to offer new words. It stays on this iPhone; see and edit it in the keyboard's settings "
            + "(the sliders button above the keys), where private mode pauses it. Swipe adaptation and "
            + "backups are under Fine-tuning → Learning details. Delete learned data removes everything "
            + "the keyboard has learned, kept swipes included."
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
