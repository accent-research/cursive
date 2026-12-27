@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Tests for `T2.4`: subtree user-boost shallow fusion inside `CTCBeamSearch` and `CNG3` v5
/// Modified Kneser-Ney 4-gram language models.
@MainActor
struct ShallowFusionAndCNG3v5Tests {
    private static let letters = Array("abcdefghijklmnopqrstuvwxyz")

    private static func fiveLetterWord(index: Int) -> String {
        let first = letters[index % 26]
        let second = letters[(index / 26) % 26]
        let third = letters[(index / 676) % 26]
        let fourth = letters[(index / 17_576) % 26]
        return "\(first)\(second)\(third)\(fourth)z"
    }

    private static func crowdedLogProbs(
        winnerLetter: Int, rivalCount: Int, rivalScore: Float, targetScore: Float
    ) -> [Float] {
        var rows = (0 ..< 5).map { _ in [Float](repeating: -20, count: 27) }
        for letter in 0 ..< rivalCount { rows[0][letter] = rivalScore }
        rows[0][winnerLetter] = targetScore
        rows[1][0] = -0.05
        rows[2][1] = -0.05
        rows[3][2] = -0.05
        rows[4][25] = -0.05
        return rows.flatMap { $0 }
    }

    private func makeRareMainLexicon(rivalCount: Int) throws -> Lexicon {
        var words: [LexiconBuilder.Word] = (0 ..< rivalCount).map {
            .init(spelling: "\(Self.letters[$0])abcz", count: 1_000_000)
        }
        words.append(.init(spelling: "wabcz", count: 50_000))
        words.append(.init(spelling: "zzyzx", count: 1))
        return try #require(Lexicon(data: try LexiconBuilder.build(words)))
    }

