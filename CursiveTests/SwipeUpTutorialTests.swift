@testable import Cursive
@testable import CursiveKeyboardKit
import CoreGraphics
import Foundation
import Testing

struct SwipeUpTutorialTests {
    @Test func wordModeEvaluatesCapitalizedAndMissedSwipes() {
        #expect(SwipeUpTutorial.evaluate(old: "", new: "Cursive", mode: .word) == .capitalizedWord("Cursive"))
        #expect(
            SwipeUpTutorial.evaluate(old: "Cursive", new: "Cursive Tokyo", mode: .word) == .capitalizedWord("Tokyo")
        )
        #expect(SwipeUpTutorial.evaluate(old: "", new: "cursive", mode: .word) == .lowercaseWord("cursive"))
        #expect(
            SwipeUpTutorial.evaluate(old: "Cursive", new: "Cursive hello", mode: .word) == .lowercaseWord("hello")
        )
        #expect(SwipeUpTutorial.evaluate(old: "", new: "C", mode: .word) == .singleCapitalInWordMode("C"))
        #expect(SwipeUpTutorial.evaluate(old: "", new: "c", mode: .word) == .tappedLetter)
        #expect(SwipeUpTutorial.evaluate(old: "c", new: "cu", mode: .word) == .tappedLetter)
        #expect(SwipeUpTutorial.evaluate(old: "Cursive", new: "", mode: .word) == nil)
        #expect(SwipeUpTutorial.evaluate(old: "Cursive", new: "cursive ", mode: .word) == nil)

        #expect(SwipeUpTutorial.Outcome.capitalizedWord("Cursive").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.lowercaseWord("cursive").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.singleCapitalInWordMode("C").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.tappedLetter.isSuccess)
    }

    @Test func allCapsModeEvaluatesAllCapsTitleCaseAndLowercaseSwipes() {
        #expect(SwipeUpTutorial.evaluate(old: "", new: "CURSIVE", mode: .allCaps) == .allCapsWord("CURSIVE"))
        #expect(
            SwipeUpTutorial.evaluate(old: "CURSIVE", new: "CURSIVE TOKYO", mode: .allCaps) == .allCapsWord("TOKYO")
        )
        #expect(
            SwipeUpTutorial.evaluate(old: "", new: "Cursive", mode: .allCaps) == .titleCaseInAllCapsMode("Cursive")
        )
        #expect(
            SwipeUpTutorial.evaluate(old: "", new: "cursive", mode: .allCaps) == .lowercaseInAllCapsMode("cursive")
        )
        #expect(SwipeUpTutorial.evaluate(old: "", new: "C", mode: .allCaps) == .singleCapitalInWordMode("C"))
        #expect(SwipeUpTutorial.evaluate(old: "", new: "c", mode: .allCaps) == .tappedLetter)
        #expect(SwipeUpTutorial.evaluate(old: "c", new: "cu", mode: .allCaps) == .tappedLetter)
        #expect(SwipeUpTutorial.evaluate(old: "CURSIVE", new: "", mode: .allCaps) == nil)
        #expect(SwipeUpTutorial.evaluate(old: "CURSIVE", new: "cursive ", mode: .allCaps) == nil)

        #expect(SwipeUpTutorial.Outcome.allCapsWord("CURSIVE").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.titleCaseInAllCapsMode("Cursive").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.lowercaseInAllCapsMode("cursive").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.singleCapitalInWordMode("C").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.tappedLetter.isSuccess)
    }

    @Test func singleLetterModeEvaluatesSingleCapitalsAndWholeWords() {
        #expect(SwipeUpTutorial.evaluate(old: "", new: "C", mode: .singleLetter) == .capitalLetter("C"))
        #expect(SwipeUpTutorial.evaluate(old: "C", new: "C T", mode: .singleLetter) == .capitalLetter("T"))
        #expect(SwipeUpTutorial.evaluate(old: "", new: "c", mode: .singleLetter) == .lowercaseLetter("c"))
        #expect(SwipeUpTutorial.evaluate(old: "", new: "Car", mode: .singleLetter) == .wordInsteadOfLetter("Car"))
        #expect(SwipeUpTutorial.evaluate(old: "", new: "car", mode: .singleLetter) == .wordInsteadOfLetter("car"))
        #expect(SwipeUpTutorial.evaluate(old: "C", new: "c", mode: .singleLetter) == nil)

        #expect(SwipeUpTutorial.Outcome.capitalLetter("C").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.lowercaseLetter("c").isSuccess)
        #expect(!SwipeUpTutorial.Outcome.wordInsteadOfLetter("Car").isSuccess)
    }

    @Test(arguments: LetterLayout.allCases)
    func diagramPlacesAllLettersAndValidSwipePathAcrossLayouts(layout: LetterLayout) throws {
        let height: CGFloat = layout.isGrid ? 166 : (layout.hasFourLetterRows ? 148 : 128)
        let size = CGSize(width: 320, height: height)
        let barHeight: CGFloat = 28
        let barGap: CGFloat = 8
        let tiles = SwipeUpTutorial.keyTiles(for: layout, in: size, barHeight: barHeight, barGap: barGap)
        #expect(tiles.count == layout.rowStrings.joined().unicodeScalars.count)
        if layout.rowStrings.joined().contains("a") {
            #expect(tiles.count { $0.character.isASCII && $0.character.isLetter } == 26)
        }
        let minLetters = layout == .japaneseKana ? 10 : 24
        #expect(tiles.count { $0.character.isLetter } >= minLetters)
        let bounds = CGRect(origin: .zero, size: size)
        for tile in tiles {
            #expect(tile.frame.width > 0 && tile.frame.height > 0)
            #expect(bounds.contains(tile.frame), "\(layout) tile \(tile.character) out of bounds: \(tile.frame)")
            #expect(tile.frame.minY >= barHeight + barGap, "\(layout) tile \(tile.character) overlaps bar")
        }

        let sequence = SwipeUpTutorial.demoCharacters(for: layout)
        let originChar = try #require(sequence.first)
        let endChar = try #require(sequence.last)
        let originTile = try #require(tiles.first { $0.character == originChar })
        let endTile = try #require(tiles.first { $0.character == endChar })

        let wordPath = SwipeUpTutorial.sampledPath(
            for: layout, mode: .word, in: size, barHeight: barHeight, barGap: barGap
        )
        #expect(!wordPath.isEmpty)
        #expect(wordPath.allSatisfy { $0.x.isFinite && $0.y.isFinite && bounds.contains($0) })
        let wordStart = try #require(wordPath.first)
        let wordEnd = try #require(wordPath.last)
        #expect(abs(wordStart.x - originTile.frame.midX) < 1)
        #expect(abs(wordStart.y - originTile.frame.midY) < 1)
        #expect(wordPath.contains { $0.y < barHeight }, "\(layout) word path must enter the suggestions bar")
        #expect(wordEnd.y > barHeight + barGap)
        #expect(abs(wordEnd.x - endTile.frame.midX) < 1)
        #expect(abs(wordEnd.y - endTile.frame.midY) < 1)

        let singlePath = SwipeUpTutorial.sampledPath(
            for: layout, mode: .singleLetter, in: size, barHeight: barHeight, barGap: barGap
        )
        let singleEnd = try #require(singlePath.last)
        #expect(singleEnd.y < barHeight)
        #expect(abs(singleEnd.x - originTile.frame.midX) < 1)

        let mid = SwipeUpTutorial.prefixPath(wordPath, progress: 0.5)
        #expect(mid.trail.count >= 2 && mid.finger.x.isFinite && mid.finger.y.isFinite)
        #expect(SwipeUpTutorial.barPreview(mode: .word, progress: 0.1).highlighted == false)
        #expect(SwipeUpTutorial.barPreview(mode: .word, progress: 0.6).center == "Cursive")
        #expect(SwipeUpTutorial.barPreview(mode: .singleLetter, progress: 0.6).center == "C")
    }

    @Test(arguments: LetterLayout.allCases)
    func allCapsDiagramPlacesValidLoopPathAcrossLayouts(layout: LetterLayout) throws {
        let height: CGFloat = layout.isGrid ? 166 : (layout.hasFourLetterRows ? 148 : 128)
        let size = CGSize(width: 320, height: height)
        let barHeight: CGFloat = 28
        let barGap: CGFloat = 8
        let bounds = CGRect(origin: .zero, size: size)
        let tiles = SwipeUpTutorial.keyTiles(for: layout, in: size, barHeight: barHeight, barGap: barGap)
        let sequence = SwipeUpTutorial.demoCharacters(for: layout)
        let originTile = try #require(tiles.first { $0.character == sequence.first })
        let endTile = try #require(tiles.first { $0.character == sequence.last })

        let allCapsPath = SwipeUpTutorial.sampledPath(
            for: layout, mode: .allCaps, in: size, barHeight: barHeight, barGap: barGap
        )
        #expect(!allCapsPath.isEmpty)
        #expect(allCapsPath.allSatisfy { $0.x.isFinite && $0.y.isFinite && bounds.contains($0) })
        let allCapsStart = try #require(allCapsPath.first)
        let allCapsEnd = try #require(allCapsPath.last)
        #expect(abs(allCapsStart.x - originTile.frame.midX) < 1)
        #expect(abs(allCapsStart.y - originTile.frame.midY) < 1)
        let barPoints = allCapsPath.filter { $0.y < barHeight }
        #expect(barPoints.count >= 12, "\(layout) allCaps path must loop inside the suggestions bar")
        let barXs = barPoints.map(\.x)
        let barYs = barPoints.map(\.y)
        #expect((barXs.max() ?? 0) - (barXs.min() ?? 0) > 1, "\(layout) loop must span horizontally")
        #expect((barYs.max() ?? 0) - (barYs.min() ?? 0) > 1, "\(layout) loop must span vertically")
        #expect(allCapsEnd.y > barHeight + barGap)
        #expect(abs(allCapsEnd.x - endTile.frame.midX) < 1)
        #expect(abs(allCapsEnd.y - endTile.frame.midY) < 1)

        #expect(SwipeUpTutorial.barPreview(mode: .allCaps, progress: 0.1).highlighted == false)
        #expect(SwipeUpTutorial.barPreview(mode: .allCaps, progress: 0.4).center == "ALL CAPS")
        #expect(SwipeUpTutorial.barPreview(mode: .allCaps, progress: 0.7).center == "CURSIVE")
    }
}
