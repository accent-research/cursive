import CursiveKeyboardKit
import Foundation
import SwiftUI

extension PersonalDictionaryView {
    /// Reads and parses the file off the main thread, then asks before adding.
    func read(_ url: URL) {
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
                handleImportOutcome(outcome)
            }
        }
    }

    private func handleImportOutcome(_ outcome: Result<PersonalDictionary.ImportPlan, ImportError>) {
        switch outcome {
        case let .success(plan) where plan.found == 0:
            message = String(
                localized: "No words a swipe can spell were found in that file.",
                bundle: AppStrings.bundle
            )
        case let .success(plan):
            pendingImport = plan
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

    enum ImportError: Error {
        case tooBig, unreadable
        case archive(WordListArchive.Failure)
    }

    /// "1 word", "2,000 words".
    static func words(_ count: Int) -> String {
        count == 1
            ? String(localized: "\(count.formatted()) word", bundle: AppStrings.bundle)
            : String(localized: "\(count.formatted()) words", bundle: AppStrings.bundle)
    }

    func summary(of plan: PersonalDictionary.ImportPlan, added: Bool) -> String {
        var lines: [String] = []
        if !added {
            let from = plan.source.map { " (\($0))" } ?? ""
            let weights = plan.hasWeights && plan.format != .frequencyList
                ? String(localized: ", with frequencies", bundle: AppStrings.bundle)
                : ""
            lines.append("\(plan.format.rawValue)\(from)\(weights).")
            lines.append(String(localized: "\(Self.words(plan.found)) a swipe can spell.", bundle: AppStrings.bundle))
        }
        lines.append(
            added
                ? String(localized: "Added \(Self.words(plan.newWords.count)).", bundle: AppStrings.bundle)
                : String(localized: "New: \(Self.words(plan.newWords.count)).", bundle: AppStrings.bundle)
        )
        if plan.alreadyThere > 0 {
            lines.append(String(
                localized: "\(plan.alreadyThere.formatted()) already there.",
                bundle: AppStrings.bundle
            ))
        }
        if plan.overCapacity > 0 {
            lines.append(overCapacityMessage(plan))
        }
        if !added, !plan.newWords.isEmpty {
            let list = plan.newWords.prefix(8).joined(separator: ", ")
            lines.append(
                plan.hasWeights
                    ? String(localized: "Most frequent: \(list)…", bundle: AppStrings.bundle)
                    : String(localized: "First: \(list)…", bundle: AppStrings.bundle)
            )
        }
        if plan.unusable > 0 {
            lines.append(String(localized: """
                \(plan.unusable.formatted()) skipped: phrases, numbers, or letters this keyboard \
                can't swipe (it has the English letters; accents are swiped as plain letters).
                """, bundle: AppStrings.bundle))
        }
        return lines.joined(separator: " ")
    }

    private func overCapacityMessage(_ plan: PersonalDictionary.ImportPlan) -> String {
        let cap = PersonalDictionary.capacity.formatted()
        return plan.hasWeights
            ? String(localized: """
                \(plan.overCapacity.formatted()) left out to stay within \(cap) words (the least frequent).
                """, bundle: AppStrings.bundle)
            : String(localized: """
                \(plan.overCapacity.formatted()) left out to stay within \(cap) words (the last in the file).
                """, bundle: AppStrings.bundle)
    }
}
