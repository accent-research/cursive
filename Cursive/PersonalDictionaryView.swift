import CursiveKeyboardKit
import SwiftUI
import UniformTypeIdentifiers

/// The personal dictionary: words added on purpose, always swipeable. Stored as a plain word
/// list in the App Group (see `PersonalDictionary`); the keyboard re-reads it when it
/// changes. Import and export go through the Files app.
struct PersonalDictionaryView: View {
    @Binding var dictionary: PersonalDictionary
    var isLocked = false
    var onUnlock: (() async -> Bool)?
    @State private var search = ""
    @State private var isAdding = false
    @State private var editing: String?
    @State private var editText = ""
    @State private var isImporting = false
    @State private var isExporting = false
    @State var pendingImport: PersonalDictionary.ImportPlan?
    @State private var isConfirmingDeleteAll = false
    @State var message: String?
    @State var isReading = false
    @State private var didAutoPromptUnlock = false

    /// Files bigger than this aren't read (a whole Wiktionary extract is gigabytes).
    nonisolated static let maxImportBytes = 200_000_000

    private var shown: [String] {
        search.isEmpty ? dictionary.words : dictionary.words.filter { $0.localizedStandardContains(search) }
    }

    var body: some View {
        Group {
            if isLocked {
                lockedView
            } else {
                unlockedView
            }
        }
        .onChange(of: isLocked) { _, locked in
            if !locked {
                didAutoPromptUnlock = false
            }
        }
    }

