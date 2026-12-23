@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing

struct ScriptAlphabetLexiconTests {
    @Test func allScriptsHaveMatchingUniquePrimaryAlphabetsWithin64Slots() {
        for script in ScriptAlphabet.allCases {
            let scalars = script.primaryScalars
            #expect(scalars.count == script.alphabetSize, "\(script) count mismatch")
            #expect(Set(scalars).count == scalars.count, "\(script) has duplicate primary scalar")
            #expect(script.alphabetSize <= LexiconFormat.maxAlphabetSize)
        }
        #expect(ScriptAlphabet.latin.alphabetSize == 26)
        #expect(ScriptAlphabet.cyrillic.alphabetSize == 42)
        #expect(ScriptAlphabet.arabic.alphabetSize == 37)
        #expect(ScriptAlphabet.hebrew.isRTL)
        #expect(ScriptAlphabet.arabic.isRTL)
        #expect(!ScriptAlphabet.cyrillic.isRTL)
        #expect(!ScriptAlphabet.georgian.hasCase)
        #expect(!ScriptAlphabet.hebrew.hasCase)
        #expect(!ScriptAlphabet.arabic.hasCase)
        #expect(!ScriptAlphabet.hangul.hasCase)
    }

    @Test func latinV1RemainsBackwardCompatibleWithExtendedFoldings() throws {
        let data = try LexiconBuilder.build(
            [
                .init(spelling: "hello", count: 500),
                .init(spelling: "əlavə", count: 300),
                .init(spelling: "oʻzbek", count: 300),
                .init(spelling: "ħajja", count: 300),
            ],
            script: .latin
        )
        let version = UInt32(
            littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        )
        #expect(version == LexiconFormat.version)
        let lexicon = try #require(Lexicon(data: data))
        #expect(lexicon.script == .latin)
        #expect(lexicon.lookup("elave").map(\.spelling) == ["əlavə"])
        #expect(lexicon.lookup("ozbek").map(\.spelling) == ["oʻzbek"])
        #expect(lexicon.lookup("hajja").map(\.spelling) == ["ħajja"])
    }

    private struct RoundTripCase {
        var script: ScriptAlphabet
        var words: [String]
        var lookupKey: String
        var expectedSpelling: String
    }

    private static let nonLatinCases: [RoundTripCase] = [
        .init(
            script: .cyrillic,
            words: ["привет", "ёжик", "Україна", "кіт", "Қазақстан", "сәлем", "Љубљана"],
            lookupKey: "казакстан",
            expectedSpelling: "Қазақстан"
        ),
        .init(
            script: .greek,
            words: ["Ελλάδα", "καλημέρα", "κόσμος"],
            lookupKey: "κοσμος",
            expectedSpelling: "κόσμος"
        ),
        .init(
            script: .armenian,
            words: ["Հայաստան", "արև", "բարև"],
            lookupKey: "արեվ",
            expectedSpelling: "արև"
        ),
        .init(
            script: .georgian,
            words: ["საქართველო", "გამარჯობა"],
            lookupKey: "საქართველო",
            expectedSpelling: "საქართველო"
        ),
        .init(
            script: .hebrew,
            words: ["שלום", "שָׁלוֹם", "ישראל"],
            lookupKey: "שלום",
            expectedSpelling: "שלום"
        ),
        .init(
            script: .arabic,
            words: ["مرحبا", "العربية", "سلام", "پژوهش", "پاکستان", "أهلاً"],
            lookupKey: "اهلا",
            expectedSpelling: "أهلاً"
        ),
        .init(
            script: .hangul,
            words: ["한국어", "안녕하세요", "꽃", "과일"],
            lookupKey: "ㅎㅏㄴㄱㅜㄱㅇㅓ",
            expectedSpelling: "한국어"
        ),
    ]

    @Test func cvlxV2RoundTripsAllNonLatinScripts() throws {
        for item in Self.nonLatinCases {
            let data = try LexiconBuilder.build(
                item.words.map { .init(spelling: $0, count: 200) },
                script: item.script
            )
            let version = UInt32(
                littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            )
            #expect(version == LexiconFormat.versionV2, "\(item.script) expected v2 header")
            let lexicon = try #require(Lexicon(data: data))
            #expect(lexicon.script == item.script)
            let hits = lexicon.lookup(item.lookupKey).map(\.spelling)
            #expect(hits.contains(item.expectedSpelling), "\(item.script): \(hits) missing \(item.expectedSpelling)")
            let entryIndex = lexicon.entryIndex(ofLowercased: item.expectedSpelling.lowercased())
            #expect(entryIndex != nil, "\(item.script): entryIndex failed for \(item.expectedSpelling)")
        }
    }

