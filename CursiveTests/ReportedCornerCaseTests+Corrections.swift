import CoreML
@testable import CursiveKeyboardKit
import Testing
import UIKit

extension ReportedCornerCaseTests {
    /// 2026-11-14: "builtin" became "built in" and "buiktin" wasn't corrected; the dictionary
    /// has "built-in". "abd" wasn't corrected to "and" (the dictionary has the acronym "ABD").
    @Test func compoundsKeepTheirHyphenAndAcronymsDontBlockCorrections() {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for item in [
            CorrectionCase("builtin", ["a"], "built-in"), CorrectionCase("builtin", [], "Built-in"), CorrectionCase(
                "buiktin",
                ["a"],
                "built-in"
            ),
            CorrectionCase("abd", ["salt"], "and"), CorrectionCase("abd", ["you"], "and"),
        ] as [CorrectionCase] {
            let (typed, context, expected) = (item.typed, item.context, item.expected)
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
    @Test func aRareWordOneSlipFromACommonOneIsCorrected() {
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
    @Test func typosWithNothingElseNearAreCorrected() {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return }
        for item in [
            CorrectionCase("uo", ["pick"], "up"), CorrectionCase("uo", ["it"], "up"),
            CorrectionCase("mispellings", ["the"], "misspellings"), CorrectionCase(
                "mispellings",
                ["no"],
                "misspellings"
            ),
            CorrectionCase("mispellibgs", ["the"], "misspellings"), CorrectionCase("mispellibgs", [], "Misspellings"),
            CorrectionCase("autocorrectjbg", ["is"], "autocorrecting"), CorrectionCase(
                "autocorrectjbg",
                [],
                "Autocorrecting"
            ),
        ] as [CorrectionCase] {
            let (typed, context, expected) = (item.typed, item.context, item.expected)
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
    @Test func missingApostrophesGoIn() {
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
        #expect(Autocorrection.correction(
            for: "cant",
            lexicons: [lexicon],
            isUserWord: { $0 == "cant" },
            atSentenceStart: false
        ) == nil)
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

extension ReportedCornerCaseTests {
    private static func realCorrection(
        _ typed: String, after context: [String], strength: CorrectionStrength = .balanced
    ) -> String?? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let model = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return .none }
        return .some(Autocorrection.correction(
            for: typed, lexicons: [lexicon], strength: strength, atSentenceStart: context.isEmpty,
            contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
            pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first }
        ))
    }

    /// User report 2026-11-22: "Tuesdsy" wasn't corrected. Words the dictionary has only with a
    /// capital (days, months, places) are corrected to, capital kept, also when the typo was
    /// typed with a capital mid-sentence (it's no unknown name if it's one slip from one).
    @Test func typosOfCapitalisedWordsAreCorrected() {
        for (typed, context, expected) in [
            ("Tuesdsy", ["see", "you", "on"], "Tuesday"), ("tuesdsy", ["see", "you", "on"], "Tuesday"),
            ("Tuesdsy", [], "Tuesday"), ("Wednesdya", ["on"], "Wednesday"), ("Febuary", ["in"], "February"),
            ("Amercia", ["in"], "America"),
        ] {
            guard let out = Self.realCorrection(typed, after: context) else { return }
            #expect(out == expected, "\(typed) after \(context): \(out ?? "nil")")
        }
        // A capitalised word nothing capitalised is near stays: probably a name.
        for (typed, context) in [("Teh", ["we", "said"]), ("Kaitlynn", ["with"])] {
            guard let out = Self.realCorrection(typed, after: context) else { return }
            #expect(out == nil, "\(typed): \(out ?? "nil")")
        }
    }

    /// User report 2026-11-22: "ir" wasn't corrected to "it" (the dictionary has "IR" and a rare
    /// "ir"). A rare two-letter word one slip from a very common one is corrected when the
    /// sentence clearly wants the common one; two-letter words that fit stay.
    @Test func aRareTwoLetterWordNextToACommonOneIsCorrected() {
        for (context, expected) in [(["i", "think"], "it"), (["what", "is"], "it"), (["make"], "it")] {
            guard let out = Self.realCorrection("ir", after: context) else { return }
            #expect(out == expected, "ir after \(context): \(out ?? "nil")")
        }
        for (typed, context) in [
            ("id", ["your"]), ("ok", ["is", "it"]), ("ya", ["see"]), ("ad", ["an"]), ("ox", ["an"]),
            ("um", ["well"]), ("uh", ["and"]), ("oh", ["and"]), ("ex", ["my"]), ("pi", ["of"]),
        ] {
            guard let out = Self.realCorrection(typed, after: context) else { return }
            #expect(out == nil, "\(typed) after \(context) became \(out ?? "nil")")
        }
    }
}

extension ReportedCornerCaseTests {
    /// User, 2026-11-23: "TuEsdsy" wasn't corrected; fix the spelling whatever the capitals and
    /// keep the capitals as typed ("TuEsday"). Words that are only capitalised mid-sentence stay
    /// protected as names; all-capital words up to 4 letters stay (acronyms).
    @Test func spellingIsFixedWhateverTheCapitalsAndTheCapitalsAreKept() {
        for (typed, context, expected) in [
            ("TuEsdsy", ["see", "you", "on"], "TuEsday"), ("BeCuase", ["it", "is"], "BeCause"),
            ("DEFINATELY", ["it", "is"], "DEFINITELY"), ("BECUASE", ["no"], "BECAUSE"),
            ("dEFINATELY", ["it", "is"], "dEFINITELY"),
        ] {
            guard let out = Self.realCorrection(typed, after: context) else { return }
            #expect(out == expected, "\(typed) after \(context): \(out ?? "nil")")
        }
        for (typed, context) in [("TEH", ["we", "said"]), ("Teh", ["we", "said"]), ("Kaitlynn", ["with"])] {
            guard let out = Self.realCorrection(typed, after: context) else { return }
            #expect(out == nil, "\(typed): \(out ?? "nil")")
        }
    }

