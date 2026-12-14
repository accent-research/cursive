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
            message = "Couldn't update that dictionary pack: \(error.localizedDescription)"
        }
    }

    func saveRename() {
        guard let pack = editingPack else { return }
        editingPack = nil
        do {
            packs = try DictionaryPackStore.rename(pack.id, to: editName)
        } catch {
            message = "Couldn't rename that dictionary pack: \(error.localizedDescription)"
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
            message = "Couldn't delete that dictionary pack: \(error.localizedDescription)"
        }
    }

    func exportPack(_ pack: DictionaryPack) {
        guard let text = DictionaryPackStore.exportText(for: pack) else {
            message = "That dictionary pack couldn't be read for export."
            return
        }
        exportingName = pack.name
        exportingDocument = WordListDocument(text: text)
        isExporting = true
    }

    func readPack(_ url: URL) {
        progressLabel = "Reading dictionary…"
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
            let extracted = try WordListArchive.extract(data)
            let rawName = extracted.name.map {
                URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
            } ?? defaultName
            return .success(DictionaryPackStore.preview(
                for: WordListFile(data: extracted.data),
                name: rawName,
                source: extracted.name
            ))
        } catch let failure as WordListArchive.Failure {
            return .failure(.archive(failure))
        } catch {
            return .failure(.unreadable)
        }
    }

    private func handleParsed(_ outcome: Result<DictionaryPackPreview, ImportError>) {
        switch outcome {
        case let .success(preview) where preview.wordCount == 0:
            message = "No words a swipe can spell were found in that file."
        case let .success(preview):
            pendingImport = preview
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

    func install(_ preview: DictionaryPackPreview) {
        progressLabel = "Compiling dictionary…"
        Task.detached(priority: .userInitiated) {
            let result = Result { try DictionaryPackStore.install(preview: preview) }
            await MainActor.run {
                progressLabel = nil
                switch result {
                case let .success(pack):
                    packs.append(pack)
                case let .failure(error):
                    message = "Couldn't compile that dictionary pack: \(error.localizedDescription)"
                }
            }
        }
    }

    func previewSummary(_ preview: DictionaryPackPreview) -> String {
        var lines: [String] = []
        let from = preview.source.map { " (\($0))" } ?? ""
        let weights = preview.hasWeights ? ", with frequencies" : ", unweighted"
        lines.append("\(preview.format.rawValue)\(from)\(weights).")
        lines.append("\(preview.wordCount.formatted()) unique words compiled into “\(preview.name)”.")
        if preview.overCapacity > 0 {
            lines.append("\(preview.overCapacity.formatted()) left out at the "
                + "\(DictionaryPackStore.maxWords.formatted())-word pack limit.")
        }
        if !preview.sampleWords.isEmpty {
            lines.append("Sample: " + preview.sampleWords.joined(separator: ", ") + "…")
        }
        if preview.unusable > 0 {
            lines.append("\(preview.unusable.formatted()) skipped (phrases, digits, or non-Latin).")
        }
        return lines.joined(separator: " ")
    }
}
