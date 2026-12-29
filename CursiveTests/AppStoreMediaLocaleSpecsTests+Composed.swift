@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing
import UIKit

/// Composed-layout (Zhuyin, Kana flick) and swipe validation helpers for `AppStoreMediaLocaleSpecsTests`.
extension AppStoreMediaLocaleSpecsTests {
    struct ComposedExpectation {
        let locale: String
        let shotWords: [LocaleMediaSpec.ComposedWord]
        let expectedShot: String
        let videoSentences: [LocaleMediaSpec.ComposedSentence]
        let expectedVideo: String
    }

    func validateInputModeKeys(
        locale: String,
        spec: LocaleMediaSpec,
        language: KeyboardLanguage,
        layout: LetterLayout,
        scalars: Set<UnicodeScalar>
    ) throws {
        switch spec.inputMode {
        case let .swipe(shotWords, _, videoSentences, _):
            #expect(layout.supportsSwiping, "\(locale) swipe spec requires swipeable layout")
            checkScalarKeys(
                shotWords.map(\.keys) + videoSentences.flatMap(\.words).map(\.keys),
                in: scalars, locale: locale
            )
            checkTerminators(videoSentences.map(\.terminator), language: language, locale: locale)
        case let .tapOnly(prefix, remainder, _, videoText, _):
            #expect(!layout.supportsSwiping, "\(locale) tapOnly spec should be tap-only layout")
            for scalar in (prefix + remainder + videoText).unicodeScalars where scalar != " " {
                let base = LocaleMediaSpec.unshiftedBase(for: scalar, layoutID: spec.layoutID) ?? scalar
                #expect(scalars.contains(base), "\(locale) missing base key '\(base)' for '\(scalar)'")
            }
        case let .zhuyin(shotWords, _, videoSentences, _):
            #expect(layout == .zhuyin, "\(locale) zhuyin spec requires zhuyin layout")
            checkScalarKeys(
                shotWords.map(\.keys) + videoSentences.flatMap(\.words).map(\.keys),
                in: scalars, locale: locale
            )
            checkTerminators(videoSentences.map(\.terminator), language: language, locale: locale)
        case let .kanaFlick(shotWords, _, videoSentences, _):
            #expect(layout == .japaneseKana, "\(locale) kanaFlick spec requires japaneseKana layout")
            try checkKanaWords(
                shotWords.map(\.keys) + videoSentences.flatMap(\.words).map(\.keys),
                in: scalars, locale: locale
            )
        }
    }

    private func checkScalarKeys(_ words: [String], in scalars: Set<UnicodeScalar>, locale: String) {
        for word in words {
            for scalar in word.unicodeScalars {
                #expect(scalars.contains(scalar), "\(locale) missing key '\(scalar)' for '\(word)'")
            }
        }
    }

    private func checkTerminators(
        _ terminators: [LocaleMediaSpec.SentenceTerminator],
        language: KeyboardLanguage,
        locale: String
    ) {
        for terminator in terminators {
            if case let .numbersPunctuation(symbol) = terminator {
                #expect(
                    language.numbersPunctuationRow.contains(symbol),
                    "\(locale) missing terminator '\(symbol)' in numbersPunctuationRow"
                )
            }
        }
    }

    private func checkKanaWords(_ words: [String], in scalars: Set<UnicodeScalar>, locale: String) throws {
        for word in words {
            var previousCenterBase: String?
            for char in word {
                let step = try #require(
                    LocaleMediaSpec.kanaFlickStep(for: char),
                    "\(locale) missing kana flick mapping for '\(char)'"
                )
                #expect(
                    step.baseKey.unicodeScalars.allSatisfy { scalars.contains($0) },
                    "\(locale) missing kana base key '\(step.baseKey)'"
                )
                if step.direction == .center {
                    #expect(
                        step.baseKey != previousCenterBase,
                        "\(locale) '\(word)' has consecutive center taps on '\(step.baseKey)'"
                    )
                    previousCenterBase = step.dakutenTaps == 0 ? step.baseKey : nil
                } else {
                    previousCenterBase = nil
                }
            }
        }
    }

    func validateZhuyin(_ exp: ComposedExpectation, assets: PackAssets, failures: inout [String]) {
        validateComposed(exp, kind: "zhuyin", failures: &failures) { keys, prior in
            PinyinComposer.candidates(
                forZhuyin: keys, lexicons: [assets.lexicon], contextModel: assets.ngram, before: prior
            ).first?.text
        }
    }

    func validateKanaFlick(_ exp: ComposedExpectation, assets: PackAssets, failures: inout [String]) {
        validateComposed(exp, kind: "kana", failures: &failures) { keys, prior in
            JapaneseComposer.candidates(
                forHiragana: keys, lexicons: [assets.lexicon], contextModel: assets.ngram,
                connectionMatrix: assets.connection, before: prior
            ).first?.text
        }
    }

    private func validateComposed(
        _ exp: ComposedExpectation,
        kind: String,
        failures: inout [String],
        decode: (String, [String]) -> String?
    ) {
        var prior: [String] = []
        for word in exp.shotWords {
            let top = decode(word.keys, prior)
            if top != word.expected {
                let actual = top ?? "nil"
                failures.append("\(exp.locale)/\(kind)/shot: '\(word.keys)' != '\(word.expected)' (got '\(actual)')")
            }
            prior.append(top ?? word.expected)
        }
        if prior.joined() != exp.expectedShot {
            failures.append("\(exp.locale)/\(kind)/shot: '\(prior.joined())' != '\(exp.expectedShot)'")
        }
        var sentences: [String] = []
        for (idx, sentence) in exp.videoSentences.enumerated() {
            var sPrior: [String] = []
            for word in sentence.words {
                let top = decode(word.keys, sPrior)
                if top != word.expected {
                    let actual = top ?? "nil"
                    let tag = "\(exp.locale)/\(kind)/video[\(idx)]"
                    failures.append("\(tag): '\(word.keys)' != '\(word.expected)' (got '\(actual)')")
                }
                sPrior.append(top ?? word.expected)
            }
            let suffix = if case let .numbersPunctuation(sym) = sentence.terminator { sym } else { "." }
            sentences.append(sPrior.joined() + suffix)
        }
        if sentences.joined() != exp.expectedVideo {
            failures.append("\(exp.locale)/\(kind)/video: '\(sentences.joined())' != '\(exp.expectedVideo)'")
        }
    }

    func validateSwipe(
        locale: String,
        spec: LocaleMediaSpec,
        assets: PackAssets,
        expectation: SwipeExpectation,
        failures: inout [String]
    ) -> Bool {
        guard let language = KeyboardLanguage(rawValue: spec.languageID),
              let layout = LetterLayout(rawValue: spec.layoutID)
        else { return false }
        guard let engine = TestModels.engine(lexicon: assets.lexicon, contextModel: assets.ngram) else {
            failures.append("\(locale): failed to construct SwipeDecoderEngine")
            return true
        }
        engine.japaneseConnectionMatrix = assets.connection
        engine.devanagariTransliterator = assets.transliterator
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
}
