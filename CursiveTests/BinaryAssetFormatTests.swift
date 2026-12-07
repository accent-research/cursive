@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The neural context model's binary assets: `ContextVocab`'s packed vocabulary (binary and text
/// round-trips) and the CNG3 version-4 header's precomputed unigram normalizer.
struct BinaryAssetFormatTests {
    static let words = ["<pad>", "<s>", "<unk>", "hello", "don't", "café", "world"]

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "cursive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The packed `.cvoc` and the plain-text `vocab.txt` both load through `ContextVocab(contentsOf:)`
    /// and agree on every lookup: ASCII, uppercase, curly apostrophes, Unicode, special tokens.
    @Test func contextVocabBinaryAndTextRoundTrip() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binaryURL = directory.appending(path: "vocab.cvoc")
        try ContextVocab.build(words: Self.words).write(to: binaryURL)
        let textURL = directory.appending(path: "vocab.txt")
        try Data((Self.words.joined(separator: "\n") + "\n").utf8).write(to: textURL)
        let binary = try #require(ContextVocab(contentsOf: binaryURL))
        let text = try #require(ContextVocab(contentsOf: textURL))
        #expect(binary.count == Self.words.count)
        #expect(text.count == Self.words.count + 1)
        #expect(text.isEmptyWord(at: Self.words.count))
        for word in ["hello", "HELLO", "don’t", "café", "world"] {
            let id = try #require(binary.id(of: word))
            #expect(id == text.id(of: word))
            #expect(binary.word(at: Int(id)) == word.lowercased().replacingOccurrences(of: "’", with: "'"))
        }
        for special in ["<pad>", "<s>", "<unk>"] {
            #expect(binary.id(of: special) == nil)
            #expect(text.id(of: special) == nil)
        }
        #expect(binary.id(of: "zzz") == nil)
        #expect(binary.word(at: -1) == "")
        #expect(binary.word(at: binary.count) == "")
    }

    /// A tiny lexicon: alpha, beta, gamma (entries 0–2), then `<s>` (3) and `<unk>` (4), with its
    /// pool size (the CNG3 header records it).
    private func lexicon() throws -> (Lexicon, Int) {
        let data = try LexiconBuilder.build([
            LexiconBuilder.Word(spelling: "alpha", count: 3),
            LexiconBuilder.Word(spelling: "beta", count: 2),
            LexiconBuilder.Word(spelling: "gamma", count: 1),
        ])
        let lexicon = try #require(Lexicon(data: data))
        let pool = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) })
        return (lexicon, pool)
    }

    /// A synthetic CNG3 table: 5 words (3 entries + `<s>` + `<unk>`), no bigrams, contexts or
    /// trigrams, a 1-level codebook, quantised unigrams [10, 20, 30, 40, 50]. Version 4 packs the
    /// normalizer in the header (44 bytes); version 3's header is 40 bytes.
    private func table(version: Int, normalizer: Float, pool: Int) -> Data {
        let step: Float = 0.1
        var file = Data("CNG3".utf8)
        func append(_ value: some FixedWidthInteger) {
            Swift.withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        func append(_ value: Float) {
            Swift.withUnsafeBytes(of: value.bitPattern.littleEndian) { file.append(contentsOf: $0) }
        }
        append(UInt32(version))
        for value in [5, 0, 0, 0, 1] { append(UInt32(value)) } // words, bigrams, contexts, trigrams, levels
        append(step)
        append(UInt32(3)) // lexicon entries
        append(UInt32(pool))
        if version == 4 { append(normalizer) }
        file.append(contentsOf: [10, 20, 30, 40, 50, 0, 0, 0]) // quantised unigrams, padded to 4
        append(Float(0)) // bigram codebook
        append(Float(0)) // trigram codebook
        for _ in 0 ..< 12 { append(UInt32(0)) } // bigram and context starts (words + 1 each)
        append(UInt32(0)) // trigram start (contexts + 1)
        return file
    }

    /// The version-4 header's normalizer is used as-is; the version-3 table recomputes the same
    /// value, so the two models agree on `unigramNormalizer` and every unigram score.
    @Test func ngramCNG3Version4UsesHeaderUnigramNormalizer() throws {
        let (lexicon, pool) = try lexicon()
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let step: Float = 0.1
        let expected = Float(log([10, 20, 30].map { exp(-Double($0) * Double(step)) }.reduce(0, +)))
        let v3URL = directory.appending(path: "v3.ngram")
        try table(version: 3, normalizer: expected, pool: pool).write(to: v3URL)
        let v4URL = directory.appending(path: "v4.ngram")
        try table(version: 4, normalizer: expected, pool: pool).write(to: v4URL)
        let modelV3 = try #require(NGramModel(contentsOf: v3URL, lexicon: lexicon))
        let modelV4 = try #require(NGramModel(contentsOf: v4URL, lexicon: lexicon))
        #expect(modelV4.unigramNormalizer == expected)
        #expect(modelV3.unigramNormalizer == modelV4.unigramNormalizer)
        #expect(modelV3.unigramLogProbability(of: "alpha") == modelV4.unigramLogProbability(of: "alpha"))
        let alphaIndex = try #require(lexicon.entryIndex(ofLowercased: "alpha"))
        let alphaQuant = Float([10, 20, 30][alphaIndex])
        #expect(modelV4.unigramLogProbability(of: "alpha") == -alphaQuant * step - expected)
    }
}
