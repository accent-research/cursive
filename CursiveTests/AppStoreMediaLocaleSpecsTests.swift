@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing
import UIKit

/// Validates all 38 App Store media locale specifications against `scripts/asc_localizations/1.2.1.json`,
/// physical keyboard layouts, shipped lexicons, and `SwipeDecoderEngine` on phone and iPad geometries.
@MainActor
struct AppStoreMediaLocaleSpecsTests {
    struct PackAssets {
        let lexicon: Lexicon
        let ngram: NGramModel?
        let connection: JapaneseConnectionMatrix?
        let transliterator: DevanagariPairTransliterator?
    }

    struct SwipeExpectation {
        let shotWords: [LocaleMediaSpec.SwipeWord]
        let expectedShot: String
        let videoSentences: [LocaleMediaSpec.SwipeSentence]
        let expectedVideo: String
    }

    struct CheckContext {
        let locale: String
        let language: KeyboardLanguage
        let geometry: String
        let section: String
        let usesWordSpaces: Bool
        let keys: [SwipeKey]
        let lookup: [String: CGPoint]
        let keySize: CGSize
        let boardSize: CGSize
        let engine: SwipeDecoderEngine
        let view: KeyboardView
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

    @Test func coversExact38AppStoreConnectLocales() throws {
        let jsonURL = Self.repoRoot.appending(path: "scripts/asc_localizations/1.2.1.json")
        let data = try Data(contentsOf: jsonURL)
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(dict.count == 38)
        #expect(Set(LocaleMediaSpec.all.keys) == Set(dict.keys))
    }

    @Test func everyKeyAndTerminatorExistsOnDefaultLayout() throws {
        for (locale, spec) in LocaleMediaSpec.all.sorted(by: { $0.key < $1.key }) {
            let language = try #require(KeyboardLanguage(rawValue: spec.languageID), "\(locale) language")
            let layout = try #require(LetterLayout(rawValue: spec.layoutID), "\(locale) layout")
            #expect(layout == language.defaultLayout, "\(locale) should use default layout")
            let scalars = Set(layout.rowStrings.joined().unicodeScalars)
            #expect(
                spec.anchorKey.unicodeScalars.allSatisfy { scalars.contains($0) },
                "\(locale) anchorKey \(spec.anchorKey)"
            )
            switch spec.inputMode {
            case let .swipe(shotWords, _, videoSentences, _):
                #expect(layout.supportsSwiping, "\(locale) swipe spec requires swipeable layout")
                for word in shotWords + videoSentences.flatMap(\.words) {
                    for scalar in word.keys.unicodeScalars {
                        #expect(scalars.contains(scalar), "\(locale) missing key '\(scalar)' for '\(word.keys)'")
                    }
                }
                for sentence in videoSentences {
                    if case let .numbersPunctuation(symbol) = sentence.terminator {
                        #expect(
                            language.numbersPunctuationRow.contains(symbol),
                            "\(locale) missing terminator '\(symbol)' in numbersPunctuationRow"
                        )
                    }
                }
            case let .tapOnly(prefix, remainder, _, videoText, _):
                #expect(!layout.supportsSwiping, "\(locale) tapOnly spec should be tap-only layout")
                for scalar in (prefix + remainder + videoText).unicodeScalars where scalar != " " {
                    let base = LocaleMediaSpec.thaiUnshiftedBase[scalar] ?? scalar
                    #expect(scalars.contains(base), "\(locale) missing base key '\(base)' for '\(scalar)'")
                }
            }
        }
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func dictionarySearchAndSwipeDecodingAcrossAllLocales() throws {
        let packsDir = Self.packsDirectory
        var failures: [String] = []
        var loadedLocales = 0
        for (locale, spec) in LocaleMediaSpec.all.sorted(by: { $0.key < $1.key })
            where validateLocale(locale: locale, spec: spec, packsDir: packsDir, failures: &failures)
        {
            loadedLocales += 1
        }
        if ProcessInfo.processInfo.environment["CURSIVE_PACKS_DIR"] != nil {
            #expect(
                loadedLocales == 38,
                "Expected all 38 locales to load from CURSIVE_PACKS_DIR, got \(loadedLocales)"
            )
        }
        #expect(failures.isEmpty, Comment(rawValue: "Locale spec failures:\n" + failures.joined(separator: "\n")))
    }
}