    @Test func capitalsAreCopiedThroughTheEdit() {
        #expect(Autocorrection.casedLike("TuEsdsy", "tuesday") == "TuEsday")
        #expect(Autocorrection.casedLike("DEFINATELY", "definitely") == "DEFINITELY")
        #expect(Autocorrection.casedLike("tuesdsy", "Tuesday") == "Tuesday", "the dictionary's capital stays")
        #expect(Autocorrection.casedLike("Helo", "hello") == "Hello")
        #expect(Autocorrection.casedLike("HELO", "hello") == "HELLO", "an added letter takes its neighbour's case")
        #expect(Autocorrection.casedLike("dont", "don't") == "don't")
        #expect(Autocorrection.casedLike("DONT", "don't") == "DON'T")
    }
}

extension ReportedCornerCaseTests {
    /// 2026-11-25 (Claude app, Balanced): "tofay" became "to fay", a typo of "normal" became
    /// "not mal", and "proxess" stayed. Each word of a split got its own learned-use bonus, so
    /// a much-used "to" or "not" carried the split past "today" and "normal"; now a reading gets
    /// the bonus of its least-used word. Checked as the keyboard runs: the n-gram table alone and
    /// blended with the bundled neural model, with and without much-used short words. On a device
    /// the keyboard's own tables are used.
    @Test func aSplitIntoAMuchUsedWordDoesntBeatTheSlip() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        let base = FileManager.default.fileExists(atPath: source.path) ? source : (ContextModelTests.appex ?? source)
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        var models: [(String, any ContextModel)] = [("n-gram", ngram)]
        if let appex = ContextModelTests.appex, ContextModelTests.bundled != nil,
           let neural = NeuralContextModel(
               compiledModelURL: appex.appending(path: "CursiveContext.mlmodelc"),
               vocabularyURL: appex.appending(path: "CursiveContext-vocab.txt")
           ) {
            models.append(("blended", BlendedContextModel(
                ngram: ngram, neural: neural, weight: KeyboardViewController.neuralContextWeight
            )))
        }
        let cases: [(typed: String, expected: String)] = [
            ("tofay ", "today "), ("see you tofay ", "see you today "),
            ("What are you doing tofay? ", "What are you doing today? "),
            ("Tofay is fine. ", "Today is fine. "), ("this is notmal ", "this is normal "),
            ("that’s not notmal ", "that’s not normal "),
            ("Maybe this should be made as a proxess flow ", "Maybe this should be made as a process flow "),
        ]
        for (name, model) in models {
            for heavyUse in [false, true] {
                for item in cases {
                    var settings = KeyboardHarness.testSettings
                    settings.autocorrectEnabled = true
                    let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
                    keyboard.controller.decoderEngine = SwipeDecoderEngine(
                        encoder: encoder, lexicon: lexicon, contextModel: model
                    )
                    if heavyUse {
                        for word in ["to", "not", "a", "the", "as", "is", "this"] {
                            keyboard.learned.record(word, weight: 300)
                        }
                    }
                    keyboard.type(item.typed)
                    #expect(keyboard.text == item.expected, "\(name), much-used \(heavyUse): \(keyboard.text)")
                }
            }
        }
    }
}

extension ReportedCornerCaseTests {
    /// 2026-11-25, after the split fix: "notmal" still stayed as typed on the phone. The
    /// keyboard's own data (copied off the phone with the user's permission) had learned "mal"
    /// (3 uses) and the pair "not mal" (3) from the earlier wrong "not mal" corrections, with
    /// "not" used 142 times. Reproduced here with those counts.
    @Test func aSplitTheKeyboardMadeAndLearnedDoesntBlockTheCorrection() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: source.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: source.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.learnPhrases = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        keyboard.learned.record("not", weight: 142)
        keyboard.learned.record("normal", weight: 8)
        keyboard.learned.record("mal", weight: 3)
        for _ in 0 ..< 3 {
            keyboard.controller.learnedPhrases.record("mal", after: "not")
        }
        keyboard.controller.learnedPhrases.record("normal", after: "not")
        keyboard.controller.updatePersonalization()
        keyboard.controller.decoderEngine?.flush()
        keyboard.type("this is notmal ")
        #expect(keyboard.text == "this is normal ")
    }
}

extension ReportedCornerCaseTests {
    /// 2026-11-25: "proxess" wasn't corrected while "process" had been turned down automatically
    /// (deleted after swipes, score 2: the automatic "suggest less"). Such a word is now only
    /// less likely as a correction; one the user demoted on purpose is still never one.
    @Test func aWordTurnedDownAutomaticallyIsStillACorrection() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: source.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: source.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        func typed(_ text: String, demote: (LearnedWords) -> Void) throws -> String {
            var settings = KeyboardHarness.testSettings
            settings.autocorrectEnabled = true
            let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
            keyboard.controller.decoderEngine = SwipeDecoderEngine(
                encoder: encoder, lexicon: lexicon, contextModel: ngram
            )
            demote(keyboard.learned)
            keyboard.type(text)
            return keyboard.text
        }
        #expect(try typed("made as a proxess ") { $0.reject("process", weight: 2) } == "made as a process ")
        #expect(try typed("made as a proxess ") { $0.demote("process") } != "made as a process ")
    }
}
