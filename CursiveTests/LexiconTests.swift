@testable import CursiveKeyboardKit
import Foundation
import Testing

struct LexiconTests {
    private func makeLexicon(_ words: [(String, Double)]) throws -> Lexicon {
        let data = try LexiconBuilder.build(words.map { LexiconBuilder.Word(spelling: $0.0, count: $0.1) })
        return try #require(Lexicon(data: data))
    }

    @Test func keysFoldToSwipeableLetters() {
        #expect(LexiconFormat.key(for: "don't") == LexiconFormat.key(for: "dont"))
        #expect(LexiconFormat.key(for: "Café") == LexiconFormat.key(for: "cafe"))
        #expect(LexiconFormat.key(for: "e-mail") == LexiconFormat.key(for: "email"))
        #expect(LexiconFormat.key(for: "Straße") == LexiconFormat.key(for: "strasse"))
        #expect(LexiconFormat.key(for: "abc") == [0, 1, 2])
        #expect(LexiconFormat.key(for: "R2D2") == nil)
        #expect(LexiconFormat.key(for: "two words") == nil)
        #expect(LexiconFormat.key(for: "'") == nil)
    }

    @Test func frequenciesAreLogScaledFromOneTo255() {
        let frequencies = LexiconFormat.frequencies(for: [1, 10, 100, 1000])
        #expect(frequencies == [1, 86, 170, 255])
        #expect(LexiconFormat.frequencies(for: [5, 5]) == [255, 255])
    }

    @Test func spellingsShareAKeyMostFrequentFirst() throws {
        let lexicon = try makeLexicon([
            ("its", 600), ("it's", 480), ("is", 2000), ("don't", 300), ("Polish", 70), ("polish", 15),
        ])
        #expect(lexicon.lookup("its").map(\.spelling) == ["its", "it's"])
        #expect(lexicon.lookup("dont").map(\.spelling) == ["don't"])
        #expect(lexicon.lookup("POLISH").map(\.spelling) == ["Polish", "polish"])
        #expect(lexicon.lookup("it").isEmpty)
        #expect(lexicon.lookup("isnt").isEmpty)
        #expect(lexicon.lookup("is").first?.frequency == 255)
    }

    /// Hyphenated words (2026-11-11) are swiped without the hyphen and come out with it; a
    /// more common joined-up spelling ranks first (the dictionary build keeps only
    /// hyphenated forms more common than it).
    @Test func hyphenatedWordsAreSwipedWithoutTheHyphen() throws {
        let lexicon = try makeLexicon([("built-in", 500), ("co-op", 300), ("coop", 100), ("t-shirt", 400)])
        #expect(lexicon.lookup("builtin").map(\.spelling) == ["built-in"])
        #expect(lexicon.lookup("tshirt").map(\.spelling) == ["t-shirt"])
        #expect(lexicon.lookup("coop").map(\.spelling) == ["co-op", "coop"])
    }

