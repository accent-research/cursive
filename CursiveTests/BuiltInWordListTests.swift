@testable import CursiveKeyboardKit
import Foundation
import Testing

/// The app's searchable list of the built-in dictionary (user, 2026-11-14).
struct BuiltInWordListTests {
    @Test func alphabeticalIgnoringCaseAndPunctuation() {
        let list = BuiltInWordList(spellings: ["the", "Built-in", "Apple", "builder", "abd", "ABD"])
        #expect(list.words == ["ABD", "abd", "Apple", "builder", "Built-in", "the"])
    }

    @Test func searchFoldsCaseAccentsAndPunctuationAndPutsPrefixesFirst() {
        let list = BuiltInWordList(spellings: ["rebuilt", "built-in", "built", "don't", "café", "cafeteria"])
        #expect(list.matches("builtin") == ["built-in"])
        #expect(list.matches("Built") == ["built", "built-in", "rebuilt"])
        #expect(list.matches("dont") == ["don't"])
        #expect(list.matches("cafe") == ["café", "cafeteria"])
        #expect(list.matches("") == list.words)
        #expect(list.matches("-").count == list.words.count)
        #expect(list.matches("zzz").isEmpty)
    }

    @Test func theShippedDictionary() {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon/en-US.lexicon")
        guard let lexicon = Lexicon(contentsOf: url) else { return } // the dictionary is fetched by a script
        let list = BuiltInWordList(lexicon: lexicon)
        #expect(list.words.count == lexicon.entryCount)
        #expect(list.matches("builtin").first == "built-in")
        #expect(list.matches("seamless").first == "seamless")
    }
}
