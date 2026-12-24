@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct LanguagePackPipelineTests {
    private func makeLexicon(_ words: [String]) throws -> Lexicon {
        let data = try LexiconBuilder.build(words.map { .init(spelling: $0, count: 200) })
        return try #require(Lexicon(data: data))
    }

    private func swipe(word: String, layout: LetterLayout, engine: SwipeDecoderEngine) -> [String] {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = layout
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres: [CGPoint] = word.lowercased().flatMap { char -> [CGPoint] in
            let text = String(char)
            if let direct = keys.first(where: { $0.label == text })?.center {
                return [direct]
            }
            guard let folded = LexiconFormat.key(for: text) else { return [] }
            return folded.compactMap { byte in
                let ascii = String(UnicodeScalar(byte + 97))
                return keys.first { $0.label == ascii }?.center
            }
        }
        var points: [SwipePoint] = []
        var time = 0.0
        for (a, b) in zip(centres, centres.dropFirst()) {
            for step in 0 ..< 8 {
                let tau = Double(step) / 8
                let t = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                points.append(SwipePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, time: time))
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        let path = SwipePath(points: points, width: Double(view.bounds.width), height: Double(view.bounds.height))
        return engine.decode(path, keys: keys, context: [])
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func wave1LanguagesDecodeNativeWordsOnAllowedLayouts() throws {
        struct Case {
            var language: KeyboardLanguage
            var layout: LetterLayout
            var words: [String]
        }
        let cases: [Case] = [
            .init(language: .es, layout: .qwertySpanish, words: ["mañana", "español", "también", "tiempo"]),
            .init(language: .es, layout: .dvorakSpanish, words: ["mañana", "tiempo"]),
            .init(language: .frFR, layout: .azerty, words: ["bonjour", "français", "école", "maison"]),
            .init(language: .frFR, layout: .bepo, words: ["bonjour", "école", "maison"]),
            .init(language: .de, layout: .qwertz, words: ["Haus", "über", "können", "Welt"]),
            .init(language: .de, layout: .qwertzUmlaut, words: ["über", "können", "Welt"]),
            .init(language: .de, layout: .neo2, words: ["Haus", "über", "Welt"]),
            .init(language: .de, layout: .dvorakGerman, words: ["Haus", "über", "Welt"]),
            .init(language: .pt, layout: .qwerty, words: ["obrigado", "coração", "você", "tempo"]),
            .init(language: .pt, layout: .nativo, words: ["obrigado", "coração", "tempo"]),
            .init(language: .it, layout: .qwerty, words: ["buongiorno", "città", "perché", "tempo"]),
            .init(language: .it, layout: .dvorak, words: ["buongiorno", "tempo"]),
            .init(language: .nl, layout: .qwerty, words: ["goedemorgen", "wereld", "nederland", "tijd"]),
            .init(language: .nl, layout: .azerty, words: ["goedemorgen", "wereld", "tijd"]),
            .init(language: .enGB, layout: .qwerty, words: ["colour", "favour", "centre", "organise"]),
            .init(language: .tr, layout: .qwertyTurkish, words: ["merhaba", "türkiye", "çalışmak", "öğretmen"]),
            .init(language: .tr, layout: .turkishF, words: ["merhaba", "türkiye", "şeker"]),
            .init(language: .sv, layout: .qwertyNordicAao, words: ["hej", "också", "svenska"]),
            .init(language: .no, layout: .qwertyNorwegian, words: ["hei", "også", "norsk"]),
            .init(language: .da, layout: .qwertyDanish, words: ["hej", "også", "dansk"]),
            .init(language: .pl, layout: .qwerty, words: ["dziękuję", "polski", "czas"]),
            .init(language: .cs, layout: .qwertz, words: ["také", "česky", "svět"]),
            .init(language: .vi, layout: .qwerty, words: ["việt", "tiếng", "không"]),
        ]
        for item in cases {
            #expect(item.language.allowedLayouts.contains(item.layout))
            let lexicon = try makeLexicon(item.words)
            let engine = try #require(TestModels.engine(lexicon: lexicon))
            for word in item.words {
                let top = swipe(word: word, layout: item.layout, engine: engine).first
                #expect(
                    top?.lowercased() == word.lowercased(),
                    "\(item.language.rawValue)/\(item.layout.title): expected \(word), got \(top ?? "nil")"
                )
            }
        }
    }

    @Test func perLanguageAutocorrectAndTypingRulesBehaveCorrectly() throws {
        let esLex = try makeLexicon(["mañana", "tiempo", "español"])
        let frLex = try makeLexicon(["arbre", "accord", "bonjour"])
        let deLex = try makeLexicon(["Haus", "können", "Welt"])
        let ptLex = try makeLexicon(["coração", "obrigado"])
        let itLex = try makeLexicon(["perché", "buongiorno", "libri"])
        let nlLex = try makeLexicon(["wereld", "goedemorgen"])

        #expect(
            Autocorrection.correction(for: "manana", lexicons: [esLex], atSentenceStart: false, language: .es)
                == "mañana"
        )
        #expect(
            Autocorrection.correction(for: "l'arbre", lexicons: [frLex], atSentenceStart: false, language: .frFR)
                == nil
        )
        #expect(
            Autocorrection.correction(for: "l'arber", lexicons: [frLex], atSentenceStart: false, language: .frFR)
                == "l'arbre"
        )
        #expect(Autocorrection.capitalizedProperNoun("haus", in: [deLex], isEnglish: false) == "Haus")
        #expect(
            Autocorrection.correction(for: "könenn", lexicons: [deLex], atSentenceStart: false, language: .de)
                == "können"
        )
        #expect(
            Autocorrection.correction(for: "coracao", lexicons: [ptLex], atSentenceStart: false, language: .pt)
                == "coração"
        )
        #expect(
            Autocorrection.correction(for: "perche", lexicons: [itLex], atSentenceStart: false, language: .it)
                == "perché"
        )
        #expect(
            Autocorrection.correction(for: "werled", lexicons: [nlLex], atSentenceStart: false, language: .nl)
                == "wereld"
        )

        let itHarness = try KeyboardHarness(text: "", lexicon: itLex)
        itHarness.controller.activeLanguage = .it
        itHarness.type("i libri ")
        #expect(itHarness.text == "i libri ")
    }

    @Test func installedLanguagePackRoundTripsWithCompactNGramModel() throws {
        let container = FileManager.default.temporaryDirectory.appending(path: "pack-rt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "bonjour", count: 500),
            .init(spelling: "monde", count: 300),
            .init(spelling: "maison", count: 200),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        let bonjourID = try #require(lexicon.entryIndex(ofLowercased: "bonjour"))
        let mondeID = try #require(lexicon.entryIndex(ofLowercased: "monde"))
        let ngramData = Self.makeTinyCNG3v4(
            lexicon: lexicon,
            bigram: BigramEdge(from: bonjourID, to: mondeID, logProb: -0.2)
        )

        try LanguagePackStore.installPack(
            for: .frFR,
            lexiconData: lexData,
            ngramData: ngramData,
            container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .frFR, container: container))
        let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
        let ngramURL = try #require(resources.ngramURL)
        let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))

        let scores = ngram.logProbabilities(of: ["monde", "maison"], after: ["bonjour"])
        #expect(scores.count == 2)
        #expect(scores[0] > scores[1])
        #expect(ngram.predictions(after: ["bonjour"], limit: 1) == ["monde"])
    }

    @Test func nonLatinCVLXv2PacksRoundTripWithCompactNGramModel() throws {
        struct NonLatinCase {
            var language: KeyboardLanguage
            var script: ScriptAlphabet
            var words: [String]
        }
        let cases: [NonLatinCase] = [
            .init(language: .kk, script: .cyrillic, words: ["сәлем", "әлем", "кітап"]),
            .init(language: .ru, script: .cyrillic, words: ["привет", "мир", "дом"]),
            .init(language: .ar, script: .arabic, words: ["مرحبا", "عالم", "كتاب"]),
            .init(language: .ko, script: .hangul, words: ["안녕", "세계", "책"]),
        ]
        for item in cases {
            let container = FileManager.default.temporaryDirectory
                .appending(path: "pack-v2-\(item.language.rawValue)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: container) }

            let lexData = try LexiconBuilder.build(
                item.words.enumerated().map { .init(spelling: $0.element, count: Double(500 - $0.offset * 100)) },
                script: item.script
            )
            let lexicon = try #require(Lexicon(data: lexData))
            #expect(lexicon.script == item.script)
            let first = item.words[0]
            let second = item.words[1]
            let third = item.words[2]
            let firstID = try #require(lexicon.entryIndex(ofLowercased: first))
            let secondID = try #require(lexicon.entryIndex(ofLowercased: second))
            let ngramData = Self.makeTinyCNG3v4(
                lexicon: lexicon,
                bigram: BigramEdge(from: firstID, to: secondID, logProb: -0.2)
            )
            try LanguagePackStore.installPack(
                for: item.language,
                lexiconData: lexData,
                ngramData: ngramData,
                container: container
            )
            let resources = try #require(LanguagePackStore.resolveResources(for: item.language, container: container))
            let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
            #expect(loadedLex.script == item.script)
            let ngramURL = try #require(resources.ngramURL)
            let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))
            let scores = ngram.logProbabilities(of: [second, third], after: [first])
            #expect(scores.count == 2)
            #expect(scores[0] > scores[1])
            #expect(ngram.predictions(after: [first], limit: 1) == [second])
        }
    }

    @Test func chinesePinyinExplicitKeyPackRoundTripsWithCompactNGramModel() throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "pack-zh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "你好", count: 500, explicitKey: "nihao"),
            .init(spelling: "中国", count: 300, explicitKey: "zhongguo"),
            .init(spelling: "世界", count: 200, explicitKey: "shijie"),
            .init(spelling: "行", count: 400, explicitKey: "xing"),
            .init(spelling: "行", count: 100, explicitKey: "hang"),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        #expect(lexicon.script == .latin)

        let firstID = try #require(lexicon.entryIndex(ofLowercased: "你好"))
        let secondID = try #require(lexicon.entryIndex(ofLowercased: "世界"))
        let polyFirstID = try #require(lexicon.entryIndex(ofLowercased: "行"))
        // Polyphonic lookup returns the first (smallest) global entry index, matching the pack builder.
        #expect(lexicon.spelling(atEntry: polyFirstID) == "行")
        let ngramData = Self.makeTinyCNG3v4(
            lexicon: lexicon,
            bigram: BigramEdge(from: firstID, to: secondID, logProb: -0.2)
        )

        try LanguagePackStore.installPack(
            for: .zhHans,
            lexiconData: lexData,
            ngramData: ngramData,
            container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .zhHans, container: container))
        let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
        let ngramURL = try #require(resources.ngramURL)
        let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))

        let scores = ngram.logProbabilities(of: ["世界", "中国"], after: ["你好"])
        #expect(scores.count == 2)
        #expect(scores[0] > scores[1])
        #expect(ngram.predictions(after: ["你好"], limit: 1) == ["世界"])
    }
}

