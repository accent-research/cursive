import CursiveKeyboardKit
import SwiftUI
import UniformTypeIdentifiers

/// Manages user-imported dictionary packs compiled in the app into memory-mapped `.lexicon`
/// files inside the App Group (design-notes item 10), read-only in the keyboard with no
/// 10,000-word cap.
struct DictionaryPacksView: View {
    @Binding var packs: [DictionaryPack]
    @State var isImporting = false
    @State var pendingImport: DictionaryPackPreview?
    @State var editingPack: DictionaryPack?
    @State var editName = ""
    @State var exportingDocument: WordListDocument?
    @State var exportingName = "Dictionary pack"
    @State var isExporting = false
    @State var message: String?
    @State var progressLabel: String?

    nonisolated static let maxImportBytes = 200_000_000

    var body: some View {
        List {
            Section {
                Button("Import dictionary from Files", systemImage: "square.and.arrow.down") {
                    isImporting = true
                }
                .accessibilityIdentifier("importDictionaryPackButton")
                NavigationLink {
                    WordListSourcesView()
                } label: {
                    Label("Where to find word lists", systemImage: "list.bullet.rectangle")
                }
            } footer: {
                Text(footerText)
            }

            Section("Installed packs") {
                if packs.isEmpty {
                    Text("No dictionary packs installed yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(packs) { pack in
                    packRow(pack)
                }
                .onDelete(perform: deletePacks)
            }
        }
        .overlay {
            if let progressLabel {
                ProgressView(progressLabel)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .navigationTitle("Dictionary packs")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename dictionary pack", isPresented: Binding(
            get: { editingPack != nil },
            set: { if !$0 { editingPack = nil } }
        )) {
            TextField("Pack name", text: $editName)
            Button("Save") { saveRename() }
            Button("Cancel", role: .cancel) { editingPack = nil }
        }
        .alert("Install dictionary pack?", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        ), presenting: pendingImport) { preview in
            if preview.wordCount > 0 {
                Button("Install (\(preview.wordCount.formatted()) words)") {
                    install(preview)
                    pendingImport = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: { preview in
            Text(previewSummary(preview))
        }
        .alert("Dictionary packs", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.plainText, .text, .data]) { result in
            switch result {
            case let .success(url):
                readPack(url)
            case let .failure(error):
                message = String(
                    localized: "The file couldn't be opened: \(error.localizedDescription)",
                    bundle: AppStrings.bundle
                )
            }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportingDocument ?? WordListDocument(text: ""),
            contentType: .plainText,
            defaultFilename: exportingName
        ) { result in
            if case let .failure(error) = result {
                message = String(
                    localized: "The file couldn't be saved: \(error.localizedDescription)",
                    bundle: AppStrings.bundle
                )
            }
        }
    }

    private func packRow(_ pack: DictionaryPack) -> some View {
        Toggle(isOn: Binding(
            get: { pack.isEnabled },
            set: { setEnabled(pack.id, enabled: $0) }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.name)
                Text(packDetails(pack))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                editName = pack.name
                editingPack = pack
            }
            Button("Export to Files", systemImage: "square.and.arrow.up") {
                exportPack(pack)
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                removePack(pack.id)
            }
        }
    }

    private var footerText: String {
        String(localized: """
            Compiled into fast, memory-mapped dictionaries in your iPhone's App Group without the \
            \(PersonalDictionary.capacity.formatted())-word limit of your personal list. Active packs \
            work right away, even in private mode, and preserve frequency rankings when supplied.
            """, bundle: AppStrings.bundle)
    }

    private func packDetails(_ pack: DictionaryPack) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(pack.byteCount), countStyle: .file)
        let kind = pack.hasWeights
            ? String(localized: "weighted", bundle: AppStrings.bundle)
            : String(localized: "unweighted", bundle: AppStrings.bundle)
        return String(localized: "\(pack.wordCount.formatted()) words · \(size) · \(kind)", bundle: AppStrings.bundle)
    }
}
