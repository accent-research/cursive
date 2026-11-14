@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Format detection and parsing for the word lists people import (see
/// `docs/dictionaries.md`). The samples are hand-written in each format, not copied data.
struct WordListFileTests {
    private func words(_ file: WordListFile) -> [String] {
        file.entries.map(\.word)
    }

    @Test func plainListOnePerLineOrPasted() {
        let file = WordListFile(text: "# my words\nrizz\r\nyeet\n\n  smol  \nbrb, ngl lowkey\n")
        #expect(file.format == .plainList)
        #expect(words(file) == ["rizz", "yeet", "smol", "brb", "ngl", "lowkey"])
        #expect(!file.hasWeights)
    }

    @Test func frequencyListWithSpaces() {
        // word count, most frequent first (OpenSubtitles-style lists).
        let file = WordListFile(text: "de 31458734\nque 26958420\ncaña 1200\n")
        #expect(file.format == .frequencyList)
        #expect(words(file) == ["de", "que", "caña"])
        #expect(file.entries.map(\.weight) == [31_458_734, 26_958_420, 1200])
    }

    @Test func frequencyListWithHeaderAndCommas() {
        let file = WordListFile(text: "word,count\nthe,23135851162\nof,13151942776\nrizz,12\n")
        #expect(file.format == .frequencyList)
        #expect(words(file) == ["the", "of", "rizz"])
        #expect(file.entries.last?.weight == 12)
    }

    @Test func tabSeparatedWithRankColumn() {
        // rank<TAB>word<TAB>count (Leipzig Corpora "words" files).
        let file = WordListFile(text: "1\tder\t1200000\n2\tdie\t1100000\n3\tStraße\t5000\n")
        #expect(file.format == .frequencyList)
        #expect(words(file) == ["der", "die", "Straße"])
        #expect(file.entries.map(\.weight) == [1_200_000, 1_100_000, 5000])
    }

    @Test func rankOnlyListMakesRankOneTheHeaviest() {
        let file = WordListFile(text: "the\t1\nof\t2\nand\t3\n")
        #expect(file.format == .frequencyList)
        let weights = file.entries.compactMap(\.weight)
        #expect(weights.count == 3)
        #expect(weights[0] > weights[1] && weights[1] > weights[2])
    }

    @Test func zipfValues() {
        let file = WordListFile(text: "the 7.73\nyeet 3.12\n")
        #expect(file.format == .frequencyList)
        #expect(file.entries.map(\.weight) == [7.73, 3.12])
    }

    @Test func aospCombined() {
        let text = """
        dictionary=main:en_us,locale=en_US,description=English (US),date=1414726273,version=54
         word=the,f=222,flags=,originalFreq=222
         word=rizz,f=120
          shortcut=rizzler,f=whitelist
          bigram=up,f=100
         word=e.g.,f=150,not_a_word=true
         word=New York,f=180
         word=don't,f=200,possibly_offensive=false
         word=darn,f=90,flags=,originalFreq=90,possibly_offensive=true
         word=yeet,f=whitelist
        """
        let file = WordListFile(text: text)
        #expect(file.format == .aosp)
        #expect(words(file) == ["the", "rizz", "don't", "yeet"])
        #expect(file.entries.map(\.weight) == [222, 120, 200, 255])
        #expect(file.skipped == 4)
    }

    @Test func hunspellDicWithFlagsAndMorphology() {
        let text = "5\nhello/MS\nworld\nstraße/N\tpo:noun\nback\\/slash/A\nnaïve\n"
        let file = WordListFile(text: text)
        #expect(file.format == .hunspell)
        #expect(words(file) == ["hello", "world", "straße", "back/slash", "naïve"])
    }

    @Test func hunspellInLatin1() throws {
        let data = try #require("2\ncafé/S\nniño\n".data(using: .isoLatin1))
        #expect(String(data: data, encoding: .utf8) == nil)
        let file = WordListFile(data: data)
        #expect(file.format == .hunspell)
        #expect(words(file) == ["café", "niño"])
    }

    @Test func gboardExport() {
        let text = "# Gboard Dictionary version:1\nomw\ton my way\ten-US\n\tCursive\ten-US\nty\tthanks\t\n"
        let file = WordListFile(text: text)
        #expect(file.format == .gboard)
        #expect(words(file) == ["Cursive", "thanks"])
        #expect(file.skipped == 1)
    }

    @Test func jsonLinesFromWiktionary() {
        let text = """
        {"word": "rizz", "lang": "English", "pos": "noun", "senses": [{"glosses": ["charm"]}]}
        {"word": "rizz", "lang": "English", "pos": "verb"}
        {"word": "rizz up", "lang": "English", "pos": "verb"}
        """
        let file = WordListFile(text: text)
        #expect(file.format == .jsonLines)
        #expect(words(file) == ["rizz", "rizz"])
        #expect(PersonalDictionary().importPlan(for: file).newWords == ["rizz"])
    }

    @Test func byteOrderMarksAndUTF16() throws {
        let utf8 = Data([0xEF, 0xBB, 0xBF]) + Data("yeet\nrizz\n".utf8)
        #expect(words(WordListFile(data: utf8)) == ["yeet", "rizz"])
        let utf16 = try #require("smol\nbrb\n".data(using: .utf16))
        #expect(words(WordListFile(data: utf16)) == ["smol", "brb"])
    }

    @Test func hunspellSkipsIndentedComments() {
        // German dictionaries have tab-indented notes after the count; French flags hold
        // apostrophes and hyphens.
        let text = "3\n\tthis is a comment about Björn\nHaus/EPT\nMarcelin/L'D'Q'\n1er/--\n"
        let file = WordListFile(text: text)
        #expect(file.format == .hunspell)
        #expect(words(file) == ["Haus", "Marcelin", "1er"])
        #expect(PersonalDictionary().importPlan(for: file).newWords == ["Haus", "Marcelin"])
    }

    @Test func gboardVersion2() {
        let text = "# Gboard Dictionary version:2\n# Gboard Dictionary format:shortcut\tword\tlanguage_tag\tpos_tag\n"
            + "\thonkers\t\t\niirc\tif I remember correctly\ten\t\n"
        let file = WordListFile(text: text)
        #expect(file.format == .gboard)
        #expect(words(file) == ["honkers"])
    }

    @Test func splitContractionsAreNotWords() {
        // Subtitle frequency lists split "it's" into "it" and "'s".
        let file = WordListFile(text: "you 28787591\ni 27086011\n's 14291013\n- 1000\nmeme 5000\n")
        let plan = PersonalDictionary().importPlan(for: file)
        // Nor is a lowercase "i": it would beat "I" (2026-11-14).
        #expect(plan.newWords == ["you", "meme"])
        #expect(plan.unusable == 3)
    }

    @Test func classicMacLineEndings() {
        #expect(words(WordListFile(text: "aardvark\rabacus\rabbey\r")) == ["aardvark", "abacus", "abbey"])
    }

    @Test func macTextReplacements() {
        let text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <array>
            <dict><key>phrase</key><string>Cursive</string><key>shortcut</key><string>cur</string></dict>
            <dict><key>phrase</key><string>on my way!</string><key>shortcut</key><string>omw</string></dict>
        </array>
        </plist>
        """
        let file = WordListFile(text: text)
        #expect(file.format == .textReplacements)
        #expect(words(file) == ["Cursive"])
        #expect(file.skipped == 1)
    }

    @Test func emptyFile() {
        let file = WordListFile(text: "")
        #expect(file.entries.isEmpty)
    }
}
