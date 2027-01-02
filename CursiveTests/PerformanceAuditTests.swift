@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import os
import Testing

@MainActor
@Suite(.serialized)
struct PerformanceAuditTests {
    private struct ContextCallRecord: Sendable {
        var candidates: [String]
        var context: [String]
    }

    private nonisolated final class CountingContextModel: ContextModel, @unchecked Sendable {
        private let scores: [String: Float]
        private let defaultScore: Float
        private let lock = OSAllocatedUnfairLock<[ContextCallRecord]>(initialState: [])

        init(scores: [String: Float] = [:], defaultScore: Float = -6.0) {
            self.scores = scores
            self.defaultScore = defaultScore
        }

        var calls: [ContextCallRecord] {
            lock.withLock { $0 }
        }

        func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
            lock.withLock { $0.append(ContextCallRecord(candidates: candidates, context: context)) }
            return candidates.map { scores[$0] ?? defaultScore }
        }

        func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
            logProbabilities(of: candidates, after: context)
        }

        func predictions(after _: [String], limit _: Int) -> [String] { [] }
    }

    private nonisolated final class ConcurrentUpdateMockClient: LanguageAssetPackClient, @unchecked Sendable {
        private let versions: [KeyboardLanguage: Int]
        private let state = OSAllocatedUnfairLock<(inFlight: Int, peak: Int)>(initialState: (0, 0))

        init(versions: [KeyboardLanguage: Int]) {
            self.versions = versions
        }

        var peakConcurrency: Int {
            state.withLock { $0.peak }
        }

        func downloadPack(
            for _: KeyboardLanguage,
            onProgress _: @escaping @Sendable (Double) -> Void
        ) async throws -> DownloadedLanguagePack {
            throw CancellationError()
        }

        func availableUpdateVersion(for language: KeyboardLanguage, installedVersion: Int?) async -> Int? {
            state.withLock { value in
                value.inFlight += 1
                value.peak = max(value.peak, value.inFlight)
            }
            defer {
                state.withLock { value in
                    value.inFlight -= 1
                }
            }
            try? await Task.sleep(for: .milliseconds(40))
            guard let latest = versions[language] else { return nil }
            if let installedVersion {
                return latest > installedVersion ? latest : nil
            }
            return latest
        }

        func removeRemotePack(for _: KeyboardLanguage) async {}
    }

    @Test func elasticBoundaryMakesZeroContextCallsWithoutCandidates() throws {
        let lexiconData = try LexiconBuilder.build([
            .init(spelling: "hello", count: 500),
            .init(spelling: "world", count: 500),
        ])
        let lexicon = try #require(Lexicon(data: lexiconData))
        let model = CountingContextModel()
        let boundary = Autocorrection.ElasticBoundaryContext(leftWord: "hello", rightWord: "world")
        let result = Autocorrection.elasticBoundaryCorrection(
            for: boundary,
            lexicons: [lexicon],
            strength: .balanced,
            isUserWord: { _ in false },
            isDemoted: { _ in false },
            atSentenceStart: false,
            before: ["say"],
            model: model
        )
        #expect(result == nil)
        #expect(model.calls.isEmpty, "ordinary word pairs should incur zero ContextModel calls")
    }

    @Test func elasticBoundaryBatchesContextQueriesWhenCandidatesExist() throws {
        let lexiconData = try LexiconBuilder.build([
            .init(spelling: "the", count: 1000),
            .init(spelling: "about", count: 900),
            .init(spelling: "out", count: 600),
            .init(spelling: "a", count: 1000),
        ])
        let lexicon = try #require(Lexicon(data: lexiconData))
        let model = CountingContextModel(scores: ["about": -0.5, "a": -6.0, "out": -6.0])
        let boundary = Autocorrection.ElasticBoundaryContext(leftWord: "a", rightWord: "out")
        let revision = Autocorrection.elasticBoundaryCorrection(
            for: boundary,
            lexicons: [lexicon],
            strength: .balanced,
            isUserWord: { _ in false },
            isDemoted: { _ in false },
            atSentenceStart: false,
            before: ["talk"],
            model: model
        )
        #expect(revision?.replacement == "about")
        let calls = model.calls
        #expect(calls.count <= 2, "expected batched context lookup plus right-word lookup, got \(calls.count)")
        let baseCalls = calls.filter { $0.context == ["talk"] }
        #expect(baseCalls.count == 1)
        #expect(baseCalls.first?.candidates.contains("a") == true)
        #expect(baseCalls.first?.candidates.contains("about") == true)
    }

    @Test func reverseSpellingIndexEvictsAndRebuildsCleanly() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "你好", count: 500, explicitKey: "nihao"),
            .init(spelling: "世界", count: 400, explicitKey: "shijie"),
            .init(spelling: "日本", count: 450, explicitKey: "nihon"),
        ])
        let lexicon = try #require(Lexicon(data: data))
        #expect(!lexicon.isReverseIndexBuilt)
        let first = try #require(lexicon.entryIndex(ofLowercased: "世界"))
        #expect(lexicon.isReverseIndexBuilt)
        lexicon.clearTransientCaches()
        #expect(!lexicon.isReverseIndexBuilt)
        let second = try #require(lexicon.entryIndex(ofLowercased: "世界"))
        #expect(first == second)
        #expect(lexicon.isReverseIndexBuilt)
    }

    @Test func suggestedLessCacheIsolatesAcrossLanguageSwitchesAndCachesOffensiveWords() throws {
        let previous = KeyboardViewController.sharedOffensiveWords
        defer { KeyboardViewController.sharedOffensiveWords = previous }
        KeyboardViewController.sharedOffensiveWords = nil

        let harness = try KeyboardHarness()
        defer { harness.close() }
        let controller = harness.controller
        controller.keyboardView.settings.offensiveWords = .slurs

        let englishWords = controller.offensiveWordsToSuggestLess
        let englishAgain = controller.suggestedLessWords
        #expect(controller.suggestedLessCache.offensive?.key.learningScope == "en")
        #expect(englishWords == controller.offensiveWordsToSuggestLess)
        #expect(englishAgain.isSuperset(of: englishWords))

        controller.applyActiveLanguage(.th)
        let thaiWords = controller.offensiveWordsToSuggestLess
        #expect(controller.suggestedLessCache.offensive?.key.learningScope == "th")
        #expect(thaiWords == controller.offensiveWordsToSuggestLess)
        #expect(controller.suggestedLessWords.isSuperset(of: thaiWords))
        if !englishWords.isEmpty {
            #expect(thaiWords != englishWords)
        }

        controller.applyActiveLanguage(.enUS)
        #expect(controller.offensiveWordsToSuggestLess == englishWords)
        #expect(controller.suggestedLessCache.offensive?.key.learningScope == "en")
    }

    @Test func thaiSegmenterIncrementalDPMatchesExpectedAndStaysFast() throws {
        let lexiconData = try LexiconBuilder.build([
            .init(spelling: "สวัสดี", count: 500),
            .init(spelling: "ประเทศไทย", count: 480),
            .init(spelling: "ภาษาไทย", count: 470),
            .init(spelling: "ขอบคุณ", count: 460),
            .init(spelling: "ครับ", count: 450),
            .init(spelling: "ค่ะ", count: 440),
            .init(spelling: "วัน", count: 420),
            .init(spelling: "นี้", count: 430),
            .init(spelling: "มาก", count: 410),
        ], script: .thai)
        let lexicon = try #require(Lexicon(data: lexiconData))
        let phrase = "สวัสดีครับวันนี้ขอบคุณมากประเทศไทยภาษาไทย"
        let segmented = ThaiSegmenter.segment(phrase, lexicons: [lexicon])
        #expect(segmented == ["สวัสดี", "ครับ", "วัน", "นี้", "ขอบคุณ", "มาก", "ประเทศไทย", "ภาษาไทย"])

        let unknownRun = ThaiSegmenter.segment("สวัสดีซซขอบคุณ", lexicons: [lexicon])
        #expect(unknownRun == ["สวัสดี", "ซซ", "ขอบคุณ"])

        let longRun = String(repeating: "สวัสดีครับวันนี้ขอบคุณมาก", count: 3)
        let start = ProcessInfo.processInfo.systemUptime
        var analyses = 0
        for _ in 0 ..< 20 {
            let analysis = ThaiSegmenter.analyze(before: longRun, lexicons: [lexicon])
            if !analysis.context.isEmpty || !analysis.activePrefix.isEmpty {
                analyses += 1
            }
        }
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        #expect(analyses == 20)
        #expect(elapsedMs < 2000, "20x 64-scalar Thai analyses took \(elapsedMs) ms")
    }

    @Test func composersRespectCandidateQualityAndContextBudgetOnLongPreedit() throws {
        var words: [LexiconBuilder.Word] = []
        for idx in 0 ..< 22 {
            words.append(.init(spelling: "拼\(idx)", count: Double(220 - idx), explicitKey: "pin"))
            words.append(.init(spelling: "漢\(idx)", count: Double(220 - idx), explicitKey: "kan"))
        }
        words.append(.init(spelling: "拼音", count: 500, explicitKey: "pinyin"))
        words.append(.init(spelling: "漢字", count: 500, explicitKey: "kanji"))
        let lexicon = try #require(Lexicon(data: try LexiconBuilder.build(words)))

        let pinyinModel = CountingContextModel()
        let pinyinCandidates = PinyinComposer.candidates(
            for: "pinyinpinpinyinpinpinyin",
            lexicons: [lexicon],
            contextModel: pinyinModel,
            before: ["ctx"]
        )
        #expect(!pinyinCandidates.isEmpty)
        #expect(pinyinCandidates.first?.text.contains("拼音") == true)
        #expect(pinyinModel.calls.allSatisfy { $0.candidates.count <= SuggestionBarView.maxSlots })

        let japaneseModel = CountingContextModel()
        let japaneseCandidates = JapaneseComposer.candidates(
            forHiragana: "かんじかんかんじかんかんじかんかんじかん",
            lexicons: [lexicon],
            contextModel: japaneseModel,
            before: ["ctx"]
        )
        #expect(!japaneseCandidates.isEmpty)
        #expect(japaneseCandidates.first?.text.contains("漢字") == true)
        #expect(japaneseModel.calls.allSatisfy { $0.candidates.count <= SuggestionBarView.maxSlots })
    }

    @Test func languagePackManagerChecksUpdatesConcurrently() async throws {
        let container = FileManager.default.temporaryDirectory.appending(path: "perf-lp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)

        let languages: [KeyboardLanguage] = [.frFR, .de, .es, .it]
        let lexData = try LexiconBuilder.build([.init(spelling: "bonjour", count: 200)])
        for lang in languages {
            try LanguagePackStore.installPack(
                for: lang, lexiconData: lexData, ngramData: nil, version: 1, container: container
            )
        }
        let client = ConcurrentUpdateMockClient(versions: [.frFR: 2, .de: 1, .es: 3, .it: 4])
        let manager = LanguagePackManager(client: client, containerURL: container)
        let updates = await manager.checkForUpdates()
        #expect(updates == [.frFR, .it, .es].sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        })
        #expect(client.peakConcurrency >= 2, "expected concurrent update queries, peak was \(client.peakConcurrency)")
    }
}