    @Test func walkersAndHangulDecompositionHandleHighIndices() throws {
        let cyrillicData = try LexiconBuilder.build(
            [.init(spelling: "Љубљана", count: 200), .init(spelling: "приветствие", count: 200)],
            script: .cyrillic
        )
        let cyrillicLex = try #require(Lexicon(data: cyrillicData))
        let serbianKey = try #require(LexiconFormat.key(for: "љубљана", script: .cyrillic))
        #expect(serbianKey.contains { $0 >= 32 })
        let neighbours = [[UInt8]](repeating: [], count: ScriptAlphabet.cyrillic.alphabetSize)
        var walked: [String] = []
        TrieEditWalker.walk(key: serbianKey, in: cyrillicLex, neighbours: neighbours) { node, _ in
            walked.append(contentsOf: cyrillicLex.entries(of: node).map(\.spelling))
            return false
        }
        #expect(walked.contains("Љубљана"))

        let prefixKey = try #require(LexiconFormat.key(for: "привкт", script: .cyrillic))
        let completions = TypingSuggestions.sloppyPrefixCandidates(for: prefixKey, lexicons: [cyrillicLex], limit: 4)
        #expect(completions.keys.contains("приветствие"))

        let hangulKey = try #require(LexiconFormat.key(for: "한국어", script: .hangul))
        #expect(hangulKey.count == 8)
        let flowerKey = try #require(LexiconFormat.key(for: "꽃", script: .hangul))
        let gKey = try #require(ScriptAlphabet.hangul.primaryKeyIndex(for: "ㄱ"))
        #expect(flowerKey.first == gKey)
    }

    private struct NonLatinSwipeCase {
        var script: ScriptAlphabet
        var rows: [String]
        var target: String
        var distractors: [String]
    }

    private static let swipeCases: [NonLatinSwipeCase] = [
        .init(
            script: .cyrillic,
            rows: ["йцукенгшщзх", "фывапролджэ", "ячсмитьбю"],
            target: "привет",
            distractors: ["мир", "работа", "дом"]
        ),
        .init(
            script: .cyrillic,
            rows: ["әіңғүұқөһ", "йцукенгшщзх", "фывапролджэ", "ячсмитьбю"],
            target: "Қазақстан",
            distractors: ["сәлем", "қала", "дос"]
        ),
        .init(
            script: .greek,
            rows: ["ερτυθιοπ", "ασδφγηξκλ", "ζχψωβνμ"],
            target: "καλημέρα",
            distractors: ["κόσμος", "νερό", "σπίτι"]
        ),
        .init(
            script: .hebrew,
            rows: ["קראטוןםפ", "שדגכעיחלךף", "זסבהנמצתץ"],
            target: "שלום",
            distractors: ["ישראל", "בוקר", "בית"]
        ),
        .init(
            script: .arabic,
            rows: ["ضصثقفغعهخحج", "شسيبلاتنمكط", "ئءؤرلاىةوزظ"],
            target: "مرحبا",
            distractors: ["سلام", "كتاب", "بيت"]
        ),
        .init(
            script: .hangul,
            rows: ["ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔ", "ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", "ㅋㅌㅊㅍㅠㅜㅡ"],
            target: "한국어",
            distractors: ["안녕하세요", "사랑", "시간"]
        ),
    ]

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func realCoreMLEncoderDecodesNonLatinLayoutsWithoutRetraining() throws {
        for item in Self.swipeCases {
            let words = ([item.target] + item.distractors).map { LexiconBuilder.Word(spelling: $0, count: 200) }
            let lexData = try LexiconBuilder.build(words, script: item.script)
            let lexicon = try #require(Lexicon(data: lexData))
            let engine = try #require(TestModels.engine(lexicon: lexicon))
            let keys = makeSwipeKeys(rows: item.rows, width: 430, height: 220)
            let targetKey = try #require(LexiconFormat.key(for: item.target, script: item.script))
            let centres = targetKey.compactMap { index -> CGPoint? in
                let scalar = String(item.script.primaryScalars[Int(index)])
                return keys.first(where: { $0.label == scalar })?.center
            }
            #expect(centres.count == targetKey.count, "\(item.script) missing key for \(item.target)")
            let path = minimumJerkPath(centres: centres, width: 430, height: 220)
            let decoded = engine.decode(path, keys: keys, context: [])
            #expect(decoded.first == item.target, "\(item.script): expected \(item.target), got \(decoded)")
        }
    }

    private func makeSwipeKeys(rows: [String], width: Double, height: Double) -> [SwipeKey] {
        let rowHeight = height / Double(rows.count)
        let maxCols = Double(rows.map(\.count).max() ?? 10)
        let keyWidth = width / maxCols
        var keys: [SwipeKey] = []
        for (rowIndex, row) in rows.enumerated() {
            let startX = (width - Double(row.count) * keyWidth) / 2
            let centerY = (Double(rowIndex) + 0.5) * rowHeight
            for (colIndex, char) in row.enumerated() {
                let centerX = startX + (Double(colIndex) + 0.5) * keyWidth
                let frame = CGRect(
                    x: centerX - keyWidth / 2,
                    y: centerY - rowHeight / 2,
                    width: keyWidth,
                    height: rowHeight
                )
                keys.append(SwipeKey(label: String(char), frame: frame))
            }
        }
        return keys
    }

    private func minimumJerkPath(centres: [CGPoint], width: Double, height: Double) -> SwipePath {
        var points: [SwipePoint] = []
        var time = 0.0
        for (start, end) in zip(centres, centres.dropFirst()) {
            for step in 0 ..< 8 {
                let tau = Double(step) / 8
                let blend = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                points.append(
                    SwipePoint(
                        x: start.x + (end.x - start.x) * blend,
                        y: start.y + (end.y - start.y) * blend,
                        time: time
                    )
                )
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        return SwipePath(points: points, width: width, height: height)
    }
}