    private var lockedView: some View {
        ContentUnavailableView {
            Label("Personal dictionary is locked", systemImage: "lock.fill")
        } description: {
            Text("Authenticate to view, search, edit, or export your personal dictionary.")
        } actions: {
            Button("Unlock") {
                Task { @MainActor in _ = await onUnlock?() }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("unlockPersonalDictionaryButton")
        }
        .navigationTitle("Personal dictionary")
        .task {
            guard !didAutoPromptUnlock else { return }
            didAutoPromptUnlock = true
            _ = await onUnlock?()
        }
    }

    private var unlockedView: some View {
        List {
            // Actions and notes first: the list can run to 10,000 words.
            Section {
                Button("Add words", systemImage: "plus") { isAdding = true }
                Button("Import from Files", systemImage: "square.and.arrow.down") { isImporting = true }
                NavigationLink {
                    BuiltInDictionaryView()
                } label: {
                    Label("Built-in dictionary", systemImage: "character.book.closed")
                }
                .accessibilityIdentifier("builtInDictionaryLink")
                NavigationLink {
                    WordListSourcesView()
                } label: {
                    Label("Where to find word lists", systemImage: "list.bullet.rectangle")
                }
                Button("Export to Files", systemImage: "square.and.arrow.up") { isExporting = true }
                    .disabled(dictionary.isEmpty)
                Button("Delete all words", systemImage: "trash", role: .destructive) {
                    isConfirmingDeleteAll = true
                }
                .disabled(dictionary.isEmpty)
            } footer: {
                Text(footer)
            }
            Section {
                if dictionary.isEmpty {
                    Text("No words yet. Add some, or import a word list from Files.")
                        .foregroundStyle(.secondary)
                }
                ForEach(shown, id: \.self) { word in
                    Button(word) {
                        editText = word
                        editing = word
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    let words = offsets.map { shown[$0] }
                    for word in words {
                        dictionary.remove(word)
                    }
                }
            } header: {
                Text(
                    search.isEmpty
                        ? Self.words(dictionary.words.count)
                        : String(localized: "\(Self.words(shown.count)) found", bundle: AppStrings.bundle)
                )
            }
        }
        .overlay {
            if isReading {
                ProgressView("Reading the file…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .navigationTitle("Personal dictionary")
        .searchable(text: $search, prompt: "Find a word")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add words", systemImage: "plus") { isAdding = true }
                    .accessibilityIdentifier("addWords")
            }
        }
        .sheet(isPresented: $isAdding) {
            AddWordsSheet { text in
                let plan = dictionary.importPlan(for: WordListFile(text: text))
                dictionary.add(plan.newWords)
                // Only worth an alert when something wasn't added.
                if plan.alreadyThere + plan.unusable + plan.overCapacity > 0 {
                    message = summary(of: plan, added: true)
                }
            }
        }
        .alert("Edit word", isPresented: Binding(get: { editing != nil }, set: {
            if !$0 {
                editing = nil
            }
        })) {
            TextField("Word", text: $editText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                if let old = editing, !dictionary.replace(old, with: editText) {
                    message = String(localized: """
                        “\(editText)” wasn't saved: it's already there, or a swipe can't spell it \
                        (only letters, apostrophes, hyphens and periods).
                        """, bundle: AppStrings.bundle)
                }
                editing = nil
            }
            Button("Delete", role: .destructive) {
                if let old = editing {
                    dictionary.remove(old)
                }
                editing = nil
            }
            Button("Cancel", role: .cancel) { editing = nil }
        }
        .alert(
            "Import words?",
            isPresented: Binding(get: { pendingImport != nil }, set: {
                if !$0 {
                    pendingImport = nil
                }
            }),
            presenting: pendingImport
        ) { plan in
            if !plan.newWords.isEmpty {
                Button("Add \(Self.words(plan.newWords.count))") {
                    dictionary.add(plan.newWords)
                    pendingImport = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: { plan in
            Text(summary(of: plan, added: false))
        }
        .alert(
            "Personal dictionary",
            isPresented: Binding(get: { message != nil }, set: {
                if !$0 {
                    message = nil
                }
            })
        ) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog(
            "Delete all \(dictionary.words.count) words?", isPresented: $isConfirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete all words", role: .destructive) {
                dictionary = PersonalDictionary()
            }
        } message: {
            Text("Export them first if you might want them back.")
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.plainText, .text, .data]) { result in
            switch result {
            case let .success(url):
                read(url)
            case let .failure(error):
                message = String(
                    localized: "The file couldn't be opened: \(error.localizedDescription)",
                    bundle: AppStrings.bundle
                )
            }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: WordListDocument(text: dictionary.text),
            contentType: .plainText,
            defaultFilename: "Cursive personal dictionary"
        ) { result in
            if case let .failure(error) = result {
                message = String(
                    localized: "The file couldn't be saved: \(error.localizedDescription)",
                    bundle: AppStrings.bundle
                )
            }
        }
    }

    private var footer: String {
        String(localized: """
            Up to \(PersonalDictionary.capacity.formatted()) words, always swipeable (even in private mode) and \
            never corrected. Changes reach the keyboard right away. Import reads plain word lists, frequency \
            lists, Android (AOSP, HeliBoard), Hunspell .dic and Gboard files, also inside .zip, .gz and \
            .tar.gz; export saves one word per line. In the list, tap a word to edit it, swipe left to \
            delete it.

            Words the keyboard picks up from your typing are kept separately, inside the keyboard: see \
            them in its settings (the sliders button above the keys) → Learned words.
            """, bundle: AppStrings.bundle)
    }
}

/// Typing or pasting words to add. The keyboard's My added words page types its Add-button
/// words in here, one per line.
private struct AddWordsSheet: View {
    let onAdd: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Words", text: $text, axis: .vertical)
                        .lineLimit(4 ... 12)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .accessibilityIdentifier("addWordsField")
                } footer: {
                    Text("""
                        One word per line, or separated by spaces or commas. Type them with capitals \
                        only where they always have one (names). To bring over words added with \
                        Add “word” in the keyboard, open the keyboard's settings (the sliders \
                        button) → Learned words → My added words → Type.
                        """)
                }
            }
            .navigationTitle("Add words")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(text)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("confirmAddWords")
                }
            }
            .onAppear { isFocused = true }
        }
    }
}

/// A plain-text word list for `fileExporter`.
struct WordListDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.map { WordListFile.text(from: $0) } ?? ""
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
