@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit, real-encoder swipe, and end-to-end controller tests for Japanese (`ja`) Phase 1:
/// Romaji (QWERTY tap + swipe), 12-key Kana flick/multi-tap/`゛゜小`, and Kana-Kanji composition.
@MainActor
struct JapaneseTests {
    private static func makeLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "ありがとう", count: 800_000, explicitKey: "arigatou"),
            .init(spelling: "有り難う", count: 100_000, explicitKey: "arigatou"),
            .init(spelling: "日本", count: 900_000, explicitKey: "nihon"),
            .init(spelling: "二本", count: 50_000, explicitKey: "nihon"),
            .init(spelling: "日本語", count: 600_000, explicitKey: "nihongo"),
            .init(spelling: "語", count: 300_000, explicitKey: "go"),
            .init(spelling: "東京", count: 750_000, explicitKey: "toukyou"),
            .init(spelling: "学校", count: 500_000, explicitKey: "gakkou"),
            .init(spelling: "コーヒー", count: 400_000, explicitKey: "koohii"),
            .init(spelling: "私", count: 700_000, explicitKey: "watashi"),
            .init(spelling: "は", count: 950_000, explicitKey: "ha"),
            .init(spelling: "好き", count: 450_000, explicitKey: "suki"),
            .init(spelling: "です", count: 850_000, explicitKey: "desu"),
            .init(spelling: "かきくけこ", count: 20_000, explicitKey: "kakikukeko"),
            .init(spelling: "がっこう", count: 100_000, explicitKey: "gakkou"),
        ])
        return try #require(Lexicon(data: data))
    }

    private func makeHarness(lexicon: Lexicon, layout: LetterLayout) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .ja
        settings.enabledLanguages = [.ja]
        settings.letterLayout = layout
        settings.setLayout(layout, for: .ja)
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .ja
        harness.controller.keyboardView.language = .ja
        harness.controller.keyboardView.letterLayout = layout
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test func metadataAndKanaLayoutMatchSpecification() {
        #expect(KeyboardLanguage.ja.usesJapaneseComposition)
        #expect(KeyboardLanguage.ja.usesComposition)
        #expect(!KeyboardLanguage.ja.usesWordSpaces)
        #expect(KeyboardLanguage.ja.allowedLayouts == [.qwerty, .japaneseKana])
        #expect(KeyboardLanguage.ja.currencySymbol == "¥")
        #expect(KeyboardLanguage.ja.assetPackID == "lang-ja")
        #expect(KeyboardLanguage.ja.shortBadge == "あ")
        #expect(KeyboardLanguage.ja.doubleQuotes == ("「", "」"))
        #expect(KeyboardLanguage.ja.singleQuotes == ("『", "』"))
        #expect(KeyboardLanguage.ja.preferredTLDs.contains(".jp"))
        #expect(KeyboardLanguage.ja.numbersPunctuationRow.contains("。"))
        #expect(LetterLayout.japaneseKana.hasFourLetterRows)
        #expect(!LetterLayout.japaneseKana.hasShiftKey)
        #expect(LetterLayout.japaneseKana.rowStrings.count == 4)
        #expect(LetterLayout.japaneseKana.rowStrings.joined().count == 12)
    }

    @Test func romajiConverterHandlesHepburnKunreiSokuonLongMarkAndKeys() {
        #expect(JapaneseRomajiConverter.convertRomaji("arigatou").display == "ありがとう")
        #expect(JapaneseRomajiConverter.convertRomaji("konnichiwa").display == "こんにちわ")
        #expect(JapaneseRomajiConverter.convertRomaji("konnichiha").display == "こんにちは")
        #expect(JapaneseRomajiConverter.convertRomaji("shinbun").hiragana == "しんぶ")
        #expect(JapaneseRomajiConverter.convertRomaji("shinbun").pendingLatin == "n")
        #expect(JapaneseRomajiConverter.convertRomaji("sinbun'").display == "しんぶん")
        #expect(JapaneseRomajiConverter.convertRomaji("gakkou").display == "がっこう")
        #expect(JapaneseRomajiConverter.convertRomaji("matcha").display == "まっちゃ")
        #expect(JapaneseRomajiConverter.convertRomaji("kitte").display == "きって")
        #expect(JapaneseRomajiConverter.convertRomaji("ko-hi-").display == "こーひー")
        #expect(JapaneseRomajiConverter.convertRomaji("sh").pendingLatin == "sh")
        #expect(JapaneseRomajiConverter.convertRomaji("sya").display == "しゃ")
        #expect(JapaneseRomajiConverter.convertRomaji("ti").display == "ち")
        #expect(JapaneseRomajiConverter.convertRomaji("tu").display == "つ")
        #expect(JapaneseRomajiConverter.convertRomaji("hu").display == "ふ")
        #expect(JapaneseRomajiConverter.toKatakana("こーひー") == "コーヒー")
        #expect(JapaneseRomajiConverter.hiraganaToKey("がっこう") == "gakkou")
        #expect(JapaneseRomajiConverter.hiraganaToKey("こーひー") == "koohii")
        #expect(JapaneseRomajiConverter.hiraganaToKey("まっちゃ") == "maccha")
        let keyMap = JapaneseRomajiConverter.hiraganaKeyMap("にほんご")
        #expect(keyMap.key == "nihongo")
        #expect(keyMap.hiraganaEndForKeyOffset.last == 4)
    }

    @Test func kanaFlickHandlesDirectionsMultiTapAndDakuten() {
        #expect(JapaneseKanaFlick.direction(dx: 0, dy: 0) == .center)
        #expect(JapaneseKanaFlick.direction(dx: -30, dy: 0) == .left)
        #expect(JapaneseKanaFlick.direction(dx: 0, dy: -30) == .up)
        #expect(JapaneseKanaFlick.direction(dx: 30, dy: 0) == .right)
        #expect(JapaneseKanaFlick.direction(dx: 0, dy: 30) == .down)
        #expect(JapaneseKanaFlick.character(for: "あ", direction: .center) == "あ")
        #expect(JapaneseKanaFlick.character(for: "あ", direction: .left) == "い")
        #expect(JapaneseKanaFlick.character(for: "あ", direction: .up) == "う")
        #expect(JapaneseKanaFlick.character(for: "あ", direction: .right) == "え")
        #expect(JapaneseKanaFlick.character(for: "あ", direction: .down) == "お")
        #expect(JapaneseKanaFlick.variants(for: "か") == ["き", "く", "け", "こ"])
        #expect(JapaneseKanaFlick.cycleTap(current: "あ", baseKey: "あ") == "い")
        #expect(JapaneseKanaFlick.cycleTap(current: "お", baseKey: "あ") == "あ")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("か") == "が")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("が") == "か")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("は") == "ば")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("ば") == "ぱ")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("ぱ") == "は")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("つ") == "っ")
        #expect(JapaneseKanaFlick.toggleDakutenSmall("っ") == "づ")
    }

    @Test func japaneseComposerRanksViterbiPrefixAndDemotesOffensive() throws {
        let lexicon = try Self.makeLexicon()
        let exact = JapaneseComposer.candidates(forHiragana: "にほんご", lexicons: [lexicon])
        #expect(exact.first?.text == "日本語")
        #expect(exact.contains { $0.text == "にほんご" })
        #expect(exact.contains { $0.text == "ニホンゴ" })
        let prefix = try #require(exact.first { $0.text == "日本" })
        #expect(prefix.consumedLength == 3)

        let sentence = JapaneseComposer.candidates(forHiragana: "わたしはすきです", lexicons: [lexicon])
        #expect(sentence.contains { $0.text == "私は好きです" })

        let demoted = JapaneseComposer.candidates(
            forHiragana: "にほん",
            lexicons: [lexicon],
            deprioritized: ["日本"]
        )
        #expect(demoted.first?.text == "二本")
        #expect(demoted.contains { $0.text == "日本" })

        let fragLex = try Lexicon(data: LexiconBuilder.build([
            .init(spelling: "日本語", count: 50_000, explicitKey: "nihongo"),
            .init(spelling: "に", count: 8_000_000, explicitKey: "ni"),
            .init(spelling: "ホ", count: 120_000, explicitKey: "ho"),
            .init(spelling: "ん", count: 500_000, explicitKey: "n"),
            .init(spelling: "ご", count: 500_000, explicitKey: "go"),
        ]))
        let unfragmented = JapaneseComposer.candidates(forHiragana: "にほんご", lexicons: [try #require(fragLex)])
        #expect(unfragmented.first?.text == "日本語")
        #expect(!unfragmented.contains { $0.text == "にホんご" })
    }

    @Test func romajiHarnessComposesPrefixSpaceReturnBackspaceAndPrivateMode() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try makeHarness(lexicon: lexicon, layout: .qwerty)
        harness.controller.isPrivateMode = true

        harness.type("nihongo")
        #expect(harness.text == "にほんご")
        #expect(harness.controller.japaneseDisplayBuffer == "にほんご")
        #expect(harness.controller.selectJapaneseCandidate("日本"))
        #expect(harness.text == "日本ご")
        #expect(harness.controller.japaneseDisplayBuffer == "ご")
        harness.tap(.space)
        #expect(harness.text == "日本語")
        #expect(harness.controller.japaneseDisplayBuffer.isEmpty)
        #expect(harness.controller.learnedWords.count(of: "日本語") == 0)

        harness.type("tou")
        #expect(harness.text == "日本語とう")
        harness.tap(.backspace)
        #expect(harness.text == "日本語と")
        harness.tap(.returnKey)
        #expect(harness.controller.japaneseDisplayBuffer.isEmpty)
        #expect(harness.text == "日本語と")

        harness.type("nihon")
        harness.tap(.character("。"))
        #expect(harness.text == "日本語と日本。")
        #expect(harness.controller.japaneseDisplayBuffer.isEmpty)
    }

    @Test func kanaHarnessSupportsMultiTapFlickDakutenAndCommit() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try makeHarness(lexicon: lexicon, layout: .japaneseKana)

        harness.tap(.character("あ"))
        harness.tap(.character("あ"))
        #expect(harness.text == "い")
        harness.controller.keyboardView.lastActionWasKanaFlick = true
        harness.tap(.character("う"))
        harness.controller.keyboardView.lastActionWasKanaFlick = false
        #expect(harness.text == "いう")

        harness.controller.endSession()
        harness.tap(.character("か"))
        harness.tap(.character("゛"))
        #expect(harness.text == "いうが")
        #expect(harness.controller.japaneseDisplayBuffer == "が")

        harness.tap(.space)
        harness.tap(.character("。"))
        #expect(harness.controller.japaneseDisplayBuffer.isEmpty)
        harness.tap(.character("に"))
        harness.tap(.character("ほ"))
        harness.tap(.character("ん"))
        harness.tap(.space)
        #expect(harness.text == "いうが。日本")
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func qwertyRomajiSwipesDecodeJapaneseWords() throws {
        let lexicon = try Self.makeLexicon()
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.language = .ja
        view.letterLayout = .qwerty
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: .qwerty) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let keys = view.swipeKeys()

        for (romaji, expected) in [("arigatou", "ありがとう"), ("nihon", "日本"), ("toukyou", "東京")] {
            let points = try idealSwipePoints(for: romaji, in: view)
            let path = SwipePath(points: points, width: 1, height: 1)
            let top = engine.decode(path, keys: keys, context: []).first
            #expect(top == expected, "Expected \(expected) for swipe '\(romaji)', got \(top ?? "nil")")
        }
    }
}