    /// The real dictionary: common hyphenated words are in, and a joined-up spelling that's
    /// more common keeps winning its swipe (user, 2026-11-11).
    @Test func realDictionaryHasHyphenatedWordsButJoinedOnesWin() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        for (key, spelling) in [("builtin", "built-in"), ("tshirt", "t-shirt"), ("selfesteem", "self-esteem")] {
            #expect(lexicon.lookup(key).first?.spelling == spelling, "\(key)")
        }
        for joined in ["email", "online", "setup", "makeup", "startup"] {
            #expect(lexicon.lookup(joined).map(\.spelling) == [joined], "\(joined)")
        }
    }

    /// Abbreviations with periods (2026-11-12): first for their own swipe, but never over an
    /// everyday word with the same letters.
    @Test func realDictionaryHasAbbreviationsWithPeriods() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        for (key, spelling) in [
            ("mr", "Mr."),
            ("eg", "e.g."),
            ("ie", "i.e."),
            ("etc", "etc."),
            ("vs", "vs."),
            ("pm", "P.M."),
        ] {
            #expect(lexicon.lookup(key).first?.spelling == spelling, "\(key)")
        }
        // The user wants P.M. only: the other spellings left the dictionary.
        #expect(lexicon.lookup("pm").map(\.spelling) == ["P.M."])
        for (key, word, abbreviation) in [("am", "am", "A.M."), ("us", "us", "U.S."), ("sat", "sat", "Sat.")] {
            let spellings = lexicon.lookup(key).map(\.spelling)
            #expect(spellings.first == word, "\(key)")
            #expect(spellings.contains(abbreviation), "\(key)")
        }
    }

    @Test func realDictionaryHasDataDrivenWebSlangAndNoTitleCaseFunctionCollisions() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return }
        for slang in [
            "omg", "wtf", "tbh", "smh", "idk", "lmao", "irl", "fomo", "gifs", "dms",
            "obd", "pid", "bmp", "json", "png",
            "rizz", "delulu", "bussin", "doomscroll", "situationship", "bruh", "lmk", "omw", "agentic",
        ] {
            let entries = lexicon.lookup(slang)
            #expect(entries.contains { $0.spelling == slang }, "\(slang) should be present lowercase")
        }
        for typo in ["teh", "adn", "hte", "tge", "thr"] {
            let entries = lexicon.lookup(typo)
            #expect(!entries.contains { $0.spelling == typo }, "\(typo) should not be admitted")
        }
        for (lower, title) in [
            ("it", "It"), ("in", "In"), ("he", "He"), ("as", "As"),
            ("no", "No"), ("at", "At"), ("is", "Is"),
        ] {
            let spellings = lexicon.lookup(lower).map(\.spelling)
            #expect(spellings.contains(lower), "\(lower) should be present")
            #expect(!spellings.contains(title), "\(title) should be folded into \(lower)")
        }
        #expect(lexicon.lookup("it").contains { $0.spelling == "IT" }, "ALL-CAPS IT stays present")
    }

    @Test func nodesAreBreadthFirstWithSortedChildren() throws {
        let lexicon = try makeLexicon([("ab", 1), ("ac", 1), ("b", 1)])
        let rootChildren = lexicon.children(of: Lexicon.root)
        #expect(rootChildren.map { lexicon.letter(of: $0) } == [0, 1])
        let nodeA = try #require(lexicon.child(of: Lexicon.root, letter: 0))
        #expect(lexicon.children(of: nodeA).map { lexicon.letter(of: $0) } == [1, 2])
        #expect(lexicon.nodeCount == 5)
    }

    @Test func bestFrequencyCoversTheSubtree() throws {
        let lexicon = try makeLexicon([("cat", 10), ("cats", 1000), ("dog", 1)])
        let nodeC = try #require(lexicon.child(of: Lexicon.root, letter: 2))
        #expect(lexicon.bestFrequency(below: nodeC) == 255)
        #expect(lexicon.bestFrequency(below: Lexicon.root) == 255)
    }

    @Test func memoryMappedFileLoads() throws {
        let data = try LexiconBuilder.build([.init(spelling: "hello", count: 5)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID()).lexicon")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let lexicon = try #require(Lexicon(contentsOf: url))
        #expect(lexicon.lookup("hello").map(\.spelling) == ["hello"])
    }

    @Test func rejectsGarbage() {
        #expect(Lexicon(data: Data("not a lexicon at all, just some bytes".utf8)) == nil)
        #expect(Lexicon(data: Data()) == nil)
        #expect(Lexicon(contentsOf: URL(fileURLWithPath: "/nonexistent.lexicon")) == nil)
        #expect(throws: LexiconBuilder.BuildError.empty) { try LexiconBuilder.build([]) }
    }

    // MARK: - Beam search

    /// Emissions that clearly spell `labels` (letters a–z, "_" for blank), one per step.
    private func emissions(_ labels: String, confidence: Float = 0.9) -> [Float] {
        let classes = 27
        var logProbs: [Float] = []
        let other = log((1 - confidence) / Float(classes - 1))
        for label in labels {
            var row = [Float](repeating: other, count: classes)
            let index = label == "_" ? 26 : Int((label.asciiValue ?? 97) - 97)
            row[index] = log(confidence)
            logProbs += row
        }
        return logProbs
    }

    private func search(_ labels: String, in lexicon: Lexicon, strict: Bool = false) -> [String] {
        var parameters = CTCBeamSearch.Parameters.encoderOnly
        if strict {
            parameters.doubleLetterPenalty = nil
        }
        let search = CTCBeamSearch(lexicon: lexicon, parameters: parameters)
        return search.search(
            EncoderOutput(logProbs: emissions(labels), steps: labels.count, classes: 27),
            letterClass: Array(0 ..< 26), blankClass: 26, limit: 5
        ).map(\.spelling)
    }

    @Test func beamSearchFindsTheSpelledWord() throws {
        let lexicon = try makeLexicon([("cat", 100), ("car", 100), ("cart", 50), ("dog", 100)])
        #expect(search("cca_aat", in: lexicon).first == "cat")
        #expect(search("c_a_r_t", in: lexicon).first == "cart")
    }

    /// A live preview gives way to the finished swipe (item 19): a cancelled search stops at
    /// the next time step with nothing.
    @Test func aCancelledSearchStopsWithNothing() throws {
        let lexicon = try makeLexicon([("cat", 100), ("car", 100)])
        let search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)
        var checks = 0
        let found = search.search(
            EncoderOutput(logProbs: emissions("cca_aat"), steps: 7, classes: 27), letterClass: Array(0 ..< 26),
            blankClass: 26,
            limit: 5, isCancelled: {
                checks += 1
                return checks > 3
            }
        )
        #expect(found.isEmpty)
        #expect(checks == 4, "stopped at the fourth step")
        #expect(search.search(
            EncoderOutput(logProbs: emissions("cca_aat"), steps: 7, classes: 27), letterClass: Array(0 ..< 26),
            blankClass: 26,
            limit: 5, isCancelled: { false }
        ).first?.spelling == "cat")
    }

    @Test func strictCTCNeedsABlankBetweenDoubleLetters() throws {
        let lexicon = try makeLexicon([("hello", 100), ("helo", 100)])
        #expect(search("hel_lo", in: lexicon, strict: true).first == "hello")
        #expect(search("hello", in: lexicon, strict: true).first == "helo")
    }

    @Test func oneEmissionCanStandForADoubleLetter() throws {
        // A common word spreads the log-scaled frequencies the way a real lexicon does.
        let lexicon = try makeLexicon([("hello", 100_000), ("helo", 100), ("the", 1_000_000)])
        // The encoder emits each key once, even for "ll".
        #expect(search("h_e_l_o", in: lexicon, strict: true).first == "helo")
        #expect(search("h_e_l_o", in: lexicon).first == "hello")
        #expect(search("h_e_l_o", in: lexicon).contains("helo"))
    }

    @Test func aDoubleLetterFromOneEmissionEarnsNoLengthBonus() throws {
        // Equally common: the single letter the swipe shows wins. Before 2026-11-12 the extra
        // letter earned the per-letter length bonus, so "latter" beat "later", "soon" beat "son".
        let lexicon = try makeLexicon([("later", 1000), ("latter", 1000), ("the", 1_000_000)])
        #expect(search("l_a_t_e_r", in: lexicon).first == "later")
        #expect(search("l_a_t_e_r", in: lexicon).contains("latter"))
    }

    @Test func lowercaseBeatsACapitalisedNameOnTheSameKey() throws {
        // A common word spreads the log-scaled frequencies the way a real lexicon does.
        let lexicon = try makeLexicon([("Hill", 120), ("hill", 100), ("Bob", 100), ("the", 1_000_000)])
        #expect(search("h_i_l", in: lexicon).prefix(2) == ["hill", "Hill"])
        #expect(search("b_o_b", in: lexicon).first == "Bob")
    }

    @Test func allSpellingsOfAKeyAreCandidates() throws {
        let lexicon = try makeLexicon([("its", 600), ("it's", 480)])
        #expect(search("i_t_s", in: lexicon) == ["its", "it's"])
    }

    @Test func noCandidatesForEmptyInput() throws {
        let lexicon = try makeLexicon([("a", 1)])
        let search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)
        let candidates = search.search(
            EncoderOutput(logProbs: [], steps: 0, classes: 27), letterClass: Array(0 ..< 26), blankClass: 26, limit: 5
        )
        #expect(candidates.isEmpty)
    }

    // MARK: - Context

    @Test func contextIsTheCurrentSentence() {
        #expect(SwipeContext.words(before: "Hello there. I don’t") == ["I", "don't"])
        #expect(SwipeContext.words(before: "Done!\n") == [])
        #expect(SwipeContext.words(before: "") == [])
        #expect(SwipeContext.words(before: "a, b; c -- d") == ["a", "b", "c", "d"])
        let long = (1 ... 20).map { "w\($0)" }.joined(separator: " ")
        #expect(SwipeContext.words(before: long).count == 16)
        #expect(SwipeContext.words(before: long).last == "w20")
    }
}