    @Test func subtreeShallowFusionRescuesRareInLexiconWordsWithoutMutatingScores() throws {
        let rivalCount = 20
        let mainLex = try makeRareMainLexicon(rivalCount: rivalCount)
        let rivalFreq = try #require(mainLex.lookup("aabcz").first?.frequency)
        let targetFreq = try #require(mainLex.lookup("wabcz").first?.frequency)
        #expect(rivalFreq > targetFreq + 50)

        let emissions = EncoderOutput(
            logProbs: Self.crowdedLogProbs(
                winnerLetter: 22, rivalCount: rivalCount, rivalScore: -0.4, targetScore: -0.9
            ),
            steps: 5, classes: 27
        )
        var params = CTCBeamSearch.Parameters.encoderOnly
        params.beamWidth = 10
        let baseline = CTCBeamSearch(lexicon: mainLex, parameters: params).search(
            emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16
        )
        #expect(!baseline.contains { $0.spelling == "wabcz" })

        let biasTable = try #require(SubtreeBiasTable.build(for: mainLex, entries: [("wabcz", 2.1)]))
        #expect(biasTable.approximateByteSize < 65_536)
        var biasedSearch = CTCBeamSearch(lexicon: mainLex, parameters: params)
        biasedSearch.biasTable = biasTable
        let rescued = biasedSearch.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
        let rescuedTarget = try #require(rescued.first { $0.spelling == "wabcz" })
        let expected = rescuedTarget.ctcLogProb / pow(5.0, params.gamma)
            + params.beta * 5.0 + params.lambda * Double(targetFreq)
        #expect(abs(rescuedTarget.score - expected) < 1e-9)
        for cand in rescued {
            if let baseCand = baseline.first(where: { $0.spelling == cand.spelling }) {
                #expect(abs(cand.score - baseCand.score) < 1e-12)
            }
        }

        // Terminal limit=16 cutoff with 20 rivals surviving beamWidth=100.
        var wideParams = CTCBeamSearch.Parameters.encoderOnly
        wideParams.beamWidth = 100
        let wideBase = CTCBeamSearch(lexicon: mainLex, parameters: wideParams).search(
            emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16
        )
        #expect(!wideBase.contains { $0.spelling == "wabcz" })
        var wideBiased = CTCBeamSearch(lexicon: mainLex, parameters: wideParams)
        wideBiased.biasTable = biasTable
        #expect(wideBiased.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
            .contains { $0.spelling == "wabcz" })
    }

    @Test func denseFiftyThousandWordDictionaryPackRecallMemoryAndSoakedLatency() throws {
        var packWords: [LexiconBuilder.Word] = (0 ..< 24).map {
            .init(spelling: "\(Self.letters[$0])abcz", count: 100)
        }
        packWords.reserveCapacity(50_000)
        var seen = Set(packWords.map(\.spelling))
        var cursor = 0
        while packWords.count < 50_000 {
            let word = Self.fiveLetterWord(index: cursor)
            cursor += 1
            if seen.insert(word).inserted { packWords.append(.init(spelling: word, count: 100)) }
        }
        let packData = try LexiconBuilder.build(packWords, fixedFrequency: 120)
        let pack = try #require(Lexicon(data: packData, isDictionaryPack: true))
        var soakedEntries: [(spelling: String, bias: Float)] = [("xabcz", 2.0)]
        for idx in 0 ..< 4_999 {
            soakedEntries.append((packWords[24 + idx].spelling, Float(0.2 + Double(idx % 50) * 0.02)))
        }
        let table = try #require(SubtreeBiasTable.build(for: pack, entries: soakedEntries, maxWords: 384))
        #expect(table.approximateByteSize < 65_536)

        let emissions = EncoderOutput(
            logProbs: Self.crowdedLogProbs(winnerLetter: 23, rivalCount: 23, rivalScore: -0.45, targetScore: -0.95),
            steps: 5, classes: 27
        )
        var params = CTCBeamSearch.Parameters.encoderOnly
        params.beamWidth = 32
        let baseSearch = CTCBeamSearch(lexicon: pack, parameters: params)
        var fusedSearch = CTCBeamSearch(lexicon: pack, parameters: params)
        fusedSearch.biasTable = table
        #expect(!baseSearch.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
            .contains { $0.spelling == "xabcz" })
        #expect(fusedSearch.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
            .contains { $0.spelling == "xabcz" })

        let runs = 20
        let baseStart = ProcessInfo.processInfo.systemUptime
        for _ in 0 ..< runs {
            _ = baseSearch.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
        }
        let baseMs = (ProcessInfo.processInfo.systemUptime - baseStart) * 1000 / Double(runs)
        let fusedStart = ProcessInfo.processInfo.systemUptime
        for _ in 0 ..< runs {
            _ = fusedSearch.search(emissions, letterClass: Array(0 ..< 26), blankClass: 26, limit: 16)
        }
        let fusedMs = (ProcessInfo.processInfo.systemUptime - fusedStart) * 1000 / Double(runs)
        let deltaMs = fusedMs - baseMs
        print(
            "T2.4 BENCH shallow_fusion pack=50000 soaked=5000 tableBytes=\(table.approximateByteSize) "
                + "baseMs=\(String(format: "%.3f", baseMs)) fusedMs=\(String(format: "%.3f", fusedMs)) "
                + "deltaMs=\(String(format: "%.3f", deltaMs))"
        )
        #expect(deltaMs < 0.5)
    }

    @Test func subtreeShallowFusionSkipsOOVPartialPrefixesAndRespectsDemotionsAndEmptyState() throws {
        let lex = try #require(Lexicon(data: try LexiconBuilder.build([
            .init(spelling: "world", count: 1000),
            .init(spelling: "grant", count: 100),
        ])))
        #expect(SubtreeBiasTable.build(for: lex, entries: [("worldzzz", 2.0)]) == nil)

        guard let encoder = TestModels.encoder() else { return }
        let engine = SwipeDecoderEngine(encoder: encoder, lexicon: lex, contextModel: nil)
        #expect(engine.shallowFusionBiasTable(for: lex, isMain: true, context: []) == nil)

        engine.setPersonalWords(["world"])
        engine.demotionPenalties = ["world": SwipeDecoderEngine.demotedPenalty]
        engine.flush()
        let demotedTable = engine.shallowFusionBiasTable(for: lex, isMain: true, context: [])
        #expect(demotedTable == nil || demotedTable?.terminalBoost(for: "world") == 0)

        engine.setPersonalWords([])
        engine.demotionPenalties = [:]
        engine.phraseTable = PhraseTable(counts: ["hello": ["grant": 5]], totals: ["hello": 5])
        engine.flush()
        let activePhrase = try #require(engine.shallowFusionBiasTable(for: lex, isMain: true, context: ["hello"]))
        #expect(activePhrase.terminalBoost(for: "grant") > 0)
        #expect(engine.shallowFusionBiasTable(for: lex, isMain: true, context: ["goodbye"]) == nil)

        engine.phraseTable = .empty
        var cache = SessionCache()
        cache.recordWord("grant")
        engine.sessionCache = cache
        engine.flush()
        let activeSession = try #require(engine.shallowFusionBiasTable(for: lex, isMain: true, context: []))
        #expect(activeSession.terminalBoost(for: "grant") > 0)
        engine.sessionCache = .empty
        engine.flush()
        #expect(engine.shallowFusionBiasTable(for: lex, isMain: true, context: []) == nil)
    }

    @Test func cng3v5FourGramsDisambiguateHistoryAndPreserveMarginalUnigrams() throws {
        let words = ["a", "otro", "lo", "largo", "de", "camino", "san", "hospital", "francisco"]
        let lex = try #require(Lexicon(data: try LexiconBuilder.build(words.map { .init(spelling: $0, count: 100) })))
        func wid(_ word: String) throws -> Int { try #require(lex.entryIndex(ofLowercased: word)) }

        let idA = try wid("a")
        let idOtro = try wid("otro")
        let idLo = try wid("lo")
        let idLargo = try wid("largo")
        let idDe = try wid("de")
        let idCamino = try wid("camino")
        let idHospital = try wid("hospital")
        let idFrancisco = try wid("francisco")
        let vocab = lex.entryCount + 2
        var rawUni = [UInt8](repeating: 30, count: vocab)
        rawUni[idHospital] = 20
        rawUni[idFrancisco] = 20
        var knUni = [UInt8](repeating: 35, count: vocab)
        knUni[lex.entryCount] = 255
        knUni[idHospital] = 10
        knUni[idFrancisco] = 40

        let ngramData = CNG3v5Fixture.build(.init(
            lexicon: lex, rawUnigrams: rawUni, knUnigrams: knUni,
            biBook: [-2.0, -1.1], triBook: [-2.0, -0.9], quadBook: [-2.0, -0.15],
            bo1Book: [-0.3], bo2Book: [-0.25], bo3Book: [-0.2],
            uniBackoff: [UInt8](repeating: 0, count: vocab),
            bigrams: [.init(from: idLargo, to: idDe, code: 1), .init(from: idLargo, to: idCamino, code: 1)],
            ctx2: [.init(first: idLo, second: idLargo, bo2Code: 0, tris: [
                .init(word: idDe, code: 1), .init(word: idCamino, code: 1),
            ])],
            ctx3: [
                .init(zeroth: idA, first: idLo, second: idLargo, bo3Code: 0, quads: [.init(word: idDe, code: 1)]),
                .init(
                    zeroth: idOtro, first: idLo, second: idLargo, bo3Code: 0,
                    quads: [.init(word: idCamino, code: 1)]
                ),
            ]
        ))
        let url = FileManager.default.temporaryDirectory.appending(path: "cng3v5-\(UUID().uuidString).ngram")
        defer { try? FileManager.default.removeItem(at: url) }
        try ngramData.write(to: url)
        let model = try #require(NGramModel(contentsOf: url, lexicon: lex))

        let afterA = model.logProbabilities(of: ["de", "camino"], after: ["a", "lo", "largo"])
        #expect(afterA[0] > afterA[1])
        let afterOtro = model.logProbabilities(of: ["de", "camino"], after: ["otro", "lo", "largo"])
        #expect(afterOtro[1] > afterOtro[0])
        #expect(model.predictions(after: ["a", "lo", "largo"], limit: 3).first == "de")
        #expect(model.predictions(after: ["otro", "lo", "largo"], limit: 3).first == "camino")
        #expect(model.predictions(after: [], limit: 3).isEmpty)

        let contScores = model.logProbabilities(of: ["hospital", "francisco"], after: ["otro"])
        #expect(contScores[0] > contScores[1])
        #expect(model.unigramLogProbability(of: "hospital") == model.unigramLogProbability(of: "francisco"))
    }

    @Test func cng3v5RoundTripsNonLatinCVLXv2Packs() throws {
        let cases: [(ScriptAlphabet, [String])] = [
            (.cyrillic, ["один", "два", "три", "четыре", "пять"]),
            (.arabic, ["واحد", "اثنان", "ثلاثة", "اربعة", "خمسة"]),
        ]
        for (script, words) in cases {
            let lexData = try LexiconBuilder.build(words.map { .init(spelling: $0, count: 100) }, script: script)
            let lex = try #require(Lexicon(data: lexData))
            let ids = try words.map { try #require(lex.entryIndex(ofLowercased: $0)) }
            let vocab = lex.entryCount + 2
            var knUni = [UInt8](repeating: 30, count: vocab)
            knUni[lex.entryCount] = 255
            let ngramData = CNG3v5Fixture.build(.init(
                lexicon: lex, rawUnigrams: [UInt8](repeating: 20, count: vocab), knUnigrams: knUni,
                biBook: [-1.5, -0.4], triBook: [-1.5, -0.3], quadBook: [-1.5, -0.1],
                bo1Book: [-0.2], bo2Book: [-0.2], bo3Book: [-0.2],
                uniBackoff: [UInt8](repeating: 0, count: vocab),
                bigrams: [.init(from: ids[2], to: ids[3], code: 1), .init(from: ids[2], to: ids[4], code: 0)],
                ctx2: [.init(first: ids[1], second: ids[2], bo2Code: 0, tris: [.init(word: ids[3], code: 1)])],
                ctx3: [.init(
                    zeroth: ids[0], first: ids[1], second: ids[2], bo3Code: 0,
                    quads: [.init(word: ids[3], code: 1)]
                )]
            ))
            let url = FileManager.default.temporaryDirectory.appending(path: "cng3v5-v2-\(UUID().uuidString).ngram")
            defer { try? FileManager.default.removeItem(at: url) }
            try ngramData.write(to: url)
            let model = try #require(NGramModel(contentsOf: url, lexicon: lex))
            #expect(model.predictions(after: [words[0], words[1], words[2]], limit: 1) == [words[3]])
            let scores = model.logProbabilities(of: [words[3], words[4]], after: [words[0], words[1], words[2]])
            #expect(scores[0] > scores[1])
        }
    }
}
