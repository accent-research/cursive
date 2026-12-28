@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Tests for `T2.2`: fuzzy/spatial Pinyin syllable lattice and `CPAR` v1 Pair 4-gram Hinglish
/// transliterator (`hi.pair`).
@MainActor
struct FuzzyPinyinAndPairHinglishTests {
    private static func makePinyinLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "你好", count: 800_000, explicitKey: "nihao"),
            .init(spelling: "你", count: 900_000, explicitKey: "ni"),
            .init(spelling: "好", count: 800_000, explicitKey: "hao"),
            .init(spelling: "我", count: 1_000_000, explicitKey: "wo"),
            .init(spelling: "喜欢", count: 400_000, explicitKey: "xihuan"),
            .init(spelling: "中国", count: 700_000, explicitKey: "zhongguo"),
            .init(spelling: "西安", count: 200_000, explicitKey: "xian"),
            .init(spelling: "先", count: 300_000, explicitKey: "xian"),
            .init(spelling: "中", count: 500_000, explicitKey: "zhong"),
            .init(spelling: "国", count: 450_000, explicitKey: "guo"),
            .init(spelling: "比", count: 120_000, explicitKey: "bi"),
        ])
        return try #require(Lexicon(data: data))
    }

    private struct RowSpec {
        var keys: String
        var startX: Float
        var startY: Float
    }

    private struct BigramSpec {
        var from: Int
        var to: Int
        var logProb: Float
    }

    private static let qwertyCentres: [TapPoint] = {
        let rows: [RowSpec] = [
            RowSpec(keys: "qwertyuiop", startX: 0.0, startY: 0.0),
            RowSpec(keys: "asdfghjkl", startX: 0.25, startY: 1.0),
            RowSpec(keys: "zxcvbnm", startX: 0.75, startY: 2.0),
        ]
        var points = [TapPoint](repeating: TapPoint(x: .nan, y: .nan), count: 26)
        for row in rows {
            for (offset, char) in row.keys.enumerated() {
                if let ascii = char.asciiValue {
                    points[Int(ascii - 97)] = TapPoint(x: row.startX + Float(offset), y: row.startY)
                }
            }
        }
        return points
    }()

    @Test func fuzzyPinyinRecoversSlipsTranspositionsAndFuzzyPhoneticsWithoutRegressingCleanInput() throws {
        let lexicon = try Self.makePinyinLexicon()

        // Clean inputs remain unchanged at rank 1.
        #expect(PinyinComposer.candidates(for: "nihao", lexicons: [lexicon]).first?.text == "你好")
        #expect(PinyinComposer.candidates(for: "woxihuanzhongguo", lexicons: [lexicon]).first?.text == "我喜欢中国")
        #expect(PinyinComposer.candidates(for: "xi'an", lexicons: [lexicon]).first?.text == "先")
        #expect(PinyinComposer.candidates(for: "zg", lexicons: [lexicon]).first?.text == "中国")
        let partial = PinyinComposer.candidates(for: "zhon", lexicons: [lexicon])
        #expect(partial.contains { $0.text == "中" || $0.text == "中国" })

        // Neighbor substitution, cross-syllable/within-syllable transposition, and fuzzy retroflex.
        for (slipped, want) in [
            ("nihso", "你好"),
            ("nohao", "你好"),
            ("nhiao", "你好"),
            ("zhonhguo", "中国"),
            ("xihaun", "喜欢"),
            ("zongguo", "中国"),
        ] {
            let cands = PinyinComposer.candidates(for: slipped, lexicons: [lexicon])
            #expect(cands.first == .init(text: want, consumedLength: slipped.count), "\(slipped) -> \(cands)")
        }

        // Spatial TapContext promotes "你好" when "b" tap sits near the "b"/"n" boundary.
        var pts = "bihao".compactMap { $0.asciiValue.map { Self.qwertyCentres[Int($0 - 97)] } }
        let bCentre = Self.qwertyCentres[Int(Character("b").asciiValue ?? 98) - 97]
        let nCentre = Self.qwertyCentres[Int(Character("n").asciiValue ?? 110) - 97]
        pts[0] = TapPoint(x: bCentre.x + 0.62 * (nCentre.x - bCentre.x), y: bCentre.y)
        let tapCtx = TapContext(points: pts, keyCentres: Self.qwertyCentres)
        let spatial = PinyinComposer.candidates(for: "bihao", lexicons: [lexicon], tapContext: tapCtx)
        #expect(spatial.first == .init(text: "你好", consumedLength: 5))
    }

    @Test func pinyinKeyboardViewTracksTapsNonDestructivelyAndDropsConsumedPrefix() throws {
        let lexicon = try Self.makePinyinLexicon()
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .zhHans
        settings.enabledLanguages = [.zhHans]
        settings.letterLayout = .qwerty
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let view = harness.controller.keyboardView
        view.language = .zhHans
        view.shiftState = .off
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 230)
        view.layoutIfNeeded()
        harness.controller.activeLanguage = .zhHans
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)

        func tapKey(_ label: String) throws {
            let cap = try #require(view.keyViews.joined().first {
                if case let .character(text) = $0.spec.action { return text == label }
                return false
            })
            view.tap(at: cap.center)
        }

        for letter in ["w", "o", "x", "i", "h", "u", "a", "n"] {
            try tapKey(letter)
        }
        #expect(view.currentPinyinTapContext(for: "woxihuan")?.points.count == 8)
        harness.pick("我")
        #expect(harness.controller.pinyinBuffer == "xihuan")
        #expect(view.currentPinyinTapContext(for: "xihuan")?.points.count == 6)
        view.trigger(.backspace)
        #expect(view.currentPinyinTapContext(for: "xihua")?.points.count == 5)
        view.trigger(.space)
        #expect(view.currentPinyinTapContext(for: "xihua") == nil)
    }

    private struct GraphoneSpec {
        var src: String
        var dst: String
    }

    private static func makeTinyCPARv1(
        graphones: [GraphoneSpec],
        bigrams: [BigramSpec]
    ) -> Data {
        func appendU16(_ out: inout Data, _ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { out.append(contentsOf: $0) }
        }
        func appendI16(_ out: inout Data, _ value: Int16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { out.append(contentsOf: $0) }
        }
        func appendU32(_ out: inout Data, _ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { out.append(contentsOf: $0) }
        }
        func pad4(_ out: inout Data) {
            while !out.count.isMultiple(of: 4) { out.append(0) }
        }
        func quant(_ logP: Float) -> Int16 {
            Int16(max(-32767, min(32767, Int((logP / DevanagariPairTransliterator.step).rounded()))))
        }

        let bos = UInt8(graphones.count)
        let eos = UInt8(graphones.count + 1)
        let sortedBi = bigrams.sorted { ($0.from << 8 | $0.to) < ($1.from << 8 | $1.to) }
        var out = Data()
        appendU32(&out, DevanagariPairTransliterator.magic)
        appendU32(&out, DevanagariPairTransliterator.version)
        appendU16(&out, UInt16(graphones.count))
        out.append(bos)
        out.append(eos)
        appendU32(&out, UInt32(sortedBi.count))
        appendU32(&out, 0) // triCount
        appendU32(&out, 0) // quadCount
        appendU32(&out, 0) // ctx2Count
        appendU32(&out, 0) // ctx3Count
        for item in graphones {
            let src = Array(item.src.utf8)
            let dst = Array(item.dst.utf8)
            out.append(UInt8(src.count))
            out.append(UInt8(dst.count))
            out.append(contentsOf: src)
            out.append(contentsOf: dst)
        }
        pad4(&out)
        for _ in 0 ..< 256 { appendI16(&out, quant(-6.0)) }
        for _ in 0 ..< 256 { appendI16(&out, 0) }
        for item in sortedBi { appendU16(&out, UInt16((item.from << 8) | item.to)) }
        pad4(&out)
        for item in sortedBi { appendI16(&out, quant(item.logProb)) }
        pad4(&out)
        return out
    }

    @Test func pairHinglishTransliteratorDecodesCPARv1SchwaVariantsAndRoundTripsInPackStore() throws {
        // Extended Hinglish normalizations & bounded schwa restoration.
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "sarkar").contains("sarakar"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "karna").contains("karana"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "ladki").contains("ladaki"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "kyunki").contains("kyonki"))
        #expect(DevanagariTransliterator.normalizedQueryKeys(for: "chahiye").contains("chahie"))

        // Minimal CPAR v1 mapping "school" -> "स्कूल" (g0="s"->"स्", g1="ch"->"क", g2="oo"->"ू", g3="l"->"ल").
        let graphones: [GraphoneSpec] = [
            .init(src: "s", dst: "स्"),
            .init(src: "ch", dst: "क"),
            .init(src: "oo", dst: "ू"),
            .init(src: "l", dst: "ल"),
        ]
        let bos = graphones.count
        let eos = graphones.count + 1
        let pairData = Self.makeTinyCPARv1(
            graphones: graphones,
            bigrams: [
                BigramSpec(from: bos, to: 0, logProb: -0.1),
                BigramSpec(from: 0, to: 1, logProb: -0.1),
                BigramSpec(from: 1, to: 2, logProb: -0.1),
                BigramSpec(from: 2, to: 3, logProb: -0.1),
                BigramSpec(from: 3, to: eos, logProb: -0.1),
            ]
        )
        let pairModel = try #require(DevanagariPairTransliterator(data: pairData))
        let hyps = pairModel.transliterate("school")
        #expect(hyps.first?.text == "स्कूल")

        let lexData = try LexiconBuilder.build([
            .init(spelling: "स्कूल", count: 800, explicitKey: DevanagariTransliterator.devanagariToKey("स्कूल")),
            .init(spelling: "नमस्ते", count: 500, explicitKey: "namaste"),
        ])
        let lex = try #require(Lexicon(data: lexData))
        let withoutPair = DevanagariComposer.candidates(forLatin: "school", lexicons: [lex])
        #expect(withoutPair.first != "स्कूल")
        let withPair = DevanagariComposer.candidates(forLatin: "school", lexicons: [lex], transliterator: pairModel)
        #expect(withPair.first == "स्कूल")

        // Demoted offensive words remain demoted even when discovered via Pair 4-gram.
        let demoted = DevanagariComposer.candidates(
            forLatin: "school", lexicons: [lex], transliterator: pairModel, deprioritized: ["स्कूल"]
        )
        #expect(demoted.last == "school")

        // LanguagePackStore round-trips hi.pair and counts it in extraBytes.
        let container = FileManager.default.temporaryDirectory.appending(path: "pack-pair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        try LanguagePackStore.installPack(
            for: .hi, lexiconData: lexData, ngramData: nil, transliteratorData: pairData, container: container
        )
        let resources = try #require(LanguagePackStore.resolveResources(for: .hi, container: container))
        let pairURL = try #require(resources.transliteratorURL)
        let loadedPair = try #require(DevanagariPairTransliterator(contentsOf: pairURL))
        #expect(loadedPair.transliterate("school").first?.text == "स्कूल")
        let info = try #require(LanguagePackStore.installedPackInfo(for: .hi, container: container))
        #expect(info.extraBytes == Int64(pairData.count))
    }
}
