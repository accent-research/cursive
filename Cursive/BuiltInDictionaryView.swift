import CursiveKeyboardKit
import SwiftUI

/// The built-in dictionary, read-only and searchable (user, 2026-11-14), so a word can be
/// looked up before adding it to the personal dictionary. Read from the keyboard's bundle,
/// where the lexicon ships; nothing is copied.
struct BuiltInDictionaryView: View {
    @State private var list: BuiltInWordList?
    @State private var search = ""
    @State private var shown: [String] = []

    var body: some View {
        List {
            Section {
            } footer: {
                Text(
                    "The words Cursive knows out of the box: all swipeable, and the ones typing is "
                        + "corrected to. Search ignores capitals, accents, apostrophes and hyphens, so "
                        + "“dont” finds “don't”. A word that isn't here can go in your personal dictionary."
                )
            }
            if let list {
                Section {
                    ForEach(shown, id: \.self) { word in
                        Text(word)
                    }
                } header: {
                    Text(search.isEmpty
                        ? PersonalDictionaryView.words(list.words.count)
                        : "\(PersonalDictionaryView.words(shown.count)) found")
                }
            }
        }
        .overlay {
            if list == nil {
                ProgressView("Reading the dictionary…")
            } else if !search.isEmpty, shown.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle("Built-in dictionary")
        .searchable(text: $search, prompt: "Find a word")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .task {
            guard list == nil else { return }
            let loaded = await Task.detached(priority: .userInitiated) { Self.load() }.value
            list = loaded
            shown = loaded?.matches(search) ?? []
        }
        .task(id: search) {
            guard let list else { return }
            let query = search
            let found = await Task.detached(priority: .userInitiated) { list.matches(query) }.value
            if !Task.isCancelled {
                shown = found
            }
        }
    }

    /// The lexicon inside the keyboard extension's bundle.
    nonisolated static func load() -> BuiltInWordList? {
        guard let url = Bundle.main.builtInPlugInsURL?
            .appending(path: "CursiveKeyboard.appex/en-US.lexicon"),
            let lexicon = Lexicon(contentsOf: url)
        else { return nil }
        return BuiltInWordList(lexicon: lexicon)
    }
}
