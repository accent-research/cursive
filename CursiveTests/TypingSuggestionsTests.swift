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

    @Test func isFastOnTheRealDictionary() throws {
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
}
