import CursiveKeyboardKit
import SwiftUI

/// Public word lists that the personal dictionary's import reads, shown next to the import
/// button, with what each is and its license so people can choose before fetching one.
/// Links open in Safari; their addresses live in `ExternalLinks` (the one file allowed to
/// hold them). Cursive never downloads anything. Kept in step with `docs/dictionaries.md`.
struct WordListSourcesView: View {
    struct Source: Identifiable {
        var name: String
        var about: String
        var license: String
        var format: String
        var search: String
        /// Opens in Safari (see `ExternalLinks`); nil for instructions with no page.
        var link: URL?
        var id: String {
            name
        }
    }

    static let everyday: [Source] = [
        Source(
            name: "FrequencyWords",
            about: String(localized: """
                Word counts from film and TV subtitles: conversational, with slang. 62 languages. \
                Don't download the whole repository (it's huge): open your language's folder, tap its \
                …_50k.txt file, tap Raw, then Share → Save to Files.
                """, bundle: AppStrings.bundle),
            license: "CC BY-SA 4.0",
            format: String(localized: "Frequency list", bundle: AppStrings.bundle),
            search: "hermitdave FrequencyWords",
            link: ExternalLinks.frequencyWords
        ),
        Source(
            name: "HeliBoard dictionaries",
            about: String(localized: """
                The word lists of the HeliBoard and Android (AOSP) keyboards, with frequencies. \
                About 100 languages. Tap the file for your language (main_en_US.combined, main_de.combined…), \
                then long-press Raw → Download Linked File: they're 5–40 MB, too big to open as a page. Each \
                file's .source next to it gives its license.
                """, bundle: AppStrings.bundle),
            license: String(localized: "Varies by list (Apache 2.0, CC BY 4.0, others)", bundle: AppStrings.bundle),
            format: "Android .combined",
            search: "Helium314 aosp-dictionaries",
            link: ExternalLinks.heliBoardDictionaries
        ),
        Source(
            name: "Leipzig Corpora Collection",
            about: String(localized: """
                Word counts from news, web and Wikipedia text in 250+ languages. Import the \
                .tar.gz download as it is: Cursive reads its …-words.txt file.
                """, bundle: AppStrings.bundle),
            license: "CC BY", format: String(localized: "Frequency list", bundle: AppStrings.bundle),
            search: "Leipzig Corpora Collection download",
            link: ExternalLinks.leipzigCorpora
        ),
        Source(
            name: "Wiktionary (Kaikki)",
            about: String(localized: """
                The broadest source of slang and new words, without frequencies. Use a small \
                extract: the full files are gigabytes.
                """, bundle: AppStrings.bundle),
            license: "CC BY-SA 4.0 and GFDL", format: "JSON Lines", search: "Kaikki Wiktionary",
            link: ExternalLinks.kaikki
        ),
        Source(
            name: "SCOWL",
            about: String(localized: """
                Spell-checker word lists in size tiers (where Cursive's own dictionary comes from).
                """, bundle: AppStrings.bundle),
            license: String(localized: "Permissive (MIT-like)", bundle: AppStrings.bundle),
            format: String(localized: "Word list", bundle: AppStrings.bundle),
            search: "SCOWL word list",
            link: ExternalLinks.scowl
        ),
    ]

    static let languages: [Source] = [
        Source(
            name: "Hunspell dictionaries",
            about: String(localized: """
                Spell-checker dictionaries for most languages (index.dic). Base words only, \
                so a frequency list is better for languages with many word endings.
                """, bundle: AppStrings.bundle),
            license: String(localized: "Per language: MIT, BSD, MPL, LGPL, GPL…", bundle: AppStrings.bundle),
            format: "Hunspell .dic",
            search: "wooorm dictionaries",
            link: ExternalLinks.hunspellDictionaries
        ),
    ]

    static let yourOwn: [Source] = [
        Source(
            name: "Gboard",
            about: String(localized: """
                Gboard's settings → Dictionary → Personal dictionary has an Export option. \
                Import the zip it saves.
                """, bundle: AppStrings.bundle),
            license: String(localized: "Your own words", bundle: AppStrings.bundle),
            format: String(localized: "Gboard export", bundle: AppStrings.bundle),
            search: ""
        ),
        Source(
            name: "Mac text replacements",
            about: String(localized: """
                Select entries in System Settings → Keyboard → Text Replacements, drag them to \
                the desktop, and import the .plist. Single-word phrases are read.
                """, bundle: AppStrings.bundle),
            license: String(localized: "Your own words", bundle: AppStrings.bundle),
            format: String(localized: "Property list", bundle: AppStrings.bundle),
            search: ""
        ),
    ]

    var body: some View {
        List {
            Section {
                Text("""
                    Cursive doesn't include or download any of these. Tap a link to open the page in \
                    Safari, save the file, then use Import from Files (compressed .zip, .gz and .tar.gz \
                    files work as they are). \
                    You're responsible for following each list's license. Personal dictionary keeps up \
                    to \(PersonalDictionary.capacity.formatted()) words, the most frequent first; \
                    Dictionary packs compile larger lists without that cap. \
                    Accented letters are swiped as plain ones; other alphabets are skipped.
                    """)
                .foregroundStyle(.secondary)
            }
            Section("Everyday and current English, and many languages") {
                ForEach(Self.everyday) { SourceRow(source: $0) }
            }
            Section("Spell-checker dictionaries") {
                ForEach(Self.languages) { SourceRow(source: $0) }
            }
            Section("Your words from other keyboards") {
                ForEach(Self.yourOwn) { SourceRow(source: $0) }
            }
        }
        .navigationTitle("Word lists")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SourceRow: View {
    let source: WordListSourcesView.Source

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(source.name).font(.headline)
            Text(source.about)
            Text("\(source.format) · \(source.license)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let link = source.link {
                Link(destination: link) {
                    Label("Open in Safari", systemImage: "safari")
                        .font(.footnote)
                }
                .accessibilityHint("Opens \(source.name)'s page in Safari.")
            } else if !source.search.isEmpty {
                Text("Search for: \(source.search)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}
