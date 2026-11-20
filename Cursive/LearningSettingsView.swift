import CursiveKeyboardKit
import SwiftUI

/// Learned words, backups, the personal dictionary and deleting what was learned.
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
                        + "to offer new words. It stays on this \(UIDevice.current.model); see and edit it "
                        + "in the keyboard's settings (the sliders button above the keys), where private "
                        + "mode pauses it."
                )
            }

            Group {
                Section {
                    Toggle("Learn word pairs", isOn: $settings.learnPhrases)
                        .accessibilityIdentifier("learnWordPairsToggle")
                } footer: {
                    Text(
                        "Also learns which word you use after which (\"see you\", \"on my way\"), to "
                            + "predict your next word and rank swipes and corrections your way. A pair counts "
                            + "once you've used it \(LearnedPhrases.minimumUses) times. Pairs say more about "
                            + "what you write than single words, so this is off unless you turn it on. Kept "
                            + "with your learned words, deleted with them."
                    )
                }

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
                    Toggle("Include in device backups", isOn: $settings.learnedDataInBackups)
                } footer: {
                    Text(
                        "Off keeps learned words out of \(UIDevice.current.model) backups; on lets an "
                            + "encrypted backup carry them to a new phone."
                    )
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
                Text(
                    "Suggests slurs, or slurs and profanity, less: they lose close calls with ordinary "
                        + "words and are never an automatic correction. Nothing is removed: a word swiped "
                        + "clearly still comes up, and one you use is suggested as usual again. Word list: "
                        + "LDNOOBW (see About)."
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
                        : "Removes learned words and the words you asked to see less of. Your personal "
                        + "dictionary stays."
                )
            }
        }
        .navigationTitle("Learning")
        .navigationBarTitleDisplayMode(.inline)
    }
}
