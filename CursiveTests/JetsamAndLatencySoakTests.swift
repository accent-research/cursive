@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Pass #3 (`docs/decisions.md` 2027-01-02): maxed personalization stores (`20K` words with `5K`
/// protected OOVs, `10K` pairs, `256` session triples), 15-slot bar rendering, `CoreMLSwipeReranker`,
/// and `28` rapid multi-script language switches verifying single-resident LM plateau and p95 latency.
@MainActor
@Suite(.serialized)
struct JetsamAndLatencySoakTests {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
    private static let switchSequence: [KeyboardLanguage] = [.enUS, .tr, .ko, .ja, .zhHans, .hi, .th]

    private static let repoRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static var packsDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["CURSIVE_PACKS_DIR"], !env.isEmpty {
            return URL(filePath: env)
        }
        return repoRoot.appending(path: "ThirdParty/LanguagePacks")
    }

    private static func makeWord(prefix: String, index: Int) -> String {
        let first = alphabet[index % 26]
        let second = alphabet[(index / 26) % 26]
        let third = alphabet[(index / 676) % 26]
        return "\(prefix)\(first)\(second)\(third)"
    }

    private struct MaxedStores {
        let words: LearnedWords
        let phrases: LearnedPhrases
        let session: SessionCache
    }

    private static func populateMaxedStores(directory: URL) -> MaxedStores {
        let words = LearnedWords(directory: directory, loadFromDisk: false)
        for idx in 0 ..< 5_200 {
            let word = makeWord(prefix: "ov", index: idx)
            words.counts[word] = 2 + (idx % 10)
            words.oovKeys.insert(word)
        }
        for idx in 0 ..< 16_800 {
            let word = makeWord(prefix: "kv", index: idx)
            words.counts[word] = 10 + (idx % 200)
            words.knownInLexiconKeys.insert(word)
        }
        words.pruneCounts(preserving: "ovaaa")
        let phrases = LearnedPhrases(directory: directory, loadFromDisk: false)
        for idx in 0 ..< 10_500 {
            phrases.record(makeWord(prefix: "np", index: idx), after: makeWord(prefix: "pv", index: idx % 100))
        }
        var session = SessionCache()
        for idx in 0 ..< 260 {
            let first = makeWord(prefix: "sa", index: idx)
            let second = makeWord(prefix: "sb", index: idx)
            let third = makeWord(prefix: "sc", index: idx)
            session.recordWord(first, weight: 1)
            session.recordPair(second, after: first)
            session.recordTriple(third, after: first, and: second)
        }
        #expect(words.counts.count == LearnedWords.capacity)
        #expect(words.oovKeys.intersection(Set(words.counts.keys)).count == LearnedWords.protectedOOVCapacity)
        #expect(phrases.pairCount >= LearnedPhrases.capacity * 9 / 10 && phrases.pairCount <= LearnedPhrases.capacity)
        #expect(session.totalWords == SessionCache.maxWords)
        #expect(session.pairCount == SessionCache.maxPairs)
        #expect(session.tripleCount == SessionCache.maxTriples)
        return MaxedStores(words: words, phrases: phrases, session: session)
    }

    private static func seedPacks(in container: URL) throws {
        let realDir = packsDirectory
        let manager = FileManager.default
        let fallbackWords: [KeyboardLanguage: [LexiconBuilder.Word]] = [
            .tr: [.init(spelling: "merhaba", count: 500), .init(spelling: "selam", count: 400)],
            .ko: [.init(spelling: "안녕", count: 500), .init(spelling: "감사", count: 400)],
            .ja: [.init(spelling: "日本", count: 500, explicitKey: "nihon")],
            .zhHans: [.init(spelling: "你好", count: 500, explicitKey: "nihao")],
            .hi: [.init(spelling: "नमस्ते", count: 500, explicitKey: "namaste")],
            .th: [.init(spelling: "สวัสดี", count: 500)],
        ]
        for (lang, words) in fallbackWords {
            let code = lang.rawValue
            let src = realDir.appending(path: code)
            let lexSrc = src.appending(path: "\(code).lexicon")
            if manager.fileExists(atPath: lexSrc.path) {
                // Intentionally keep `.th` lexicon-only to regression-test eviction when switching
                // from a neural pack (`.hi`) to a pack without an n-gram / neural model.
                let includeContext = lang != .th
                let ngSrc = src.appending(path: "\(code).ngram")
                let packSrc = src.appending(path: "\(code).mlmodelc.pack")
                let cvocSrc = src.appending(path: "\(code).cvoc")
                let connSrc = src.appending(path: "\(code).conn")
                let pairSrc = src.appending(path: "\(code).pair")
                try LanguagePackStore.installPack(
                    for: lang,
                    lexiconData: Data(contentsOf: lexSrc),
                    ngramData: includeContext && manager.fileExists(atPath: ngSrc.path)
                        ? Data(contentsOf: ngSrc) : nil,
                    connectionData: manager.fileExists(atPath: connSrc.path) ? Data(contentsOf: connSrc) : nil,
                    transliteratorData: manager.fileExists(atPath: pairSrc.path) ? Data(contentsOf: pairSrc) : nil,
                    neuralModelArchiveData: includeContext && manager.fileExists(atPath: packSrc.path)
                        ? Data(contentsOf: packSrc) : nil,
                    neuralVocabData: includeContext && manager.fileExists(atPath: cvocSrc.path)
                        ? Data(contentsOf: cvocSrc) : nil,
                    version: 4,
                    container: container
                )
            } else {
                let data = try LexiconBuilder.build(words, script: lang.usesComposition ? .latin : lang.script)
                try LanguagePackStore.installPack(for: lang, lexiconData: data, ngramData: nil, container: container)
            }
        }
    }

    private struct CycleMemory {
        var cycle1 = 0.0
        var cycle2 = 0.0
        var cycle3 = 0.0
        var cycle4 = 0.0
    }

    @Test func maxedPersonalizedStoresAndRapidLanguageSwitchesStayWithinMemoryAndLatencyBudget() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "jetsam-soak-\(UUID().uuidString)")
        let packsDir = root.appending(path: "packs")
        let learnDir = root.appending(path: "learn")
        try FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: learnDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.seedPacks(in: packsDir)

        weak var weakController: KeyboardViewController?
        var memory = CycleMemory()
        var latenciesMs: [Double] = []
        try autoreleasepool {
            let keyboard = try KeyboardHarness()
            weakController = keyboard.controller
            let env = try #require(keyboard.controller.testEnvironment)
            env.languagePacksContainerURL = packsDir
            env.learningDirectory = learnDir
            if let appex = TestModels.appex, let bundle = Bundle(url: appex) {
                env.resourceBundle = bundle
            }
            let baseLex = try #require(keyboard.controller.lexicon)
            let engine = try #require(TestModels.engine(lexicon: baseLex))
            let maxed = Self.populateMaxedStores(directory: learnDir)
            engine.unigramTable = UserUnigramTable(learnedCounts: maxed.words.counts, lexicon: baseLex)
            engine.phraseTable = maxed.phrases.table
            engine.sessionCache = maxed.session
            keyboard.controller.decoderEngine = engine
            keyboard.controller.sessionCache = maxed.session
            let stats = runSwitchCycles(on: keyboard, latenciesMs: &latenciesMs, memory: &memory)
            #expect(stats.switches == 28)
            KeyboardViewController.sharedNeuralModelCache.evict()
            keyboard.controller.handleMemoryWarning()
            #expect(KeyboardViewController.sharedNeuralModelCache.residentKey == nil)
            keyboard.close()
            keyboard.controller.viewDidDisappear(false)
            keyboard.controller.view.removeFromSuperview()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        verifyMetrics(latenciesMs: latenciesMs, memory: memory, leaked: weakController != nil)
    }

    private func verifyMetrics(latenciesMs: [Double], memory: CycleMemory, leaked: Bool) {
        let sorted = latenciesMs.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let steadyDelta = memory.cycle4 - memory.cycle2
        let totalDelta = memory.cycle4 - memory.cycle1
        print(String(
            format: "Jetsam soak: c1=%.2f c2=%.2f c3=%.2f c4=%.2f steady=%.2f MB total=%.2f MB p50=%.2f ms p95=%.2f ms",
            memory.cycle1, memory.cycle2, memory.cycle3, memory.cycle4, steadyDelta, totalDelta, p50, p95
        ))
        #expect(steadyDelta < 5.0, "steady-state footprint grew \(steadyDelta) MB (cycle 2->4)")
        #expect(totalDelta < 12.0, "footprint grew \(totalDelta) MB (cycle 1->4)")
        #expect(p95 < 25.0, "maxed 15-slot prediction + bar render p95 \(p95) ms exceeded 25 ms")
        #expect(!leaked, "KeyboardViewController leaked after soak session")
    }

    private func runSwitchCycles(
        on keyboard: KeyboardHarness,
        latenciesMs: inout [Double],
        memory: inout CycleMemory
    ) -> (switches: Int, dummy: Int) {
        let controller = keyboard.controller
        var switches = 0
        var totalPreds = 0
        let sampleKeys = keyboard.controller.keyboardView.swipeKeys()
        let samplePath = SwipePath(
            points: [
                SwipePoint(x: 0.2, y: 0.5, time: 0.0),
                SwipePoint(x: 0.5, y: 0.5, time: 0.08),
                SwipePoint(x: 0.8, y: 0.5, time: 0.16),
            ],
            width: 393, height: 220
        )
        for cycle in 1 ... 4 {
            for lang in Self.switchSequence {
                autoreleasepool {
                    controller.applyActiveLanguage(lang)
                    let resident = KeyboardViewController.sharedNeuralModelCache.residentKey
                    if lang == .th {
                        #expect(resident == nil, "cycle \(cycle) lexicon-only th failed to evict \(resident ?? "")")
                    } else if let resident {
                        let expected = lang == .enUS ? "en" : lang.rawValue
                        #expect(resident == expected, "cycle \(cycle) lang=\(lang.rawValue) got resident=\(resident)")
                    }
                    let start = ProcessInfo.processInfo.systemUptime
                    let preds = controller.decoderEngine?.personalizedPredictions(
                        after: ["we", "will"], demoted: [], limit: SuggestionBarView.maxSlots
                    ) ?? []
                    controller.suggestionBar.showPredictions(preds)
                    latenciesMs.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    totalPreds += preds.count
                    if lang == .enUS, !sampleKeys.isEmpty {
                        _ = controller.decoderEngine?.decode(samplePath, keys: sampleKeys, context: ["we"])
                    }
                    switches += 1
                }
            }
            let footprintMB = MemoryFootprint.megabytes()
            print(String(format: "Jetsam cycle %d: %.2f MB (resident=%@)",
                         cycle, footprintMB, KeyboardViewController.sharedNeuralModelCache.residentKey ?? "nil"))
            switch cycle {
            case 1: memory.cycle1 = footprintMB
            case 2: memory.cycle2 = footprintMB
            case 3: memory.cycle3 = footprintMB
            default: memory.cycle4 = footprintMB
            }
        }
        return (switches, totalPreds)
    }
}