extension JapaneseTests {
    @Test func japanesePackRoundTripsWithCompactNGramModelAndContext() throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "pack-ja-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try LexiconBuilder.build([
            .init(spelling: "日本", count: 500, explicitKey: "nihon"),
            .init(spelling: "東京", count: 350, explicitKey: "toukyou"),
            .init(spelling: "京都", count: 250, explicitKey: "kyouto"),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        let firstID = try #require(lexicon.entryIndex(ofLowercased: "日本"))
        let secondID = try #require(lexicon.entryIndex(ofLowercased: "東京"))
        let ngramData = LanguagePackPipelineTests.makeTinyCNG3v4(
            lexicon: lexicon,
            bigram: .init(from: firstID, to: secondID, logProb: -0.2)
        )
        try LanguagePackStore.installPack(
            for: .ja, lexiconData: lexData, ngramData: ngramData, container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .ja, container: container))
        let loadedLex = try #require(Lexicon(contentsOf: resources.lexiconURL))
        let ngramURL = try #require(resources.ngramURL)
        let ngram = try #require(NGramModel(contentsOf: ngramURL, lexicon: loadedLex))
        let scores = ngram.logProbabilities(of: ["東京", "京都"], after: ["日本"])
        #expect(scores.count == 2)
        #expect(scores[0] > scores[1])
        #expect(ngram.predictions(after: ["日本"], limit: 1) == ["東京"])

        #expect(SwipeContext.words(before: "今日は東京へ行く") == ["行く", "行", "く"])
        #expect(SwipeContext.words(before: "ありがとう") == ["とう", "と", "う"])
    }

    private func idealSwipePoints(for word: String, in view: KeyboardView) throws -> [SwipePoint] {
        let centres = try word.map { letter -> CGPoint in
            let cap = try #require(view.keyViews.joined().first {
                if case let .character(label) = $0.spec.action { return label == String(letter) }
                return false
            })
            return CGPoint(x: cap.center.x / view.bounds.width, y: cap.center.y / view.bounds.height)
        }
        var points: [SwipePoint] = []
        var time = 0.0
        for (idx, start) in centres.dropLast().enumerated() {
            let end = centres[idx + 1]
            for step in 0 ..< 8 {
                let frac = Double(step) / 8.0
                let eased = frac * frac * frac * (10 - 15 * frac + 6 * frac * frac)
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * eased,
                    y: start.y + (end.y - start.y) * eased,
                    time: time
                ))
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        return points
    }
}

