@testable import CursiveKeyboardKit
import Foundation
import Testing

@Suite(.serialized)
@MainActor
struct BackgroundIOAndThreadingTests {
    @Test func deferredLearnedWordsMergeKeepsWordsRecordedBeforeLoadFinishes() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lw-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = LearnedWords(directory: dir)
        writer.record("klingon")
        writer.record("klingon")
        writer.addDeliberately("vulcan")
        writer.demote("moist")
        writer.save(inBackground: false)

        let deferred = LearnedWords(directory: dir, loadFromDisk: false)
        #expect(deferred.counts.isEmpty)
        deferred.record("tribble")
        deferred.record("klingon")

        let snapshot = try #require(LearnedWords.loadSnapshot(from: deferred.fileURL))
        deferred.mergeLoadedSnapshot(snapshot)
        #expect(deferred.count(of: "klingon") == 3)
        #expect(deferred.count(of: "tribble") == 1)
        #expect(deferred.added.contains("vulcan"))
        #expect(deferred.demoted.contains("moist"))
    }

    @Test func deferredLearnedPhrasesMergeAndBackgroundSavePersistCleanly() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lp-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = LearnedPhrases(directory: dir)
        writer.record("coffee", after: "black")
        writer.record("coffee", after: "black")
        writer.save(inBackground: true)
        writer.save(inBackground: false) // flushes queue cleanly before reading

        let deferred = LearnedPhrases(directory: dir, loadFromDisk: false)
        #expect(deferred.pairCount == 0)
        deferred.record("tea", after: "green")
        deferred.record("coffee", after: "black")

        let loaded = try #require(LearnedPhrases.loadCounts(from: deferred.fileURL))
        deferred.mergeLoadedCounts(loaded)
        #expect(deferred.count(of: "coffee", after: "black") == 3)
        #expect(deferred.count(of: "tea", after: "green") == 1)

        deferred.wipe()
        #expect(LearnedPhrases.loadCounts(from: deferred.fileURL) == nil)
    }

    @Test func includedInBackupsSkipsRedundantWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "backup-noop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let words = LearnedWords(directory: dir)
        words.record("hello")
        words.save(inBackground: false)
        words.includedInBackups = true
        let folder = words.fileURL.deletingLastPathComponent()
        var reset = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try reset.setResourceValues(values)

        // Setting the same `true` value again should be a guarded no-op.
        words.includedInBackups = true
        let afterSame = try URL(filePath: folder.path)
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(afterSame == true)

        // Changing false -> true updates the resource value.
        words.includedInBackups = false
        words.includedInBackups = true
        let afterToggle = try URL(filePath: folder.path)
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(afterToggle == false)
    }

    @Test func barTapDiscardsPendingBarWorkWithoutBlocking() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("the")
        #expect(keyboard.controller.typedWord == "the")
        let pending = BarWork.Result(
            generation: 9999, text: "stale", after: "", predictions: ["wrong"],
            typed: nil, found: nil, learnsHere: false
        )
        keyboard.controller.barWork.store(pending)
        keyboard.pick("the")
        #expect(keyboard.text == "the ")
        #expect(keyboard.controller.barWork.take() == nil)
    }
}