private extension AppStoreMediaLocaleSpecsTests {
    func validateLocale(
        locale: String, spec: LocaleMediaSpec, packsDir: URL, failures: inout [String]
    ) -> Bool {
        guard let language = KeyboardLanguage(rawValue: spec.languageID),
              let layout = LetterLayout(rawValue: spec.layoutID)
        else {
            failures.append("\(locale): invalid language/layout")
            return false
        }
        guard let assets = loadPack(for: language, packsDir: packsDir) else { return false }
        if BuiltInWordList(lexicon: assets.lexicon).matches(spec.dictionarySearch).isEmpty {
            failures.append("\(locale): dictionarySearch '\(spec.dictionarySearch)' returned no matches")
        }
        guard case let .swipe(shotWords, expectedShot, videoSentences, expectedVideo) = spec.inputMode else {
            return true
        }
        guard let engine = TestModels.engine(lexicon: assets.lexicon, contextModel: assets.ngram) else {
            failures.append("\(locale): failed to construct SwipeDecoderEngine")
            return true
        }
        engine.japaneseConnectionMatrix = assets.connection
        engine.devanagariTransliterator = assets.transliterator
        let expectation = SwipeExpectation(
            shotWords: shotWords, expectedShot: expectedShot,
            videoSentences: videoSentences, expectedVideo: expectedVideo
        )
        for geometry in [("phone", CGFloat(390)), ("ipad", CGFloat(1024))] {
            let view = makeKeyboardView(language: language, layout: layout, width: geometry.1)
            let keys = view.swipeKeys()
            let ctx = CheckContext(
                locale: locale, language: language, geometry: geometry.0, section: "shot",
                usesWordSpaces: spec.usesWordSpaces, keys: keys,
                lookup: keyCenters(from: keys, boardSize: view.bounds.size),
                keySize: keyDimensions(from: keys, anchor: spec.anchorKey, boardSize: view.bounds.size),
                boardSize: view.bounds.size, engine: engine, view: view
            )
            validateGeometry(expectation: expectation, context: ctx, failures: &failures)
        }
        return true
    }

    func validateGeometry(
        expectation: SwipeExpectation,
        context ctx: CheckContext,
        failures: inout [String]
    ) {
        let shotDecoded = checkWords(expectation.shotWords, parameters: .screenshot, context: ctx, failures: &failures)
        let assembledShot = assembleSentence(
            shotDecoded, language: ctx.language, usesWordSpaces: ctx.usesWordSpaces, terminator: nil
        )
        if assembledShot != expectation.expectedShot {
            failures.append(
                "\(ctx.locale)/\(ctx.geometry)/shot: assembled '\(assembledShot)' != '\(expectation.expectedShot)'"
            )
        }
        var assembledSentences: [String] = []
        for (sIdx, sentence) in expectation.videoSentences.enumerated() {
            let videoCtx = CheckContext(
                locale: ctx.locale, language: ctx.language, geometry: ctx.geometry,
                section: "video[\(sIdx)]", usesWordSpaces: ctx.usesWordSpaces,
                keys: ctx.keys, lookup: ctx.lookup, keySize: ctx.keySize,
                boardSize: ctx.boardSize, engine: ctx.engine, view: ctx.view
            )
            let decoded = checkWords(sentence.words, parameters: .default, context: videoCtx, failures: &failures)
            assembledSentences.append(assembleSentence(
                decoded, language: ctx.language, usesWordSpaces: ctx.usesWordSpaces, terminator: sentence.terminator
            ))
        }
        let joiner = ctx.usesWordSpaces ? " " : ""
        let assembledVideo = assembledSentences.joined(separator: joiner)
        if assembledVideo != expectation.expectedVideo {
            failures.append(
                "\(ctx.locale)/\(ctx.geometry)/video: assembled '\(assembledVideo)' != '\(expectation.expectedVideo)'"
            )
        }
    }

