@testable import CursiveKeyboardKit
import CoreML
import Testing
import UIKit

/// Cases the user reported that had no test of their own (audit, 2026-11-14). Each names the
/// report; the rest of the reported cases are covered where their feature is tested
/// (`docs/decisions.md` lists them).
@MainActor
struct ReportedCornerCaseTests {
    /// 2026-11-13: the swipe model gave garbage on the phone ("hello" → "hexastyle") because
    /// Core ML returned rows padded for alignment and they were read as packed.
    @Test(arguments: [MLMultiArrayDataType.float32, .float16])
    func paddedModelOutputIsReadByStrides(_ type: MLMultiArrayDataType) throws {
        let steps = 3, classes = 5, padded = 8
        let size = type == .float32 ? 4 : 2
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: steps * padded * size, alignment: 16)
        for step in 0 ..< steps {
            for cls in 0 ..< padded {
                let value: Float = cls < classes ? Float(step * 10 + cls) : -999 // padding
                if type == .float32 {
                    pointer.storeBytes(of: value, toByteOffset: (step * padded + cls) * 4, as: Float.self)
                } else {
                    pointer.storeBytes(of: Float16(value), toByteOffset: (step * padded + cls) * 2, as: Float16.self)
                }
            }
        }
        let array = try MLMultiArray(
            dataPointer: pointer, shape: [1, NSNumber(value: steps), NSNumber(value: classes)], dataType: type,
            strides: [NSNumber(value: steps * padded), NSNumber(value: padded), 1]
        ) { $0.deallocate() }
        let read = CoreMLSwipeEncoder.read(array)
        #expect(read.steps == steps && read.classes == classes)
        #expect(read.logProbs == (0 ..< steps).flatMap { step in (0 ..< classes).map { Float(step * 10 + $0) } })
    }

    /// 2026-11-14: "how do I know that the center suggestion is a real word?" A word the
    /// dictionaries don't know is shown in quotes while it's typed; a real word plainly.
    @Test func aTypedNonWordIsQuotedAndARealWordIsNot() throws {
        let keyboard = try KeyboardHarness()
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("helo")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("“helo”"))
        keyboard.type("x")
        keyboard.backspace(2)
        keyboard.type("lo")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("hello"))
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains("“hello”"))
    }

    /// 2026-11-14: "i" wasn't capitalised in Safari (search fields and many web fields turn
    /// capitalisation off but keep correction on, and Apple's keyboard still fixes "i" there).
    @Test func iIsCapitalisedInASearchFieldWithoutAutocapitalisation() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.keyboardType = .webSearch
        keyboard.field.autocapitalizationType = .none
        keyboard.type("so i ")
        #expect(keyboard.text == "so I ")
    }

    @Test func iStaysLowercaseInAddressAndCorrectionFreeFields() throws {
        let url = try KeyboardHarness()
        url.field.keyboardType = .URL
        url.type("i ")
        #expect(url.text == "i ")
        let plain = try KeyboardHarness()
        plain.field.autocorrectionType = .no
        plain.type("i ")
        #expect(plain.text == "i ")
    }

    /// 2026-11-14: "i" before punctuation is capitalised too ("so i," → "so I,").
    @Test(arguments: [",", ".", "?", "!"])
    func iBeforePunctuationIsCapitalised(_ mark: String) throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i")
        keyboard.tap(.character(mark))
        #expect(keyboard.text.hasPrefix("so I\(mark)"), "got \(keyboard.text)")
    }

    /// 2026-11-14: keeping a lowercase "i" is for that one "i": tapping "i" in the bar, or
    /// backspace right after, puts it back, and the next "i" is capitalised again.
    @Test func tappingIInTheBarKeepsThisOneLowercase() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        #expect(keyboard.text == "so I ")
        keyboard.pick("i")
        #expect(keyboard.text == "so i ")
        keyboard.type("and i ")
        #expect(keyboard.text == "so i and I ")
    }

    @Test func backspaceRightAfterKeepsThisOneLowercase() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.backspace()
        #expect(keyboard.text == "so i")
        keyboard.type(" and i ")
        #expect(keyboard.text == "so i and I ")
    }

    /// 2026-11-14: one kept lowercase "i" became a learned word that beat "I". Now one keep
    /// teaches only an ordinary use; keeping it lowercase again makes it stick, and then the
    /// keyboard stops capitalising it (user: no rule should override what the user wants).
    @Test func keepingALowercaseIAgainMakesItStick() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.type("so i ")
        keyboard.pick("i")
        keyboard.type("went ")
        #expect(keyboard.uses("i") < LearnedWords.newWordThreshold)
        keyboard.type("and i ")
        #expect(keyboard.text == "so i went and I ", "one keep doesn't stick")
        keyboard.pick("i")
        keyboard.type("left ")
        #expect(keyboard.learned.keptCasings["i"] == 2)
        keyboard.type("so i ")
        #expect(keyboard.text == "so i went and i left so i ")
    }

    /// 2026-11-14: "builtin" became "built in" and "buiktin" wasn't corrected; the dictionary
    /// has "built-in". "abd" wasn't corrected to "and" (the dictionary has the acronym "ABD").
    @Test func compoundsKeepTheirHyphenAndAcronymsDontBlockCorrections() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for (typed, context, expected) in [
            ("builtin", ["a"], "built-in"), ("builtin", [], "Built-in"), ("buiktin", ["a"], "built-in"),
            ("abd", ["salt"], "and"), ("abd", ["you"], "and"),
        ] as [(String, [String], String)] {
            let out = Autocorrection.correction(
                for: context.isEmpty ? typed.capitalized : typed, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
            #expect(out == expected, "\(typed) after \(context): \(out ?? "nil")")
        }
    }

    /// 2026-11-17: "inly" (a rare real word) wasn't corrected to "only". A rare word with a
    /// far likelier word one slip away is corrected when the sentence model agrees, from
    /// Balanced; rare words that fit stay.
    @Test func aRareWordOneSlipFromACommonOneIsCorrected() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        func correct(_ typed: String, after context: [String], _ strength: CorrectionStrength = .balanced) -> String? {
            Autocorrection.correction(
                for: context.isEmpty ? typed.capitalized : typed, lexicons: [lexicon], strength: strength,
                atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
        }
        #expect(correct("inly", after: ["the"]) == "only")
        #expect(correct("inly", after: ["not"]) == "only")
        #expect(correct("inly", after: ["is", "the"]) == "only")
        #expect(correct("inly", after: ["the"], .cautious) == nil, "Cautious keeps real words")
        #expect(correct("inky", after: ["the"]) == nil, "nothing far likelier one slip away")
        #expect(correct("quokka", after: ["a"]) == nil)
        #expect(correct("inly", after: ["the"]) == "only")
    }

    /// 2026-11-17 (Claude app, Balanced): "uo", "mispellings", "mispellibgs" and
    /// "autocorrectjbg" weren't corrected, though nothing else comes near them. The best
    /// correction was found but rejected for being rare ("misspellings", "autocorrecting") or
    /// just under the two-letter bar ("up"), or not found at all (a missing letter plus a slip).
    @Test func typosWithNothingElseNearAreCorrected() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for (typed, context, expected) in [
            ("uo", ["pick"], "up"), ("uo", ["it"], "up"),
            ("mispellings", ["the"], "misspellings"), ("mispellings", ["no"], "misspellings"),
            ("mispellibgs", ["the"], "misspellings"), ("mispellibgs", [], "Misspellings"),
            ("autocorrectjbg", ["is"], "autocorrecting"), ("autocorrectjbg", [], "Autocorrecting"),
        ] as [(String, [String], String)] {
            let out = Autocorrection.correction(
                for: context.isEmpty ? typed.capitalized : typed, lexicons: [lexicon], strength: .balanced,
                atSentenceStart: context.isEmpty,
                contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
                pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
            )
            #expect(out == expected, "\(typed) after \(context): \(out ?? "nil")")
        }
    }

    /// 2026-11-17, on the phone: swiping "what's" and typing "uo" left "uo". Corrected here
    /// with the real dictionary and no learned words, so the phone's difference is its own
    /// data (see `docs/decisions.md`).
    @Test func aTypedTypoAfterASwipedWordIsCorrected() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.correctionStrength = .balanced
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon, contextModel: model)
        keyboard.swipe("what's")
        keyboard.type("uo ")
        #expect(keyboard.text == "what's up ")
        let typed = try KeyboardHarness(settings: settings, lexicon: lexicon)
        typed.controller.decoderEngine = TestModels.engine(lexicon: lexicon, contextModel: model)
        typed.type("what's uo ")
        #expect(typed.text == "what’s up ") // smart punctuation curls a typed apostrophe
    }

    /// 2026-11-17, on the phone: still "uo" with "UI" in the personal dictionary.
    @Test func aPersonalWordNearATypoDoesntBlockItsCorrection() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.correctionStrength = .balanced
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: model))
        engine.setPersonalWords(["UI"])
        keyboard.controller.decoderEngine = engine
        keyboard.swipe("what's")
        keyboard.type("uo ")
        #expect(keyboard.text == "what's up ")
    }

    /// 2026-11-17, on the phone: "what's uo" stayed, with "ui" learned (6 uses) one slip
    /// away, against "up" with 66. The user's own word counted as common as "up" and left
    /// "uo" looking ambiguous; how often each is used settles it.
    @Test func aRarelyUsedOwnWordNearATypoDoesntBlockAMuchUsedOne() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.correctionStrength = .balanced
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon, contextModel: model)
        keyboard.learned.record("ui", weight: 6, lexicon: lexicon)
        keyboard.learned.record("up", weight: 66, lexicon: lexicon)
        keyboard.controller.updatePersonalization()
        keyboard.controller.decoderEngine?.refreshLearnedWords()
        keyboard.swipe("what's")
        keyboard.type("uo ")
        #expect(keyboard.text == "what's up ")
    }

    /// Hunted down 2026-11-14 (the user remembered issues with corrections, manual fixes and
    /// punctuation but not the details): the last word of a line wasn't corrected, nor "i"
    /// capitalised, before return.
    @Test func returnCorrectsTheLastWordOfALine() throws {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(text: "We ", settings: settings)
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("helo")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "We hello\n")
        keyboard.backspace() // undone like any correction
        #expect(keyboard.text == "We helo")
        let pronoun = try KeyboardHarness()
        pronoun.field.autocapitalizationType = .sentences
        pronoun.type("so i")
        pronoun.tap(.returnKey)
        #expect(pronoun.text == "so I\n")
    }

    /// Hunted down 2026-11-14: after picking the original or the correction in the bar,
    /// punctuation went after the space ("teh ."), unlike after any other picked word.
    @Test(arguments: [true, false])
    func punctuationAfterAPickInTheCorrectionBarGoesBeforeTheSpace(_ keepsOriginal: Bool) throws {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(text: "We ", settings: settings)
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("helo ")
        #expect(keyboard.text == "We hello ")
        keyboard.pick(keepsOriginal ? "helo" : "hello")
        keyboard.tap(.character("."))
        #expect(keyboard.text == (keepsOriginal ? "We helo. " : "We hello. "))
    }

    /// Hunted down 2026-11-14: contractions typed without the apostrophe. "thats", "hes",
    /// "shes" weren't corrected (near "that", "her"); "im", "cant", "wont" are rare words
    /// too, so need the contraction to be far more likely; "its", "were", "ill" stay.
    @Test func missingApostrophesGoIn() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")) else { return }
        for (typed, expected) in [
            ("thats", "that's"), ("hes", "he's"), ("shes", "she's"), ("im", "I'm"), ("ive", "I've"),
            ("cant", "can't"), ("wont", "won't"), ("dont", "don't"), ("its", nil), ("were", nil), ("ill", nil),
        ] as [(String, String?)] {
            let out = Autocorrection.correction(for: typed, lexicons: [lexicon], atSentenceStart: false)
            #expect(out == expected, "\(typed): \(out ?? "nil")")
        }
        #expect(Autocorrection.correction(for: "Thats", lexicons: [lexicon], atSentenceStart: true) == "That's")
        #expect(Autocorrection.correction(for: "cant", lexicons: [lexicon], isUserWord: { $0 == "cant" },
                                          atSentenceStart: false) == nil)
    }

    /// 2026-11-14: "I" stopped being capitalised mid-sentence. A lowercase "i" typed where the
    /// fix doesn't apply (a field with capitalisation and correction off) was learned like any
    /// word, and two such uses made the keyboard treat "i" as the user's own casing everywhere.
    /// Only putting the capital back down on purpose counts.
    @Test func aLowercaseITypedWhereTheFixIsOffDoesntStopIt() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocapitalizationType = .none
        keyboard.field.autocorrectionType = .no
        keyboard.type("so i went and i saw what i did ")
        keyboard.send()
        keyboard.field.autocapitalizationType = .sentences
        keyboard.field.autocorrectionType = .default
        keyboard.type("so i ")
        #expect(keyboard.text == "so I ")
    }

    /// 2026-11-14: "USB-C" typed, then gone back to: tapping it in quotes in the bar did
    /// nothing. Tapping a quoted word keeps it as a word, wherever it is.
    @Test func tappingAQuotedEarlierWordAddsIt() throws {
        let keyboard = try KeyboardHarness()
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("we said USB-C and more ")
        try keyboard.moveCursor(after: "USB-C")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("“USB-C”"))
        keyboard.pick("USB-C")
        #expect(keyboard.learned.added.contains("USB-C"))
        // "Added", then the word without quotes: it's known now.
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains("“USB-C”"))
        #expect(keyboard.text == "we said USB-C and more ", "the text is left alone")
        // A known word tapped adds nothing.
        try keyboard.moveCursor(after: "said")
        keyboard.pick("said")
        #expect(!keyboard.learned.added.contains("said"))
    }
}
