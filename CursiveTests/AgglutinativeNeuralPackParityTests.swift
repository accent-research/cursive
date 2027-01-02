@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Pass #2 (`docs/decisions.md` 2027-01-02): verifies Swift `ContextVocab` morphological `<unk-*>`
/// bucketing matches `training/cursive_train/morph_unk.py` bit-for-bit across all 12 agglutinative
/// languages, and loads all 12 real exported `v4` `fp16` Core ML packs when present locally to
/// confirm PyTorch `fp32` ↔ Core ML `fp16` log-probability parity and non-special predictions.
struct AgglutinativeNeuralPackParityTests {
    struct OOVCheck: Sendable {
        let word: String
        let midID: Int32
        let startID: Int32
        let nfdMidID: Int32
    }

    struct TargetGolden: Sendable {
        let word: String
        let id: Int32
        let logProb: Float
    }

    struct PackGolden: Sendable {
        let language: KeyboardLanguage
        let firstWordIndex: Int
        let vocabCount: Int
        let specials: [String]
        let context: [String]
        let targets: [TargetGolden]
        let topWord: String
        let topLogProb: Float
        let oovChecks: [OOVCheck]
    }

    private static let repoRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static var packsDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["CURSIVE_PACKS_DIR"], !env.isEmpty {
            return URL(filePath: env)
        }
        return repoRoot.appending(path: "ThirdParty/LanguagePacks")
    }

    static let goldens: [PackGolden] = turkicAndUralicGoldens + otherAgglutinativeGoldens

    @Test func morphRuleBucketingMatchesPythonAcrossAll12Languages() throws {
        #expect(Self.goldens.count == 12)
        for golden in Self.goldens {
            let vocab = try #require(ContextVocab(data: ContextVocab.build(words: golden.specials + ["seedword"])))
            #expect(vocab.firstWordIndex == golden.firstWordIndex, "\(golden.language.rawValue) firstWordIndex")
            for check in golden.oovChecks {
                #expect(
                    vocab.tokenID(of: check.word, isSentenceStart: false) == check.midID,
                    "\(golden.language.rawValue) mid '\(check.word)'"
                )
                #expect(
                    vocab.tokenID(of: check.word, isSentenceStart: true) == check.startID,
                    "\(golden.language.rawValue) start '\(check.word)'"
                )
                let nfd = check.word.decomposedStringWithCanonicalMapping
                #expect(
                    vocab.tokenID(of: nfd, isSentenceStart: false) == check.nfdMidID,
                    "\(golden.language.rawValue) NFD '\(check.word)'"
                )
            }
        }
    }

    @Test func realExportedV4AgglutinativePacksLoadAndMatchPyTorchLogProbs() throws {
        let manager = FileManager.default
        let packsDir = Self.packsDirectory
        let sample = packsDir.appending(path: "tr/tr.mlmodelc.pack")
        guard manager.fileExists(atPath: sample.path) else {
            if ProcessInfo.processInfo.environment["CURSIVE_PACKS_DIR"] != nil {
                Issue.record("CURSIVE_PACKS_DIR set but missing exported v4 packs at \(packsDir.path)")
            }
            return
        }
        let container = manager.temporaryDirectory.appending(path: "v4-parity-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: container) }
        for golden in Self.goldens {
            try verifyRealPack(golden, packsDir: packsDir, container: container)
        }
    }

    private func verifyRealPack(_ golden: PackGolden, packsDir: URL, container: URL) throws {
        let code = golden.language.rawValue
        let dir = packsDir.appending(path: code)
        try LanguagePackStore.installPack(
            for: golden.language,
            lexiconData: Data(contentsOf: dir.appending(path: "\(code).lexicon")),
            ngramData: Data(contentsOf: dir.appending(path: "\(code).ngram")),
            neuralModelArchiveData: Data(contentsOf: dir.appending(path: "\(code).mlmodelc.pack")),
            neuralVocabData: Data(contentsOf: dir.appending(path: "\(code).cvoc")),
            version: 4,
            container: container
        )
        let res = try #require(LanguagePackStore.resolveResources(for: golden.language, container: container))
        let lex = try #require(Lexicon(contentsOf: res.lexiconURL))
        let ngram = try #require(res.ngramURL.flatMap { NGramModel(contentsOf: $0, lexicon: lex) })
        let modelURL = try #require(res.neuralModelURL)
        let vocabURL = try #require(res.neuralVocabURL)
        let neural = try #require(NeuralContextModel(compiledModelURL: modelURL, vocabularyURL: vocabURL))
        #expect(neural.vocab.count == golden.vocabCount, "\(code) vocab count")
        #expect(neural.vocab.firstWordIndex == golden.firstWordIndex, "\(code) firstWordIndex")
        for check in golden.oovChecks {
            #expect(
                neural.vocab.tokenID(of: check.word, isSentenceStart: false) == check.midID,
                "\(code) \(check.word)"
            )
        }
        let probs = try #require(neural.logProbabilities(of: golden.targets.map(\.word), after: golden.context))
        for (target, actualOpt) in zip(golden.targets, probs) {
            let actual = try #require(actualOpt, "\(code) missing target \(target.word)")
            #expect(abs(actual - target.logProb) < 0.06, "\(code) \(target.word): got \(actual) vs \(target.logProb)")
        }
        let topProb = try #require(neural.logProbabilities(of: [golden.topWord], after: golden.context)?.first ?? nil)
        #expect(abs(topProb - golden.topLogProb) < 0.06, "\(code) top \(golden.topWord): \(topProb)")
        let blended = BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        let preds = blended.predictions(after: golden.context, limit: SuggestionBarView.maxSlots)
        #expect(preds.count == SuggestionBarView.maxSlots, "\(code) expected 15 blended predictions")
        #expect(preds.allSatisfy { !$0.hasPrefix("<") && !$0.isEmpty }, "\(code) leaked special token")
    }
}