    func assembleSentence(
        _ words: [String],
        language: KeyboardLanguage,
        usesWordSpaces: Bool,
        terminator: LocaleMediaSpec.SentenceTerminator?
    ) -> String {
        guard !words.isEmpty else { return "" }
        var adjusted = words
        if language.script.hasCase, !language.usesComposition, let first = adjusted[0].first {
            let upper = language.uppercasedCharacter(String(first))
            adjusted[0] = upper + adjusted[0].dropFirst()
        }
        let body = adjusted.joined(separator: usesWordSpaces ? " " : "")
        switch terminator {
        case .none: return body
        case .doubleSpace: return body + "."
        case let .numbersPunctuation(symbol): return body + symbol
        }
    }

    func makeKeyboardView(
        language: KeyboardLanguage, layout: LetterLayout, width: CGFloat
    ) -> KeyboardView {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.language = language
        view.letterLayout = layout
        let height = KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        return view
    }

    func loadPack(for language: KeyboardLanguage, packsDir: URL) -> PackAssets? {
        if language == .enUS, let appex = TestModels.appex,
           let resources = LanguagePackStore.resolveResources(for: .enUS, bundle: Bundle(url: appex) ?? .main),
           let lexicon = Lexicon(contentsOf: resources.lexiconURL)
        {
            let ngram = resources.ngramURL.flatMap { NGramModel(contentsOf: $0, lexicon: lexicon) }
            return PackAssets(lexicon: lexicon, ngram: ngram, connection: nil, transliterator: nil)
        }
        let dir = packsDir.appending(path: language.rawValue)
        guard let lexicon = Lexicon(contentsOf: dir.appending(path: "\(language.rawValue).lexicon")) else { return nil }
        let ngramURL = dir.appending(path: "\(language.rawValue).ngram")
        let ngram = FileManager.default.fileExists(atPath: ngramURL.path)
            ? NGramModel(contentsOf: ngramURL, lexicon: lexicon) : nil
        let connURL = dir.appending(path: "\(language.rawValue).conn")
        let conn = FileManager.default.fileExists(atPath: connURL.path)
            ? JapaneseConnectionMatrix(contentsOf: connURL) : nil
        let pairURL = dir.appending(path: "\(language.rawValue).pair")
        let pair = FileManager.default.fileExists(atPath: pairURL.path)
            ? DevanagariPairTransliterator(contentsOf: pairURL) : nil
        return PackAssets(lexicon: lexicon, ngram: ngram, connection: conn, transliterator: pair)
    }

    func keyCenters(from keys: [SwipeKey], boardSize: CGSize) -> [String: CGPoint] {
        var map: [String: CGPoint] = [:]
        for key in keys {
            let point = CGPoint(x: key.center.x * boardSize.width, y: key.center.y * boardSize.height)
            map[key.label] = point
            map[key.label.lowercased()] = point
        }
        return map
    }

    func keyDimensions(from keys: [SwipeKey], anchor: String, boardSize: CGSize) -> CGSize {
        let lower = anchor.lowercased()
        if let key = keys.first(where: { $0.label.lowercased() == lower }) {
            return CGSize(
                width: max(key.frame.width * boardSize.width, 1),
                height: max(key.frame.height * boardSize.height, 1)
            )
        }
        return CGSize(width: 38, height: 46)
    }

