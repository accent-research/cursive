@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct DictionaryPacksTests {
    private static func makeTempContainer() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "dict-packs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeWeightedLines(count: Int) -> [String] {
        (0 ..< count).map { index in
            let suffix = String(format: "%05d", index)
                .map { Character(UnicodeScalar(97 + (Int(String($0)) ?? 0)) ?? "a") }
            return "packword" + String(suffix) + "\t\(count - index)"
        }
    }

    @Test func compilesBeyondPersonalCapWithPreservedWeightsAndFixedUnweighted() throws {
        let dir = try Self.makeTempContainer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let lines = Self.makeWeightedLines(count: 12_000)
        let weightedFile = WordListFile(text: lines.joined(separator: "\n"))
        let preview = DictionaryPackStore.preview(for: weightedFile, name: "Medical Pack")
        #expect(preview.wordCount == 12_000 && preview.hasWeights)

        let pack = try DictionaryPackStore.install(preview: preview, container: dir)
        #expect(pack.wordCount == 12_000 && pack.isEnabled && pack.hasWeights)

        let mapped = DictionaryPackStore.loadEnabledLexicons(
            manifestURL: DictionaryPackStore.manifestURL(container: dir),
            directoryURL: DictionaryPackStore.directoryURL(container: dir)
        )
        let lexicon = try #require(mapped.first)
        #expect(mapped.count == 1 && lexicon.isDictionaryPack)
        let firstWord = String(lines[0].split(separator: "\t")[0])
        let lastWord = String(lines[11_999].split(separator: "\t")[0])
        #expect((lexicon.lookup(firstWord).first?.frequency ?? 0)
            > (lexicon.lookup(lastWord).first?.frequency ?? 255))

        let plainPreview = DictionaryPackStore.preview(
            for: WordListFile(text: "quokka\nspacebar\naxolotl"), name: "Plain Pack"
        )
        #expect(!plainPreview.hasWeights)
        let plainPack = try DictionaryPackStore.install(preview: plainPreview, container: dir)
        let plainDir = try #require(DictionaryPackStore.directoryURL(container: dir))
        let plainLex = try #require(Lexicon(
            contentsOf: plainDir.appending(path: plainPack.fileName),
            isDictionaryPack: true
        ))
        #expect(plainLex.lookup("quokka").first?.frequency == DictionaryPackStore.unweightedFrequency)
    }

    @Test func toggleRenameDeleteExportAndSkipsCorruptFiles() throws {
        let dir = try Self.makeTempContainer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let preview = DictionaryPackStore.preview(
            for: WordListFile(text: "quokka\t500\naxolotl\t10"),
            name: "Critters"
        )
        let pack = try DictionaryPackStore.install(preview: preview, container: dir)
        let fileURL = try #require(DictionaryPackStore.directoryURL(container: dir))
            .appending(path: pack.fileName)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let exported = try #require(DictionaryPackStore.exportText(for: pack, container: dir))
        #expect(exported.contains("quokka\t255"))
        #expect(exported.contains("axolotl\t1"))

        try DictionaryPackStore.rename(pack.id, to: "Animals", container: dir)
        #expect(DictionaryPackStore.loadPacks(
            from: DictionaryPackStore.manifestURL(container: dir)
        ).first?.name == "Animals")

        try DictionaryPackStore.setEnabled(pack.id, enabled: false, container: dir)
        #expect(DictionaryPackStore.loadEnabledLexicons(
            manifestURL: DictionaryPackStore.manifestURL(container: dir),
            directoryURL: DictionaryPackStore.directoryURL(container: dir)
        ).isEmpty)

        try DictionaryPackStore.setEnabled(pack.id, enabled: true, container: dir)
        #expect(DictionaryPackStore.loadEnabledLexicons(
            manifestURL: DictionaryPackStore.manifestURL(container: dir),
            directoryURL: DictionaryPackStore.directoryURL(container: dir)
        ).count == 1)

        // Corrupt the binary file on disk: loader skips cleanly instead of crashing.
        try Data("not-a-lexicon".utf8).write(to: fileURL)
        #expect(DictionaryPackStore.loadEnabledLexicons(
            manifestURL: DictionaryPackStore.manifestURL(container: dir),
            directoryURL: DictionaryPackStore.directoryURL(container: dir)
        ).isEmpty)

        try DictionaryPackStore.remove(pack.id, container: dir)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(DictionaryPackStore.loadPacks(
            from: DictionaryPackStore.manifestURL(container: dir)
        ).isEmpty)
    }

    @Test func autocorrectionTreatsPacksAsReferenceDictionaries() throws {
        let baseData = try LexiconBuilder.build([
            .init(spelling: "the", count: 10_000_000),
            .init(spelling: "world", count: 500_000),
        ])
        let baseLex = try #require(Lexicon(data: baseData))
        let packData = try LexiconBuilder.build([
            .init(spelling: "quokka", count: 500_000),
            .init(spelling: "wxyz", count: 1),
        ])
        let packLex = try #require(Lexicon(data: packData, isDictionaryPack: true))
        let personalData = try LexiconBuilder.build([
            .init(spelling: "customword", count: 1),
        ], fixedFrequency: 120)
        let personalLex = try #require(Lexicon(data: personalData))

        let boosts = Autocorrection.userWordBoosts([baseLex, packLex, personalLex])
        #expect(boosts["quokka"] == nil)
        #expect(boosts["customword"] == Autocorrection.userWordFrequency - 120)

        let kept = Autocorrection.correction(
            for: "quokka", lexicons: [baseLex, packLex], strength: .balanced, atSentenceStart: false
        )
        #expect(kept == nil)

        let fixed = Autocorrection.correction(
            for: "quokkz", lexicons: [baseLex, packLex], strength: .balanced, atSentenceStart: false
        )
        #expect(fixed == "quokka")
    }

    @Test func backgroundIOAndEngineExposeEnabledPacks() async throws {
        let dir = try Self.makeTempContainer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manifestURL = try #require(DictionaryPackStore.manifestURL(container: dir))
        let packsDirURL = try #require(DictionaryPackStore.directoryURL(container: dir))
        let state = BackgroundIOState(
            learnedWords: LearnedWords(directory: dir, loadFromDisk: false),
            learnedPhrases: LearnedPhrases(directory: dir, loadFromDisk: false),
            didLoadLearningStores: true,
            personalDictionaryURL: { dir.appending(path: "personal-dictionary.txt") },
            dictionaryChangesURL: { dir.appending(path: "dictionary-changes.txt") },
            dictionaryPacksManifestURL: { manifestURL },
            dictionaryPacksDirectoryURL: { packsDirURL }
        )
        let baseData = try LexiconBuilder.build([.init(spelling: "hello", count: 1000)])
        let baseLex = try #require(Lexicon(data: baseData))
        let env = KeyboardTestEnvironment(field: FakeTextField(text: ""), settings: .defaults, lexicon: baseLex)
        env.backgroundIO = state
        let controller = KeyboardViewController()
        controller.testEnvironment = env
        let engine = TestModels.engine(lexicon: baseLex)
        controller.decoderEngine = engine

        let preview = DictionaryPackStore.preview(
            for: WordListFile(text: "quokka\t500"), name: "Bio"
        )
        let pack = try DictionaryPackStore.install(preview: preview, container: dir)
        controller.reloadAppGroupDictionariesForTests()
        #expect(state.dictionaryPackLexicons.count == 1)
        #expect(state.dictionaryPackLexicons.first?.isDictionaryPack == true)
        if let engine {
            #expect(engine.permanentLexicons.contains { !$0.lookup("quokka").isEmpty })
        }

        try DictionaryPackStore.setEnabled(pack.id, enabled: false, container: dir)
        controller.reloadAppGroupDictionariesForTests()
        #expect(state.dictionaryPackLexicons.isEmpty)
        if let engine {
            #expect(!engine.permanentLexicons.contains { !$0.lookup("quokka").isEmpty })
        }
    }
}
