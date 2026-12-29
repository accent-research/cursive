import CursiveKeyboardKit
import SwiftUI

/// Learned words, backups, the personal dictionary and deleting what was learned.
struct LearningSettingsView: View {
    @Binding var settings: KeyboardSettings
    @Binding var dictionary: PersonalDictionary
    @Binding var dictionaryPacks: [DictionaryPack]
    @Binding var deleteRequested: Bool
    var wordListLock: WordListLockController
    @State private var isConfirmingDelete = false
    @State private var isConfirmingBackups = false

    static var backupRisk: String {
        String(localized: """
            Your learned words, and word pairs if you learn them, say a lot about what you write. Without \
            Advanced Data Protection, Apple can read iCloud backups, for example when required by law; a \
            computer backup without Encrypt local backup can be read by anyone with the computer. Turn this \
            on only if your backups use Advanced Data Protection or an encrypted computer backup.
            """, bundle: AppStrings.bundle)
    }

    /// Turning backups on asks first (`backupRisk`); turning them off doesn't.
    private var backupsBinding: Binding<Bool> {
        Binding(
            get: { settings.learnedDataInBackups },
            set: { isOn in
                if isOn {
                    isConfirmingBackups = true
                } else {
                    settings.learnedDataInBackups = false
                }
            }
        )
    }

    private var lockWordListsBinding: Binding<Bool> {
        Binding(
            get: { settings.lockWordLists },
            set: { newValue in
                Task { @MainActor in
                    if let updated = await wordListLock.authorizeLockChange(newValue, settings: settings) {
                        settings.lockWordLists = updated
                    }
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Learn my words", isOn: $settings.learningEnabled)
                    .accessibilityIdentifier("learnMyWordsToggle")
            } footer: {
                Text("""
                    The keyboard learns which words you use, and nothing else, to rank suggestions and \
                    to offer new words. It stays on this \(UIDevice.current.model); see and edit it \
                    in the keyboard's settings (the sliders button above the keys), where private \
                    mode pauses it.
                    """)
            }

            Group {
                Section {
                    Toggle("Learn word pairs", isOn: $settings.learnPhrases)
                        .accessibilityIdentifier("learnWordPairsToggle")
                } footer: {
                    Text("""
                        Also learns which word you use after which ("see you", "on my way"), to \
                        predict your next word and rank swipes and corrections your way. A pair counts \
                        once you've used it \(LearnedPhrases.minimumUses) times. Pairs say more about \
                        what you write than single words, so this is off unless you turn it on. Kept \
                        with your learned words, deleted with them.
                        """)
                }

                Section {
                    SettingSlider(
                        title: "Uses in a day to learn a likely typo", value: $settings.typoUsesPerDay,
                        spec: KeyboardSettings.typoUsesPerDaySpec, step: 1, unit: .uses
                    )
                } header: {
                    Text("New words")
                } footer: {
                    Text("""
                        A new word is offered after you've used it twice. A word one or two slips away \
                        from a common word ("spaxr") needs the uses above within 24 hours instead. \
                        Tapping Add “word” in the suggestions bar adds one at once.
                        """)
                }

                Section {
                    Toggle("Include in device backups", isOn: backupsBinding)
                        .accessibilityIdentifier("learnedDataInBackupsToggle")
                        .alert("Include learned data in backups?", isPresented: $isConfirmingBackups) {
                            Button("Include in Backups") { settings.learnedDataInBackups = true }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(Self.backupRisk)
                        }
                } footer: {
                    Text("""
                        Off (recommended) keeps learned words, word pairs and recent emoji on this \
                        \(UIDevice.current.model) only. On puts them in its backups so they move to a \
                        new one. Privacy risk: iCloud Backup is end-to-end encrypted only with Advanced \
                        Data Protection on (Settings → your name → iCloud). Without it, Apple holds the \
                        keys and can read your backups, for example when required by law. A backup on a \
                        computer is encrypted only with Encrypt local backup on.
                        """)
                }
            }
            .disabled(!settings.learningEnabled)

            Section {
                Picker("Offensive words", selection: $settings.offensiveWords) {
                    ForEach(OffensiveWordSetting.allCases, id: \.self) { setting in
                        Text(setting.title).tag(setting)
                    }
                }
                .accessibilityIdentifier("offensiveWordsPicker")
            } footer: {
                Text("""
                    Slurs less (default) and Slurs and profanity less rank those words lower so they lose close \
                    calls with ordinary words and are never an automatic correction; Unfiltered scores every \
                    word normally. Nothing is ever removed: a word swiped clearly still comes up, and one you \
                    use is suggested normally again. Word list: LDNOOBW (see About).
                    """)
            }

            Section {
                Toggle("Lock word lists", isOn: lockWordListsBinding)
                    .accessibilityIdentifier("lockWordListsToggle")
            } footer: {
                Text("""
                    Requires Face ID, Touch ID, or your device passcode to view, search, or export \
                    learned words in the keyboard and your personal dictionary here. Swiping and \
                    predictions still use your words unless Private mode is on.
                    """)
            }

            Section {
                NavigationLink {
                    PersonalDictionaryView(
                        dictionary: $dictionary,
                        isLocked: wordListLock.isLocked(settings: settings),
                        onUnlock: { await wordListLock.unlockWordLists() }
                    )
                } label: {
                    if wordListLock.isLocked(settings: settings) {
                        LabeledContent("Personal dictionary") {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Locked")
                        }
                    } else {
                        LabeledContent("Personal dictionary", value: dictionary.words.count.formatted())
                    }
                }
                .accessibilityIdentifier("personalDictionaryLink")
                NavigationLink {
                    DictionaryPacksView(packs: $dictionaryPacks)
                } label: {
                    let active = dictionaryPacks.count { $0.isEnabled }
                    LabeledContent(
                        "Dictionary packs",
                        value: dictionaryPacks.isEmpty ? "0" : "\(active)/\(dictionaryPacks.count)"
                    )
                }
                .accessibilityIdentifier("dictionaryPacksLink")
            } footer: {
                Text("""
                    Words you add on purpose, or import from a file: always swipeable, never \
                    corrected. Dictionary packs compile large word lists from Files with no \
                    10,000-word limit. Export personal words to move them to another phone.
                    """)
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
                if deleteRequested {
                    Text("Deletion requested: the keyboard deletes its learned data the next time it opens.")
                } else {
                    Text("""
                        Removes learned words and the words you asked to see less of. Your personal \
                        dictionary stays.
                        """)
                }
            }
        }
        .navigationTitle("Learning")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "Passcode required",
            isPresented: Binding(
                get: { wordListLock.alertMessage != nil },
                set: { if !$0 { wordListLock.alertMessage = nil } }
            )
        ) {
            Button("OK") { wordListLock.alertMessage = nil }
        } message: {
            Text(wordListLock.alertMessage ?? "")
        }
    }
}
