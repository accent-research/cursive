import CursiveKeyboardKit
import SwiftUI

/// The main screen: setup, a test field, and one row per settings area. Every control lives on its
/// area's page (`SettingsPages.swift`), next to the settings it belongs with.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = KeyboardSettings.load()
    @State private var testText = UITestHook.initialText ?? ""
    @FocusState private var isTestFieldFocused: Bool
    /// The keys Try it asks for, to try the number pad (user, 2026-11-26).
    @State private var tryItKeys = UITestHook.keyboardType
    /// Where Try it ends on screen, to scroll it out from behind the keyboard.
    @State private var tryItBottom: CGFloat = 0
    private static let tryItRow = "tryIt"
    @State private var deleteRequested = false
    @State private var isConfirmingReset = false
    @State private var dictionary = PersonalDictionary.load()
    @State private var dictionaryPacks = DictionaryPackStore.loadPacks()
    @State private var themes = ThemeLibrary.load()
    @State private var languagePackManager = LanguagePackManager()
    @State private var wordListLock = WordListLockController()

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                Form {
                    Section {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            Button {
                                UIApplication.shared.open(url)
                            } label: {
                                Label("Open Cursive in Settings", systemImage: "gear")
                            }
                            .accessibilityIdentifier("openSettingsButton")
                        }
                        Text("""
                            Tap Keyboards and turn on Cursive, or open Settings → General → Keyboard → \
                            Keyboards → Add New Keyboard… → Cursive.
                            """)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    } header: {
                        Text("Turn on the keyboard")
                    } footer: {
                        Text("Cursive never asks for Full Access, so iOS blocks the keyboard from the network.")
                    }

                    Section {
                        TextField("Type here", text: $testText, axis: .vertical)
                            .lineLimit(3 ... 6)
                            .accessibilityIdentifier("tryItField")
                            .keyboardType(tryItKeys)
                            .focused($isTestFieldFocused)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                                tryItBottom = $0
                            }
                        Picker("Keys", selection: $tryItKeys) {
                            Text("Letters").tag(UIKeyboardType.default)
                            Text("Number pad").tag(UIKeyboardType.numberPad)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("tryItKeysPicker")
                        .onChange(of: tryItKeys) {
                            // The keyboard picks up a field's new type when it comes up again.
                            isTestFieldFocused = false
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(350))
                                isTestFieldFocused = true
                            }
                        }
                    } header: {
                        Text("Try it")
                    } footer: {
                        Text("""
                            Slide from a word's first letter up into the suggestions bar to capitalize it, \
                            or loop above the keys for ALL CAPS.
                            """)
                    }
                    .id(Self.tryItRow)

                    Section {
                        NavigationLink {
                            ThemeSettingsView(themes: $themes, settings: settings)
                        } label: {
                            Label("Theme", systemImage: "paintpalette")
                        }
                        .accessibilityIdentifier("themeLink")
                        NavigationLink {
                            TypingSettingsView(settings: $settings)
                        } label: {
                            Label("Typing", systemImage: "text.cursor")
                        }
                        NavigationLink {
                            LanguagesSettingsView(settings: $settings, manager: languagePackManager)
                        } label: {
                            LabeledContent {
                                Text(settings.primaryLanguage.title)
                            } label: {
                                Label("Languages", systemImage: "globe")
                            }
                        }
                        .accessibilityIdentifier("languagesLink")
                        NavigationLink {
                            KeysSettingsView(settings: $settings)
                        } label: {
                            Label("Keys", systemImage: "keyboard")
                        }
                        NavigationLink {
                            SwipingSettingsView(settings: $settings)
                        } label: {
                            Label("Swiping", systemImage: "scribble")
                        }
                        NavigationLink {
                            LearningSettingsView(
                                settings: $settings, dictionary: $dictionary,
                                dictionaryPacks: $dictionaryPacks, deleteRequested: $deleteRequested,
                                wordListLock: wordListLock
                            )
                        } label: {
                            LabeledContent {
                                Text(settings.learningEnabled ? "On" : "Off")
                            } label: {
                                Label("Learning", systemImage: "brain")
                            }
                        }
                        .accessibilityIdentifier("learningLink")
                    } header: {
                        Text("Settings")
                    } footer: {
                        Text("Changes apply the next time the keyboard opens.")
                    }

                    Section {
                        NavigationLink {
                            LayoutLearningView(settings: $settings)
                        } label: {
                            Label("Practice swiping", systemImage: "graduationcap")
                        }
                        .accessibilityIdentifier("learnLayoutLink")
                        NavigationLink {
                            SwipeUpTutorialView(settings: $settings)
                        } label: {
                            Label("Swipe up to capitalize", systemImage: "arrow.up.to.line")
                        }
                        .accessibilityIdentifier("swipeUpTutorialLink")
                    } footer: {
                        Text("""
                            Timed practice levels on QWERTY, KASROZ, and ClearFlow (English), plus an interactive \
                            guide to capitalizing words by swiping up into the suggestions bar.
                            """)
                    }

                    // Under the settings it resets, in its own section so it isn't tapped by mistake.
                    Section {
                        Button("Reset settings to defaults", role: .destructive) {
                            isConfirmingReset = true
                        }
                        .disabled(settings == .defaults)
                        .confirmationDialog(
                            "Reset all settings to their defaults?", isPresented: $isConfirmingReset,
                            titleVisibility: .visible
                        ) {
                            Button("Reset settings", role: .destructive) {
                                Task { @MainActor in
                                    if await wordListLock.authorizeSettingsReset(settings: settings) {
                                        settings = .defaults
                                    }
                                }
                            }
                        } message: {
                            Text("Themes, your dictionary and learned data stay as they are.")
                        }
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
                // Try it stays in view (2026-11-19: on the iPhone Duo's outer screen the keyboard
                // covered it). SwiftUI scrolls a focused field only until its top shows; when the
                // keyboard still covers its bottom, it goes to the top of the page.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
                    guard isTestFieldFocused,
                          let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                          tryItBottom > frame.minY
                    else { return }
                    withAnimation { scroller.scrollTo(Self.tryItRow, anchor: .top) }
                }
            }
        }
        .onAppear {
            // Settings saved before the shared file existed reach the keyboard too.
            KeyboardSettings.writeSharedFile()
            SystemAccessibility.syncCurrent()
            // A practice the app didn't get to finish: the user's layout back, no hint left.
            KeyboardLending.restoreLeftOver(&settings)
            // UI tests start with the cursor at the end of their preset text.
            if UITestHook.isActive, UITestHook.autoFocusTryIt {
                isTestFieldFocused = true
                // iOS 18 ignores focus set while the first view appears (2026-11-22: the
                // keyboard never came up in the UI tests): again once it's on screen.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    isTestFieldFocused = true
                }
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
            KeyboardKitStrings.setActiveLanguage(newValue.primaryLanguage)
            newValue.save()
            KeyboardSettings.writeSharedFile()
        }
        .environment(
            \.locale,
            (UITestHook.isActive
                ? settings.primaryLanguage
                : KeyboardSettings.effectiveUILanguage(settings: settings)).uiLocale
        )
        .languagePackUpdatePrompt(settings: $settings, manager: languagePackManager)
        .onChange(of: scenePhase) { _, phase in
            wordListLock.handleScenePhase(phase)
            if phase == .active {
                SystemAccessibility.syncCurrent()
            }
        }
        .task {
            let tokens = SystemAccessibility.changeNotifications.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { _ = SystemAccessibility.syncCurrent() }
                }
            }
            defer { tokens.forEach(NotificationCenter.default.removeObserver) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
}