    func checkWords(
        _ words: [LocaleMediaSpec.SwipeWord],
        parameters: HumanSwipeParameters,
        context ctx: CheckContext,
        failures: inout [String]
    ) -> [String] {
        var prior: [String] = []
        var occurrences: [String: Int] = [:]
        for word in words {
            let count = occurrences[word.keys, default: 0]
            occurrences[word.keys] = count + 1
            let centres = word.keys.compactMap { ctx.lookup[String($0)] ?? ctx.lookup[String($0).lowercased()] }
            guard centres.count == word.keys.count else {
                failures.append("\(ctx.locale)/\(ctx.geometry)/\(ctx.section): missing key for '\(word.keys)'")
                continue
            }
            let seed = HumanSwipePath.seed(for: word.keys, occurrence: count)
            let excursion = SwipeExcursionGeometry(
                barMinY: -KeyboardView.topBarHeight, barMaxY: 0,
                boardMinX: 0, boardMaxX: ctx.boardSize.width
            )
            let samples = HumanSwipePath.generate(
                through: centres, keySize: ctx.keySize, seed: seed,
                parameters: parameters, gesture: word.gesture, excursion: excursion
            )
            let path = buildSwipePath(
                word: word, samples: samples, context: ctx, failures: &failures
            )
            guard let path else { continue }
            let decoded = ctx.engine.decode(path, keys: ctx.keys, context: prior)
            guard let top = decoded.first else {
                failures.append("\(ctx.locale)/\(ctx.geometry)/\(ctx.section): '\(word.keys)' decoded empty")
                continue
            }
            if top.lowercased() != word.expected.lowercased() {
                failures.append(
                    "\(ctx.locale)/\(ctx.geometry)/\(ctx.section): '\(word.keys)' expected '\(word.expected)' "
                        + "got '\(top)' (top5=\(Array(decoded.prefix(5))))"
                )
            }
            let cased = applyGestureCasing(top, gesture: word.gesture, language: ctx.language)
            prior.append(cased)
        }
        return prior
    }

    func buildSwipePath(
        word: LocaleMediaSpec.SwipeWord,
        samples: [HumanSwipeSample],
        context ctx: CheckContext,
        failures: inout [String]
    ) -> SwipePath? {
        if word.gesture == .normal {
            return SwipePath(
                points: samples.map {
                    SwipePoint(
                        x: Double($0.point.x / ctx.boardSize.width),
                        y: Double($0.point.y / ctx.boardSize.height),
                        time: $0.time
                    )
                },
                width: Double(ctx.boardSize.width),
                height: Double(ctx.boardSize.height)
            )
        }
        guard let first = samples.first, let originKey = ctx.view.key(at: first.point) else {
            failures.append("\(ctx.locale)/\(ctx.geometry)/\(ctx.section): no originKey for '\(word.keys)'")
            return nil
        }
        let pairs = samples.map { ($0.point, $0.time) }
        var tracking = KeyboardView.SwipeTracking(
            touch: ObjectIdentifier(NSObject()), origin: first.point, originKey: originKey,
            startTime: first.time, samples: [pairs[0]]
        )
        ctx.view.updateSwipeUpCapitalization(&tracking, with: pairs)
        tracking.samples = pairs
        let expectAllCaps = word.gesture == .loopAllCaps
        if !tracking.capitalizedBySwipeUp || tracking.allCapsBySwipeUp != expectAllCaps {
            failures.append(
                "\(ctx.locale)/\(ctx.geometry)/\(ctx.section): '\(word.keys)' gesture \(word.gesture) "
                    + "got cap=\(tracking.capitalizedBySwipeUp) allCaps=\(tracking.allCapsBySwipeUp)"
            )
            return nil
        }
        let prepared = ctx.view.prepareSwipeJob(samples: pairs, tracking: tracking)
        if let single = prepared.singleLetter {
            failures.append(
                "\(ctx.locale)/\(ctx.geometry)/\(ctx.section): '\(word.keys)' collapsed to single letter '\(single)'"
            )
            return nil
        }
        return prepared.path
    }

    func applyGestureCasing(
        _ word: String, gesture: SwipeGestureKind, language: KeyboardLanguage
    ) -> String {
        switch gesture {
        case .normal: return word
        case .swipeUpCapitalize:
            guard language.script.hasCase, let first = word.first else { return word }
            return language.uppercasedCharacter(String(first)) + word.dropFirst()
        case .loopAllCaps:
            return SwipeSuggestions.Casing.upper.apply(to: word)
        }
    }
}
