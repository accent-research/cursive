@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import Foundation
import XCTest

final class PerLanguageNeuralLMTests: XCTestCase {
    func testCompiledModelArchiveRoundTripAndTraversalRejection() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "cmlc-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }

        let src = root.appending(path: "Sample.mlmodelc")
        let weightsDir = src.appending(path: "weights")
        try manager.createDirectory(at: weightsDir, withIntermediateDirectories: true)
        let mil = Data("program(1.0) {}".utf8)
        let meta = Data("{\"ok\":true}".utf8)
        let weights = Data((0 ..< 256).map { UInt8($0) })
        try mil.write(to: src.appending(path: "model.mil"))
        try meta.write(to: src.appending(path: "metadata.json"))
        try weights.write(to: weightsDir.appending(path: "weight.bin"))

        let packed1 = try CompiledModelArchive.pack(directory: src)
        let packed2 = try CompiledModelArchive.pack(directory: src)
        XCTAssertEqual(packed1, packed2, "CMLC archive packing must be deterministic")

        let dst = root.appending(path: "unpacked.mlmodelc")
        try CompiledModelArchive.unpack(packed1, to: dst)
        XCTAssertEqual(try Data(contentsOf: dst.appending(path: "model.mil")), mil)
        XCTAssertEqual(try Data(contentsOf: dst.appending(path: "metadata.json")), meta)
        XCTAssertEqual(try Data(contentsOf: dst.appending(path: "weights/weight.bin")), weights)

        // Reject unsafe relative paths in header entries.
        XCTAssertFalse(CompiledModelArchive.isValidRelativePath("../escape"))
        XCTAssertFalse(CompiledModelArchive.isValidRelativePath("/abs/path"))
        XCTAssertFalse(CompiledModelArchive.isValidRelativePath("dir\\file"))
        XCTAssertFalse(CompiledModelArchive.isValidRelativePath("a/../b"))
        XCTAssertFalse(CompiledModelArchive.isValidRelativePath(""))

        var evil = Data()
        for val: UInt32 in [CompiledModelArchive.magic, CompiledModelArchive.version, 1] {
            var littleEndian = val.littleEndian
            withUnsafeBytes(of: &littleEndian) { evil.append(contentsOf: $0) }
        }
        let badPath = Data("../escape.bin".utf8)
        var pathLen = UInt16(badPath.count).littleEndian
        var byteLen = UInt64(1).littleEndian
        withUnsafeBytes(of: &pathLen) { evil.append(contentsOf: $0) }
        withUnsafeBytes(of: &byteLen) { evil.append(contentsOf: $0) }
        evil.append(badPath)
        evil.append(0x41)
        XCTAssertThrowsError(try CompiledModelArchive.parse(evil))
    }

    func testLanguagePackStoreInstallsAndAccountsForNeuralModelAndVocab() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appending(path: "lp-neural-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "bonjour", count: 100),
            .init(spelling: "monde", count: 80),
        ])
        let src = container.appending(path: "fr.mlmodelc")
        try manager.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: src.appending(path: "coremldata.bin"))
        let archive = try CompiledModelArchive.pack(directory: src)
        let vocabData = ContextVocab.build(words: [
            "<pad>", "<s>", "<unk>", "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>",
            "bonjour", "monde",
        ])

        try LanguagePackStore.installPack(
            for: .frFR,
            lexiconData: lexData,
            ngramData: nil,
            neuralModelArchiveData: archive,
            neuralVocabData: vocabData,
            version: 2,
            container: container
        )
        let resources = LanguagePackStore.resolveResources(for: .frFR, container: container)
        XCTAssertNotNil(resources?.neuralModelURL)
        XCTAssertNotNil(resources?.neuralVocabURL)
        XCTAssertFalse(resources?.usesEnglishNeuralLM ?? true)

        let info = LanguagePackStore.installedPackInfo(for: .frFR, container: container)
        XCTAssertEqual(info?.version, 2)
        XCTAssertGreaterThan(info?.extraBytes ?? 0, Int64(vocabData.count))
    }

    func testContextVocabTurkicDottedILookup() {
        let data = ContextVocab.build(words: [
            "<pad>", "<s>", "<unk>", "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>",
            "istanbul", "ışık",
        ])
        guard let vocab = ContextVocab(data: data) else {
            return XCTFail("Failed to decode ContextVocab")
        }
        XCTAssertEqual(vocab.id(of: "İstanbul"), 9)
        XCTAssertEqual(vocab.id(of: "istanbul"), 9)
        XCTAssertEqual(vocab.id(of: "Işık"), 10)
        XCTAssertEqual(vocab.id(of: "ışık"), 10)
    }

    func testNeuralModelCacheEvictsPreviousLanguageWhenMissing() {
        let cache = KeyboardViewController.NeuralModelCache()
        cache.evict()
        XCTAssertNil(cache.residentKey)

        let missingResources = LanguagePackStore.Resources(
            language: .es,
            lexiconURL: URL(fileURLWithPath: "/nonexistent/es.lexicon"),
            ngramURL: nil,
            usesEnglishNeuralLM: false
        )
        XCTAssertNil(KeyboardViewController.resolveNeuralModel(for: missingResources, bundle: .main))
        XCTAssertNil(KeyboardViewController.sharedNeuralModelCache.residentKey)
    }

    func testNonEnglishMarginalUnigramAdaptationUsesActiveLexicon() throws {
        let lexData = try LexiconBuilder.build([
            .init(spelling: "bonjour", count: 100),
            .init(spelling: "monde", count: 90),
        ])
        guard let lexicon = Lexicon(data: lexData) else {
            return XCTFail("Failed to build French test lexicon")
        }
        XCTAssertNotNil(lexicon.spelling(atEntry: 0))
        XCTAssertNil(lexicon.entryIndex(ofLowercased: "the"))
    }

    func testRegionalEnglishPackPrefersDedicatedNeuralModelAndFallsBackWhenAbsent() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appending(path: "lp-engb-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "colour", count: 100),
            .init(spelling: "favourite", count: 80),
        ])
        try LanguagePackStore.installPack(
            for: .enGB,
            lexiconData: lexData,
            ngramData: nil,
            container: container
        )
        let fallback = LanguagePackStore.resolveResources(for: .enGB, container: container)
        XCTAssertNil(fallback?.neuralModelURL)
        XCTAssertTrue(fallback?.usesEnglishNeuralLM ?? false)

        let src = container.appending(path: "en-GB.mlmodelc")
        try manager.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: src.appending(path: "coremldata.bin"))
        let archive = try CompiledModelArchive.pack(directory: src)
        let vocabData = ContextVocab.build(words: [
            "<pad>", "<s>", "<unk>", "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>",
            "colour", "favourite",
        ])
        try LanguagePackStore.installPack(
            for: .enGB,
            lexiconData: lexData,
            ngramData: nil,
            neuralModelArchiveData: archive,
            neuralVocabData: vocabData,
            container: container
        )
        let dedicated = LanguagePackStore.resolveResources(for: .enGB, container: container)
        XCTAssertNotNil(dedicated?.neuralModelURL)
        XCTAssertNotNil(dedicated?.neuralVocabURL)
        XCTAssertFalse(dedicated?.usesEnglishNeuralLM ?? true)
    }
}
