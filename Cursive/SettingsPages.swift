import CursiveKeyboardKit
import SwiftUI
import UniformTypeIdentifiers

// One page per settings area, opened from the main screen (`docs/design-notes.md` → item 15).
// Each page keeps a setting's fine details next to it. They edit the main screen's state, which
// saves it.

/// The keyboard's theme for Light and Dark Mode.
struct ThemeSettingsView: View {
    @Binding var themes: ThemeLibrary
    var settings: KeyboardSettings = .load()

    var body: some View {
        Form {
            Section {
                themeLink(isDark: false)
                themeLink(isDark: true)
            } footer: {
                Text("""
                    The keyboard follows the iPhone's appearance. Choose the same theme for both \
                    to use it all the time. After switching between Light and Dark Mode, the keyboard \
                    changes the next time it opens.
                    """)
            }
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func themeLink(isDark: Bool) -> some View {
        NavigationLink {
            ThemePickerView(library: $themes, isDark: isDark, settings: settings)
        } label: {
            HStack(spacing: 12) {
                ThemeSwatch(theme: themes.theme(isDark: isDark))
                LabeledContent(
                    isDark ? LocalizedStringKey("Dark Mode") : LocalizedStringKey("Light Mode"),
                    value: themes.theme(isDark: isDark).displayName
                )
            }
        }
        .accessibilityIdentifier(isDark ? "darkThemeLink" : "lightThemeLink")
    }
}

/// Suggestions, corrections and punctuation.
struct TypingSettingsView: View {
    @Binding var settings: KeyboardSettings
    @State private var cleanLinkStatus: String?

    var body: some View {
        Form {
            Section {
                Toggle("Suggest words while typing", isOn: $settings.typingSuggestionsEnabled)
                Toggle("Predict the next word", isOn: $settings.predictionsEnabled)
            } header: {
                Text("Suggestions")
            } footer: {
                Text("""
                    While you tap out a word, the bar offers completions and fixes for typos; tap one \
                    to use it. Next-word predictions are worked out from the words before the cursor, \
                    on this \(UIDevice.current.model), so someone looking at the screen could guess \
                    at what you wrote. Swipe alternatives are always shown.
                    """)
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
                Text("""
                    When you finish a word the dictionary doesn't know, it's fixed if one fix is clearly \
                    likeliest (Cautious), also on close calls (Balanced), or for nearly any likely fix \
                    (Eager). The original stays in the bar, and backspace right after puts it back. \
                    It also fixes "THe" and capitalises days and months. Words you've added or kept \
                    are never changed. Two swiped words in a row are also read together: the second can \
                    change the first ("in sorry" → "I'm sorry") when the pair is clearly likelier, \
                    more readily the stronger the setting; backspace right after puts both back.
                    """)
            }

            Section {
                Toggle("Double space for period", isOn: $settings.doubleSpacePeriodEnabled)
                Toggle("Smart punctuation", isOn: $settings.smartPunctuationEnabled)
            } header: {
                Text("Punctuation")
            } footer: {
                Text("""
                    Double space for period turns two spaces after a word (or after a closing bracket or \
                    quote) into a period and a space. Smart punctuation turns -- into —, ... into … and \
                    straight quotes into curly ones, except where an app or website turns it off for \
                    its field.
                    """)
            }

            Section {
                Button {
                    cleanClipboard()
                } label: {
                    Label("Clean copied link", systemImage: "link")
                }
                .accessibilityIdentifier("cleanCopiedLinkButton")
                if let cleanLinkStatus {
                    Text(cleanLinkStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Links")
            } footer: {
                Text("""
                    Offers Clean link in the suggestions bar after you paste or type a web link with \
                    tracking parameters (such as YouTube or Amazon links). For apps like Messages that \
                    turn pasted links into previews right away, choose Copy Clean Link in the Share sheet \
                    or use Clean Clipboard Link in Shortcuts.
                    """)
            }
        }
        .navigationTitle("Typing")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func cleanClipboard() {
        let pasteboard = UIPasteboard.general
        let urls = pasteboard.urls ?? (pasteboard.url.map { [$0] } ?? [])
        let texts = pasteboard.strings ?? (pasteboard.string.map { [$0] } ?? [])
        guard let result = URLCleaner.cleanSharePayload(urls: urls, texts: texts) else {
            cleanLinkStatus = String(localized: "No link on clipboard", bundle: AppStrings.bundle)
            return
        }
        if let singleURL = result.singleURL {
            pasteboard.items = [
                [
                    UTType.url.identifier: singleURL,
                    UTType.utf8PlainText.identifier: result.text,
                ],
            ]
        } else {
            pasteboard.string = result.text
        }
        cleanLinkStatus = result.removedCount > 0
            ? String(localized: "Copied clean link", bundle: AppStrings.bundle)
            : String(localized: "Copied link (already clean)", bundle: AppStrings.bundle)
    }
}
