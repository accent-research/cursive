@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

actor AsyncGate {
    private var entered = false
    private var opened = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        enterWaiter?.resume()
        enterWaiter = nil
        if opened { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enterWaiter = $0 }
    }

    func open() {
        opened = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

@MainActor
final class AsyncIOFixture {
    let dir: URL
    let personalURL: URL
    let changesURL: URL
    let state: BackgroundIOState

    init(loadFromDisk: Bool = false) {
        dir = FileManager.default.temporaryDirectory.appending(path: "bio-fixture-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pURL = dir.appending(path: "personal-dictionary.txt")
        let cURL = dir.appending(path: "dictionary-changes.txt")
        personalURL = pURL
        changesURL = cURL
        state = BackgroundIOState(
            learnedWords: LearnedWords(directory: dir, loadFromDisk: loadFromDisk),
            learnedPhrases: LearnedPhrases(directory: dir, loadFromDisk: loadFromDisk),
            didLoadLearningStores: loadFromDisk,
            personalDictionaryURL: { pURL },
            dictionaryChangesURL: { cURL }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: dir)
    }

    func makeController(
        text: String = "",
        lexicon: Lexicon? = nil,
        sharedState: BackgroundIOState? = nil
    ) -> KeyboardViewController {
        let env = KeyboardTestEnvironment(field: FakeTextField(text: text), settings: .defaults, lexicon: lexicon)
        env.backgroundIO = sharedState ?? state
        let controller = KeyboardViewController()
        controller.testEnvironment = env
        return controller
    }

    func writePersonalWords(_ words: [String], timestamp: Date? = nil) throws {
        try PersonalDictionary(words: words).save(to: personalURL)
        if let timestamp {
            try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: personalURL.path)
        }
    }

    struct SeededPair {
        var previous: String
        var word: String
        var count: Int
    }

    func seedLearningDisk(
        words: [String: Int] = [:],
        pairs: [SeededPair] = [],
        personalSeen: [String]? = nil
    ) {
        let wStore = LearnedWords(directory: dir)
        for (word, count) in words {
            wStore.record(word, weight: count)
        }
        if let personalSeen {
            wStore.notePersonalWords(personalSeen)
        }
        wStore.save(inBackground: false)

        let pStore = LearnedPhrases(directory: dir)
        for pair in pairs {
            for _ in 0 ..< pair.count {
                pStore.record(pair.word, after: pair.previous)
            }
        }
        pStore.save(inBackground: false)
    }
}

@MainActor
func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() {
        #expect(Date() < deadline, "Timed out waiting for async condition")
        if Date() >= deadline { return }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@Suite(.serialized)
@MainActor
struct BackgroundIORaceTests {
    @Test func backgroundSaveBeforeColdLoadNeverClobbersDiskStores() throws {
        let fixture = AsyncIOFixture()
        var seeded: [String: Int] = [:]
        for index in 0 ..< 25 { seeded["seedword\(String(repeating: "a", count: index + 1))"] = index + 1 }
        var pairs: [AsyncIOFixture.SeededPair] = []
        for index in 0 ..< 15 {
            pairs.append(.init(previous: "alpha", word: "beta\(String(repeating: "z", count: index + 1))", count: 2))
        }
        fixture.seedLearningDisk(words: seeded, pairs: pairs, personalSeen: ["kept"])

        let words = LearnedWords(directory: fixture.dir, loadFromDisk: false)
        let phrases = LearnedPhrases(directory: fixture.dir, loadFromDisk: false)
        words.record("earlyword")
        words.save(inBackground: true)
        phrases.record("earlypair", after: "hello")
        phrases.save(inBackground: true)

        words.save(inBackground: false)
        phrases.save(inBackground: false)
        #expect(words.hasLoadedFromDisk)
        #expect(phrases.hasLoadedFromDisk)

        let reloadedWords = LearnedWords(directory: fixture.dir)
        let reloadedPhrases = LearnedPhrases(directory: fixture.dir)
        #expect(reloadedWords.count(of: "earlyword") == 1)
        #expect(reloadedWords.personalWordsSeen == ["kept"])
        for (word, count) in seeded { #expect(reloadedWords.count(of: word) == count) }
        #expect(reloadedPhrases.count(of: "earlypair", after: "hello") == 1)
        for pair in pairs { #expect(reloadedPhrases.count(of: pair.word, after: pair.previous) == pair.count) }
    }

    @Test func syncSaveRacingInFlightColdLoadNeitherClobbersNorDoubleCounts() async throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(words: ["klingon": 5])
        let gate = AsyncGate()
        fixture.state.onAfterLearningLoad = { await gate.enterAndWait() }
        let controller = fixture.makeController()

        controller.startLearningLoadIfNeeded()
        await gate.waitUntilEntered()
        fixture.state.learnedWords.addDeliberately("vulcan")
        await gate.open()
        try await waitUntil { fixture.state.didLoadLearningStores && !fixture.state.isLoadingLearningStores }

        fixture.state.learnedWords.save(inBackground: false)
        let disk = LearnedWords(directory: fixture.dir)
        #expect(disk.count(of: "klingon") == 5)
        #expect(disk.added.contains("vulcan"))
        #expect(disk.count(of: "vulcan") == LearnedWords.newWordThreshold)
    }

    @Test func appGroupReloadWinningColdStartRaceDetectsDeletedPersonalWord() async throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(
            words: ["oldword": 4, "removedword": 3],
            pairs: [.init(previous: "hello", word: "removedword", count: 5),
                    .init(previous: "hello", word: "oldword", count: 4)],
            personalSeen: ["keptword", "removedword"]
        )
        try fixture.writePersonalWords(["keptword"])
        let gate = AsyncGate()
        fixture.state.onBeforeLearningLoad = { await gate.enterAndWait() }
        let controller = fixture.makeController()

        controller.startLearningLoadIfNeeded()
        await gate.waitUntilEntered()
        controller.reloadAppGroupDictionariesAsync()
        try await waitUntil {
            !fixture.state.isReloadingAppGroupDictionaries && fixture.state.personalDictionaryStamp != nil
        }

        #expect(fixture.state.learnedWords.personalWords == ["keptword"])
        #expect(!fixture.state.learnedWords.hasLoadedFromDisk)
        await gate.open()
        try await waitUntil { fixture.state.didLoadLearningStores && !fixture.state.isLoadingLearningStores }
        fixture.state.learnedWords.save(inBackground: false)
        fixture.state.learnedPhrases.save(inBackground: false)

        let diskWords = LearnedWords(directory: fixture.dir)
        let diskPhrases = LearnedPhrases(directory: fixture.dir)
        #expect(diskWords.count(of: "oldword") == 4)
        #expect(diskWords.count(of: "removedword") == 0)
        #expect(diskWords.personalWordsSeen == ["keptword"])
        #expect(diskPhrases.count(of: "removedword", after: "hello") == 0)
        #expect(diskPhrases.count(of: "oldword", after: "hello") == 4)
    }

    @Test func wipeAllLearningStoresRacingInFlightColdLoadNeverResurrectsData() async throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(words: ["oldword": 6], pairs: [.init(previous: "see", word: "you", count: 4)])
        let gate = AsyncGate()
        fixture.state.onAfterLearningLoad = { await gate.enterAndWait() }
        let controller = fixture.makeController()

        controller.startLearningLoadIfNeeded()
        await gate.waitUntilEntered()
        controller.wipeAllLearningStores()
        await gate.open()
        try await waitUntil { !fixture.state.isLoadingLearningStores }

        #expect(fixture.state.learnedWords.hasLoadedFromDisk)
        #expect(fixture.state.learnedWords.counts.isEmpty)
        #expect(fixture.state.learnedPhrases.pairCount == 0)
        fixture.state.learnedWords.record("postwipe", weight: 2)
        fixture.state.learnedWords.save(inBackground: false)
        let disk = LearnedWords(directory: fixture.dir)
        #expect(disk.count(of: "oldword") == 0)
        #expect(disk.count(of: "postwipe") == 2)
    }
}
