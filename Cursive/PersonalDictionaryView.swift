import CursiveKeyboardKit
import SwiftUI
import UniformTypeIdentifiers

/// The personal dictionary: words added on purpose, always swipeable. Stored as a plain word
/// list in the App Group (see `PersonalDictionary`); the keyboard re-reads it when it
/// changes. Import and export go through the Files app.
struct PersonalDictionaryView: View {
    @Binding var dictionary: PersonalDictionary
    @State private var search = ""
    @State private var isAdding = false
    @State private var editing: String?
    @State private var editText = ""
    @State private var isImporting = false
    @State private var isExporting = false
    @State private var pendingImport: PersonalDictionary.ImportPlan?
    @State private var isConfirmingDeleteAll = false
    @State private var message: String?
    @State private var isReading = false

    /// Files bigger than this aren't read (a whole Wiktionary extract is gigabytes).
    nonisolated static let maxImportBytes = 200_000_000

    private var shown: [String] {
        search.isEmpty ? dictionary.words : dictionary.words.filter { $0.localizedStandardContains(search) }
    }

    var body: some View {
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
                Text(search.isEmpty ? Self.words(dictionary.words.count) : "\(Self.words(shown.count)) found")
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
                    message = "“\(editText)” wasn't saved: it's already there, or a swipe can't spell it "
                        + "(only letters, apostrophes, hyphens and periods)."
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
                message = "The file couldn't be opened: \(error.localizedDescription)"
            }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: WordListDocument(text: dictionary.text),
            contentType: .plainText,
            defaultFilename: "Cursive personal dictionary"
        ) { result in
            if case let .failure(error) = result {
                message = "The file couldn't be saved: \(error.localizedDescription)"
            }
        }
    }

    private var footer: String {
        "Up to \(PersonalDictionary.capacity.formatted()) words, always swipeable (even in private mode) and "
            + "never corrected. Changes reach the keyboard right away. Import reads plain word lists, frequency "
            + "lists, Android (AOSP, HeliBoard), Hunspell .dic and Gboard files, also inside .zip, .gz and "
            + ".tar.gz; export saves one word per line. In the list, tap a word to edit it, swipe left to "
            + "delete it.\n\n"
            + "Words the keyboard picks up from your typing are kept separately, inside the keyboard: see "
            + "them in its settings (the sliders button above the keys) → Learned words."
    }
}

extension PersonalDictionaryView {
    /// Reads and parses the file off the main thread, then asks before adding.
    private func read(_ url: URL) {
        isReading = true
        let current = dictionary
        Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let outcome: Result<PersonalDictionary.ImportPlan, ImportError>
            if size > Self.maxImportBytes {
                outcome = .failure(.tooBig)
            } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                // Archives (.gz, .zip, .tar.gz) give up their word-list file; non-text is refused.
                do {
                    let extracted = try WordListArchive.extract(data)
                    var plan = current.importPlan(for: WordListFile(data: extracted.data))
                    plan.source = extracted.name
                    outcome = .success(plan)
                } catch let failure as WordListArchive.Failure {
                    outcome = .failure(.archive(failure))
                } catch {
                    outcome = .failure(.unreadable)
                }
            } else {
                outcome = .failure(.unreadable)
            }
            await MainActor.run {
                isReading = false
                switch outcome {
                case let .success(plan) where plan.found == 0:
                    message = "No words a swipe can spell were found in that file."
                case let .success(plan):
                    pendingImport = plan
                case .failure(.tooBig):
                    message = "That file is over 200 MB. Use a smaller word list."
                case .failure(.unreadable), .failure(.archive(.unreadable)):
                    message = "That file couldn't be read. If it's compressed, it may be damaged or use a "
                        + "format Cursive doesn't open (it reads .zip, .gz and .tar.gz)."
                case .failure(.archive(.notText)):
                    message = "That isn't a text word list. Cursive reads text files (one word per line, "
                        + "frequency lists, Android, Hunspell, Gboard), also inside .zip, .gz and .tar.gz."
                case .failure(.archive(.noWordList)):
                    message = "No word list was found inside that archive (looked for files like "
                        + "…-words.txt, dictionary.txt, .combined, .dic or .txt)."
                case .failure(.archive(.tooBig)):
                    message = "The word list inside is over 150 MB. Use a smaller one."
                }
            }
        }
    }

    private enum ImportError: Error {
        case tooBig, unreadable
        case archive(WordListArchive.Failure)
    }

    /// "1 word", "2,000 words".
    static func words(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "word" : "words")"
    }

    private func summary(of plan: PersonalDictionary.ImportPlan, added: Bool) -> String {
        var lines: [String] = []
        if !added {
            let from = plan.source.map { " (\($0))" } ?? ""
            let weights = plan.hasWeights && plan.format != .frequencyList ? ", with frequencies" : ""
            lines.append("\(plan.format.rawValue)\(from)\(weights).")
            lines.append("\(Self.words(plan.found)) a swipe can spell.")
        }
        lines.append(added ? "Added \(Self.words(plan.newWords.count))." : "New: \(Self.words(plan.newWords.count)).")
        if plan.alreadyThere > 0 {
            lines.append("\(plan.alreadyThere.formatted()) already there.")
        }
        if plan.overCapacity > 0 {
            lines.append("\(plan.overCapacity.formatted()) left out to stay within "
                + "\(PersonalDictionary.capacity.formatted()) words"
                + (plan.hasWeights ? " (the least frequent)." : " (the last in the file)."))
        }
        if !added, !plan.newWords.isEmpty {
            lines.append("\(plan.hasWeights ? "Most frequent" : "First"): "
                + plan.newWords.prefix(8).joined(separator: ", ") + "…")
        }
        if plan.unusable > 0 {
            lines.append("\(plan.unusable.formatted()) skipped: phrases, numbers, or letters this keyboard "
                + "can't swipe (it has the English letters; accents are swiped as plain letters).")
        }
        return lines.joined(separator: " ")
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
                    Text(
                        "One word per line, or separated by spaces or commas. Type them with capitals "
                            + "only where they always have one (names). To bring over words added with "
                            + "Add “word” in the keyboard, open the keyboard's settings (the sliders "
                            + "button) → Learned words → My added words → Type."
                    )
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
