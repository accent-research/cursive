import CursiveKeyboardKit
import Foundation

extension DictionaryPacksView {
    enum ImportError: Error {
        case tooBig, unreadable
        case archive(WordListArchive.Failure)
    }

    func setEnabled(_ id: UUID, enabled: Bool) {
        do {
            packs = try DictionaryPackStore.setEnabled(id, enabled: enabled)
        } catch {
            message = String(
                localized: "Couldn't update that dictionary pack: \(error.localizedDescription)",
                bundle: AppStrings.bundle
            )
        }
    }

    func saveRename() {
        guard let pack = editingPack else { return }
        editingPack = nil
        do {
            packs = try DictionaryPackStore.rename(pack.id, to: editName)
        } catch {
            message = String(
                localized: "Couldn't rename that dictionary pack: \(error.localizedDescription)",
                bundle: AppStrings.bundle
            )
        }
    }

    func deletePacks(at offsets: IndexSet) {
        for index in offsets {
            removePack(packs[index].id)
        }
    }

    func removePack(_ id: UUID) {
        do {
            packs = try DictionaryPackStore.remove(id)
        } catch {
            message = String(
                localized: "Couldn't delete that dictionary pack: \(error.localizedDescription)",
                bundle: AppStrings.bundle
            )
        }
    }

    func exportPack(_ pack: DictionaryPack) {
        guard let text = DictionaryPackStore.exportText(for: pack) else {
            message = String(localized: "That dictionary pack couldn't be read for export.", bundle: AppStrings.bundle)
            return
        }
        exportingName = pack.name
        exportingDocument = WordListDocument(text: text)
        isExporting = true
    }

    func readPack(_ url: URL) {
        progressLabel = String(localized: "Reading dictionary…", bundle: AppStrings.bundle)
        let fallbackName = url.deletingPathExtension().lastPathComponent
        Task.detached(priority: .userInitiated) {
            let outcome = Self.parseFile(at: url, defaultName: fallbackName)
            await MainActor.run {
                progressLabel = nil
                handleParsed(outcome)
            }
        }
    }

    private nonisolated static func parseFile(
        at url: URL,
        defaultName: String
    ) -> Result<DictionaryPackPreview, ImportError> {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= maxImportBytes else { return .failure(.tooBig) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .failure(.unreadable) }
        do {
            let extracted = try WordListArchive.extractWithAffix(data)
            let affixData = extracted.affixData ?? Self.loadSiblingAffix(for: url)
            let rawName = extracted.name.map {
                URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
            } ?? defaultName
            return .success(DictionaryPackStore.preview(
                for: WordListFile(data: extracted.data, affixData: affixData),
                name: rawName,
                source: extracted.name
            ))
        } catch let failure as WordListArchive.Failure {
            return .failure(.archive(failure))
        } catch {
            return .failure(.unreadable)
        }
    }

    private nonisolated static func loadSiblingAffix(for url: URL) -> Data? {
        guard url.pathExtension.lowercased() == "dic" else { return nil }
        let sibling = url.deletingPathExtension().appendingPathExtension("aff")
        let size = (try? sibling.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= maxImportBytes else { return nil }
        return try? Data(contentsOf: sibling, options: .mappedIfSafe)
    }

    private func handleParsed(_ outcome: Result<DictionaryPackPreview, ImportError>) {
        switch outcome {
        case let .success(preview) where preview.wordCount == 0:
            message = String(
                localized: "No words a swipe can spell were found in that file.",
                bundle: AppStrings.bundle
            )
        case let .success(preview):
            pendingImport = preview
        case .failure(.tooBig):
            message = String(localized: "That file is over 200 MB. Use a smaller word list.", bundle: AppStrings.bundle)
        case .failure(.unreadable), .failure(.archive(.unreadable)):
            message = String(localized: """
                That file couldn't be read. If it's compressed, it may be damaged or use a \
                format Cursive doesn't open (it reads .zip, .gz and .tar.gz).
                """, bundle: AppStrings.bundle)
        case .failure(.archive(.notText)):
            message = String(localized: """
                That isn't a text word list. Cursive reads text files (one word per line, \
                frequency lists, Android, Hunspell, Gboard), also inside .zip, .gz and .tar.gz.
                """, bundle: AppStrings.bundle)
        case .failure(.archive(.noWordList)):
            message = String(localized: """
                No word list was found inside that archive (looked for files like \
                …-words.txt, dictionary.txt, .combined, .dic or .txt).
                """, bundle: AppStrings.bundle)
        case .failure(.archive(.tooBig)):
            message = String(
                localized: "The word list inside is over 150 MB. Use a smaller one.",
                bundle: AppStrings.bundle
            )
        }
    }

    func install(_ preview: DictionaryPackPreview) {
        progressLabel = String(localized: "Compiling dictionary…", bundle: AppStrings.bundle)
        Task.detached(priority: .userInitiated) {
            let result = Result { try DictionaryPackStore.install(preview: preview) }
            await MainActor.run {
                progressLabel = nil
                switch result {
                case let .success(pack):
                    packs.append(pack)
                case let .failure(error):
                    message = String(
                        localized: "Couldn't compile that dictionary pack: \(error.localizedDescription)",
                        bundle: AppStrings.bundle
                    )
                }
            }
        }
    }

    func previewSummary(_ preview: DictionaryPackPreview) -> String {
        var lines: [String] = []
        let from = preview.source.map { " (\($0))" } ?? ""
        let weights = preview.hasWeights
            ? String(localized: ", with frequencies", bundle: AppStrings.bundle)
            : String(localized: ", unweighted", bundle: AppStrings.bundle)
        lines.append("\(preview.format.rawValue)\(from)\(weights).")
        lines.append(String(localized: """
            \(preview.wordCount.formatted()) unique words compiled into “\(preview.name)”.
            """, bundle: AppStrings.bundle))
        if preview.overCapacity > 0 {
            let cap = DictionaryPackStore.maxWords.formatted()
            lines.append(String(localized: """
                \(preview.overCapacity.formatted()) left out at the \(cap)-word pack limit.
                """, bundle: AppStrings.bundle))
        }
        if !preview.sampleWords.isEmpty {
            let sample = preview.sampleWords.joined(separator: ", ")
            lines.append(String(localized: "Sample: \(sample)…", bundle: AppStrings.bundle))
        }
        if preview.unusable > 0 {
            lines.append(String(
                localized: "\(preview.unusable.formatted()) skipped (phrases, digits, or non-Latin).",
                bundle: AppStrings.bundle
            ))
        }
        return lines.joined(separator: " ")
    }
}