/// A labeled slider for one numeric setting, showing its current value.
struct SettingSlider: View {
    enum Unit {
        case seconds
        case lettersPerSecond
        case wordsPerSecond
        case perSecondSquared
        case multiplier
        case uses
        case points
        case percent
        case keyWidths
    }

    let title: LocalizedStringKey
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
            let amount = value.formatted(.number.precision(.fractionLength(2)))
            return String(localized: "\(amount) s", bundle: AppStrings.bundle)
        case .lettersPerSecond:
            return String(localized: "\(Int(value.rounded())) letters/s", bundle: AppStrings.bundle)
        case .wordsPerSecond:
            return String(localized: "\(Int(value.rounded())) words/s", bundle: AppStrings.bundle)
        case .perSecondSquared:
            return String(localized: "+\(Int(value.rounded())) words/s each second", bundle: AppStrings.bundle)
        case .multiplier:
            let amount = value.formatted(.number.precision(.fractionLength(2)))
            return String(localized: "\(amount)×", bundle: AppStrings.bundle)
        case .uses:
            return String(localized: "\(Int(value.rounded())) uses", bundle: AppStrings.bundle)
        case .points:
            return String(localized: "\(Int(value.rounded())) pt", bundle: AppStrings.bundle)
        case .percent:
            return String(localized: "\(Int((value * 100).rounded()))%", bundle: AppStrings.bundle)
        case .keyWidths:
            let amount = value.formatted(.number.precision(.fractionLength(1)))
            return String(localized: "\(amount) keys", bundle: AppStrings.bundle)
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

    /// Settings-only UI tests can pass `-CursiveUITestNoFocus YES` so `tryItField` stays unfocused.
    static var autoFocusTryIt: Bool {
        !UserDefaults.standard.bool(forKey: "CursiveUITestNoFocus")
    }

    static var initialText: String? {
        isActive ? UserDefaults.standard.string(forKey: "CursiveUITestText") : nil
    }

    /// The Try it field's keyboard type (`-CursiveUITestKeyboardType numberPad`, for checking which
    /// field types iOS gives Cursive; 2026-11-26).
    static var keyboardType: UIKeyboardType {
        guard isActive, let name = UserDefaults.standard.string(forKey: "CursiveUITestKeyboardType") else {
            return .default
        }
        let types: [String: UIKeyboardType] = [
            "asciiCapable": .asciiCapable, "numbersAndPunctuation": .numbersAndPunctuation, "URL": .URL,
            "numberPad": .numberPad, "phonePad": .phonePad, "namePhonePad": .namePhonePad,
            "emailAddress": .emailAddress, "decimalPad": .decimalPad, "twitter": .twitter,
            "webSearch": .webSearch, "asciiCapableNumberPad": .asciiCapableNumberPad,
        ]
        return types[name] ?? .default
    }

    /// A search to start the Built-in dictionary with (`-CursiveUITestSearch "…"`, for the App
    /// Store shots).
    static var initialSearch: String {
        isActive ? UserDefaults.standard.string(forKey: "CursiveUITestSearch") ?? "" : ""
    }

    /// Applies settings from the launch arguments (unset keys get defaults) and saves them
    /// to the App Group so the keyboard sees them.
    static func applySettings() {
        guard isActive else { return }
        KeyboardSettings.load(from: .standard).save()
        if UserDefaults.standard.bool(forKey: "CursiveUITestResetThemes") {
            ThemeLibrary().save()
        }
        KeyboardSettings.writeSharedFile()
    }
}

#Preview {
    ContentView()
}
