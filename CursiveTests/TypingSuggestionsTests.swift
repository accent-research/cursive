@testable import CursiveKeyboardKit
import Foundation
import Testing

struct TypingSuggestionsTests {
    private func lexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "hello", count: 1000), .init(spelling: "help", count: 900),
            .init(spelling: "held", count: 50), .init(spelling: "space", count: 1000),
            .init(spelling: "spice", count: 20), .init(spelling: "don't", count: 800),
            .init(spelling: "Paris", count: 500), .init(spelling: "the", count: 5000),
        ])
        return try #require(Lexicon(data: data))
    }

    @Test func completesThePrefixWithTheCommonestWords() throws {
        let lexicon = try lexicon()
        #expect(TypingSuggestions.suggestions(for: "hel", lexicons: [lexicon]) == ["hello", "help"])
    }

    @Test func correctsTyposIncludingNeighbouringKeySlips() throws {
        let lexicon = try lexicon()
        #expect(TypingSuggestions.suggestions(for: "spaxr", lexicons: [lexicon]).first == "space")
        #expect(TypingSuggestions.suggestions(for: "teh", lexicons: [lexicon]).first == "the")
        #expect(TypingSuggestions.suggestions(for: "dont", lexicons: [lexicon]).first == "don't")
    }

    @Test func keepsTheTypedCapitalisationAndNeverOffersTheTypedWord() throws {
        let lexicon = try lexicon()
        #expect(TypingSuggestions.suggestions(for: "Hel", lexicons: [lexicon]) == ["Hello", "Help"])
        #expect(TypingSuggestions.suggestions(for: "HEL", lexicons: [lexicon]).first == "HELLO")
        #expect(!TypingSuggestions.suggestions(for: "hello", lexicons: [lexicon]).contains("hello"))
        #expect(TypingSuggestions.suggestions(for: "", lexicons: [lexicon]).isEmpty)
    }

    @Test func searchesLearnedWordsToo() throws {
        let learned = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "rizz", count: 1)], fixedFrequency: 120
        )))
        let main = try lexicon()
        #expect(TypingSuggestions.suggestions(for: "riz", lexicons: [main, learned]).contains("rizz"))
    }

    @Test func isFastOnTheRealDictionary() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        let start = Date()
        for typed in ["t", "th", "inf", "informat", "spaxr", "becuase", "definately"] {
            _ = TypingSuggestions.suggestions(for: typed, lexicons: [lexicon])
        }
        #expect(Date().timeIntervalSince(start) < 0.5)
        #expect(TypingSuggestions.suggestions(for: "becuase", lexicons: [lexicon]).first == "because")
        #expect(TypingSuggestions.suggestions(for: "spaxr", lexicons: [lexicon]).contains("space"))
        // One slip beats an extra letter ("cart") or two slips ("carry"), though both are commoner.
        #expect(TypingSuggestions.suggestions(for: "cadrt", lexicons: [lexicon]).first == "cadet")
    }

    @Test func sloppyPrefixCompletionsFindWordFamilies() throws {
        let data = try LexiconBuilder.build([
            .init(spelling: "microcontroller", count: 500),
            .init(spelling: "microcontrollers", count: 300),
            .init(spelling: "document", count: 1000),
            .init(spelling: "documents", count: 950),
            .init(spelling: "documentation", count: 700),
            .init(spelling: "documented", count: 600),
            .init(spelling: "hello", count: 1000),
        ])
        let lexicon = try #require(Lexicon(data: data))
        let user = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "longpress", count: 1)], fixedFrequency: 120
        )))
        // Neighbour slip ("i" → "o").
        #expect(TypingSuggestions.suggestions(for: "microcontri", lexicons: [lexicon], limit: 4)
            .contains("microcontroller"))
        #expect(TypingSuggestions.suggestions(for: "microcontri", lexicons: [lexicon], limit: 4)
            .contains("microcontrollers"))
        // Non-neighbour substitution ("b" → "m").
        let docube = TypingSuggestions.suggestions(for: "docube", lexicons: [lexicon], limit: 4)
        #expect(docube.contains("document"))
        #expect(docube.contains("documents"))
        #expect(docube.contains("documentation"))
        // Swap, missing letter, extra letter, and 2 neighbour slips (prefix length >= 6).
        #expect(TypingSuggestions.suggestions(for: "docuem", lexicons: [lexicon], limit: 4).contains("document"))
        #expect(TypingSuggestions.suggestions(for: "docment", lexicons: [lexicon], limit: 4).contains("document"))
        #expect(TypingSuggestions.suggestions(for: "doccume", lexicons: [lexicon], limit: 4).contains("document"))
        #expect(TypingSuggestions.suggestions(for: "microcpntri", lexicons: [lexicon], limit: 4)
            .contains("microcontroller"))
        // User-added word sloppy prefix.
        #expect(TypingSuggestions.suggestions(for: "lomgpr", lexicons: [lexicon, user], limit: 4)
            .contains("longpress"))
        // Short prefixes (< 4 letters) do not trigger sloppy prefix completions.
        #expect(!TypingSuggestions.suggestions(for: "dop", lexicons: [lexicon], limit: 4).contains("document"))
    }

    @Test func sloppyPrefixCompletionsWorkOnTheRealDictionaryAndContext() {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")) else { return }
        let micro = TypingSuggestions.suggestions(for: "microcontri", lexicons: [lexicon], limit: 4)
        #expect(micro.contains("microcontroller"))
        #expect(micro.contains("microcontrollers"))
        let docube = TypingSuggestions.suggestions(for: "docube", lexicons: [lexicon], limit: 4)
        #expect(docube.contains("document"))
        #expect(docube.contains("documents"))
        #expect(docube.contains("documentation"))
        // Lowercase proper nouns surface capitalized suggestions while typing.
        #expect(TypingSuggestions.suggestions(for: "hampshire", lexicons: [lexicon], limit: 4).contains("Hampshire"))
        #expect(TypingSuggestions.suggestions(for: "paris", lexicons: [lexicon], limit: 4).contains("Paris"))
        // Latency stays comfortably bounded with sloppy prefix search active.
        let start = Date()
        for typed in [
            "t", "th", "inf", "informat", "spaxr", "becuase", "definately", "microcontri", "docube", "cadrt",
        ] {
            _ = TypingSuggestions.suggestions(for: typed, lexicons: [lexicon])
        }
        #expect(Date().timeIntervalSince(start) < 0.3)
        // Contextual ranking keeps sloppy prefixes and preserves exact typo fixes.
        if let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon) {
            let scorer: ([String]) -> [Float]? = { ngram.logProbabilities(of: $0, after: ["the"]) }
            let ctxMicro = TypingSuggestions.suggestions(
                for: "microcontri", lexicons: [lexicon], limit: 4, contextScores: scorer
            )
            #expect(ctxMicro.contains("microcontroller"))
            let ctxDoc = TypingSuggestions.suggestions(
                for: "docube", lexicons: [lexicon], limit: 4, contextScores: scorer
            )
            #expect(ctxDoc.contains("document"))
            #expect(ctxDoc.contains("documents"))
            #expect(ctxDoc.contains("documentation"))
            #expect(TypingSuggestions.suggestions(for: "cadrt", lexicons: [lexicon], contextScores: scorer)
                .first == "cadet")
        }
    }
}