extension LanguagePackPipelineTests {
    private struct BigramEdge {
        var from: Int
        var to: Int
        var logProb: Float
    }

    private static func makeTinyCNG3v4(
        lexicon: Lexicon,
        bigram: BigramEdge
    ) -> Data {
        func appendU32(_ data: inout Data, _ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendF32(_ data: inout Data, _ value: Float) {
            appendU32(&data, value.bitPattern)
        }
        func pad4(_ data: inout Data) {
            while !data.count.isMultiple(of: 4) { data.append(0) }
        }

        let entries = lexicon.entryCount
        let vocab = entries + 2
        let levels = 2
        let step: Float = 0.1
        var out = Data("CNG3".utf8)
        appendU32(&out, 4)
        appendU32(&out, UInt32(vocab))
        appendU32(&out, 1) // bigrams
        appendU32(&out, 0) // contexts
        appendU32(&out, 0) // trigrams
        appendU32(&out, UInt32(levels))
        appendF32(&out, step)
        appendU32(&out, UInt32(entries))
        appendU32(&out, 0) // pool size (unused by NGramModel)
        let norm = Float(log(Double(entries) * exp(-1.0)))
        appendF32(&out, norm)
        // unigrams (u8[vocab])
        out.append(contentsOf: [UInt8](repeating: 10, count: vocab))
        pad4(&out)
        // bigram codebook (2 floats), trigram codebook (2 floats)
        appendF32(&out, -2.0)
        appendF32(&out, bigram.logProb)
        appendF32(&out, 0.0)
        appendF32(&out, 0.0)
        // bigram start offsets
        for id in 0 ... vocab {
            appendU32(&out, id <= bigram.from ? 0 : 1)
        }
        // bigram 3-byte entry: (wordID | (code << 18))
        let packed = UInt32(bigram.to & 0x3FFFF) | (UInt32(1) << 18)
        out.append(UInt8(packed & 0xFF))
        out.append(UInt8((packed >> 8) & 0xFF))
        out.append(UInt8((packed >> 16) & 0xFF))
        pad4(&out)
        // empty trigram contexts & starts
        for _ in 0 ... vocab {
            appendU32(&out, 0)
        }
        appendU32(&out, 0)
        return out
    }
}
