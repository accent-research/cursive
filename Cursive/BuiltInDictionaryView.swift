import CursiveKeyboardKit
import SwiftUI

/// The built-in dictionary, searchable (user, 2026-11-14), so a word can be looked up before
/// adding it to the personal dictionary. Swipe a word to rank it down or turn it off (saved
/// as `DictionaryChanges` in the App Group for the keyboard). The word list is read from the
/// keyboard's bundle, where the lexicon ships; nothing is copied.
struct BuiltInDictionaryView: View {
    @State private var list: BuiltInWordList?
    @State private var search = UITestHook.initialSearch
    @State private var shown: [String] = []
    @State private var changes = DictionaryChanges.load()
    @State private var onlyChanged = false
    @State private var isConfirmingRestore = false
    @State private var saveError: String?

    var body: some View {
        List {
            Section {
                Toggle("Only changed words", isOn: $onlyChanged)
                    .disabled(changes.isEmpty && !onlyChanged)
                Button("Restore all words", systemImage: "arrow.uturn.backward", role: .destructive) {
                    isConfirmingRestore = true
                }
                .disabled(changes.isEmpty)
            } footer: {
                Text("""
                    The words Cursive knows out of the box: all swipeable, and the ones typing is \
                    corrected to. Swipe left on a word to suggest it less (ranked below other \
                    words, still swipeable) or turn it off (never swiped, suggested or corrected \
                    to); swipe right to restore it. Search ignores capitals, accents, apostrophes \
                    and hyphens, so “dont” finds “don't”. A word that isn't here can go in your \
                    personal dictionary.
                    """)
            }
            if list != nil {
                Section {
                    ForEach(visible, id: \.self) { word in
                        row(word)
                    }
                } header: {
                    Text(header)
                }
            }
        }
        .overlay {
            if list == nil {
                ProgressView("Reading the dictionary…")
            } else if visible.isEmpty, !search.isEmpty || onlyChanged {
                ContentUnavailableView(
                    onlyChanged && search.isEmpty ? "No changed words" : "No results",
                    systemImage: "magnifyingglass"
                )
            }
        }
        .navigationTitle("Built-in dictionary")
        .searchable(text: $search, prompt: "Find a word")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .confirmationDialog(
            "Restore all \(changes.changes.count) changed words?", isPresented: $isConfirmingRestore,
            titleVisibility: .visible
        ) {
            Button("Restore all words", role: .destructive) {
                update { $0 = DictionaryChanges() }
            }
        } message: {
            Text("Words suggested less or turned off here go back to normal.")
        }
        .alert(
            "Built-in dictionary",
            isPresented: Binding(get: { saveError != nil }, set: {
                if !$0 {
                    saveError = nil
                }
            })
        ) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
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

    private var visible: [String] {
        onlyChanged ? shown.filter { changes[$0] != nil } : shown
    }

    private var header: String {
        let count = PersonalDictionaryView.words(visible.count)
        if onlyChanged {
            return search.isEmpty
                ? String(localized: "\(count) changed", bundle: AppStrings.bundle)
                : String(localized: "\(count) changed, found", bundle: AppStrings.bundle)
        }
        return search.isEmpty ? count : String(localized: "\(count) found", bundle: AppStrings.bundle)
    }

    private func row(_ word: String) -> some View {
        let change = changes[word]
        return LabeledContent {
            switch change {
            case .less: Text("Suggested less")
            case .off: Text("Off")
            case nil: EmptyView()
            }
        } label: {
            Text(word)
                .foregroundStyle(change == .off ? .secondary : .primary)
                .strikethrough(change == .off)
        }
        .swipeActions(edge: .trailing) {
            if change != .off {
                Button("Turn off", systemImage: "nosign") { update { $0.set(.off, for: word) } }
                    .tint(.red)
            }
            if change != .less {
                Button("Suggest less", systemImage: "arrow.down") { update { $0.set(.less, for: word) } }
                    .tint(.orange)
            }
        }
        .swipeActions(edge: .leading) {
            if change != nil {
                Button("Restore", systemImage: "arrow.uturn.backward") { update { $0.set(nil, for: word) } }
                    .tint(.green)
            }
        }
    }

    /// Changes the list and saves it for the keyboard.
    private func update(_ change: (inout DictionaryChanges) -> Void) {
        change(&changes)
        do {
            try changes.save()
        } catch {
            saveError = String(
                localized: "The change couldn't be saved: \(error.localizedDescription)",
                bundle: AppStrings.bundle
            )
        }
    }

    /// The lexicon for `language` (from the App Group pack or keyboard extension bundle),
    /// falling back to bundled `en-US.lexicon`.
    nonisolated static func load(
        for language: KeyboardLanguage = KeyboardSettings.load().primaryLanguage
    ) -> BuiltInWordList? {
        let appexURL = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
        let appexBundle = appexURL.flatMap(Bundle.init(url:)) ?? .main
        if let resources = LanguagePackStore.resolveResources(for: language, bundle: appexBundle),
           let lexicon = Lexicon(contentsOf: resources.lexiconURL)
        {
            return BuiltInWordList(lexicon: lexicon)
        }
        guard let fallbackURL = appexURL?.appending(path: "en-US.lexicon"),
              let lexicon = Lexicon(contentsOf: fallbackURL)
        else { return nil }
        return BuiltInWordList(lexicon: lexicon)
    }
}