extension JapaneseTests {
    private static func encodeConnectionBlob(
        entries: Int, classes: Int, step: Float, pairs: [UInt8], matrix: [Int8]
    ) -> Data {
        var padded = pairs
        while padded.count % 4 != 0 { padded.append(0) }
        var blob = Data()
        for value in [
            JapaneseConnectionMatrix.magic,
            JapaneseConnectionMatrix.version,
            UInt32(entries),
            UInt32(classes),
            UInt32(0),
            step.bitPattern,
        ] {
            var little = value.littleEndian
            blob.append(Data(bytes: &little, count: 4))
        }
        blob.append(Data(repeating: 0, count: 8))
        blob.append(contentsOf: padded)
        blob.append(contentsOf: matrix.map { UInt8(bitPattern: $0) })
        return blob
    }
}

extension JapaneseTests {
    @Test func connectionMatrixRoundTripsAndContextualBeamViterbiSelectsHomophones() throws {
        let lexData = try LexiconBuilder.build([
            .init(spelling: "私", count: 800_000, explicitKey: "watashi"),
            .init(spelling: "橋", count: 400_000, explicitKey: "hashi"),
            .init(spelling: "箸", count: 400_000, explicitKey: "hashi"),
            .init(spelling: "を", count: 900_000, explicitKey: "wo"),
            .init(spelling: "渡る", count: 600_000, explicitKey: "wataru"),
            .init(spelling: "日本", count: 850_000, explicitKey: "nihon"),
            .init(spelling: "日本語", count: 700_000, explicitKey: "nihongo"),
            .init(spelling: "語", count: 300_000, explicitKey: "go"),
        ])
        let lexicon = try #require(Lexicon(data: lexData))
        let entries = lexicon.entryCount, classes = 4
        var pairs = [UInt8](repeating: 0, count: entries * 4)
        for (key, spelling, cls0, cls1) in [
            ("hashi", "橋", UInt8(1), UInt8(1)), ("hashi", "箸", UInt8(3), UInt8(3)),
            ("wo", "を", UInt8(3), UInt8(2)), ("wataru", "渡る", UInt8(1), UInt8(1)),
        ] {
            let idx = try #require(lexicon.entryIndex(forKey: key, spelling: spelling))
            let base = idx * 4
            pairs[base] = cls0; pairs[base + 1] = cls0
            pairs[base + 2] = cls1; pairs[base + 3] = cls1
        }
        var matrix = [Int8](repeating: 0, count: classes * classes)
        matrix[1 * classes + 2] = 24; matrix[2 * classes + 1] = 28; matrix[3 * classes + 2] = -24
        matrix[1 * classes + 3] = -20; matrix[3 * classes + 1] = -20
        let blob = Self.encodeConnectionBlob(
            entries: entries, classes: classes, step: 0.5, pairs: pairs, matrix: matrix
        )

        let container = FileManager.default.temporaryDirectory.appending(path: "pack-ja-conn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        try LanguagePackStore.installPack(
            for: .ja, lexiconData: lexData, ngramData: nil, connectionData: blob, container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .ja, container: container))
        let connURL = try #require(resources.connectionURL)
        let conn = try #require(JapaneseConnectionMatrix(contentsOf: connURL, expectedEntries: entries))
        let bridge = try #require(lexicon.entryIndex(forKey: "hashi", spelling: "橋"))
        let particle = try #require(lexicon.entryIndex(forKey: "wo", spelling: "を"))
        #expect(conn.transitionScore(fromPrevEntry: bridge, toEntry: particle) == 12.0)
        #expect(LanguagePackStore.installedPackInfo(for: .ja, container: container)?.extraBytes == Int64(blob.count))
        #expect(JapaneseComposer.candidates(forHiragana: "はしをわたる", lexicons: [lexicon], connectionMatrix: conn)
            .contains { $0.text == "橋を渡る" })
        #expect(JapaneseComposer.candidates(forHiragana: "にほんご", lexicons: [lexicon], connectionMatrix: conn)
            .first?.text == "日本語")
        #expect(JapaneseComposer.candidates(forHiragana: "にほんご", lexicons: [lexicon], connectionMatrix: nil)
            .first?.text == "日本語")
    }
}
