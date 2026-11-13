@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The keyboard panel's learned-words page: the swipeable words, with rows opening the other
/// lists on their own pages (user, 2026-11-13).
@MainActor
struct KeyboardPanelViewTests {
    private func makePanel(_ state: KeyboardPanelView.State) -> (KeyboardPanelView, UITableView) {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        panel.show(state)
        let table = panel.subviews.compactMap { $0 as? UITableView }.first!
        return (panel, table)
    }

    private func texts(_ panel: KeyboardPanelView, _ table: UITableView, section: Int) -> [String] {
        (0 ..< panel.tableView(table, numberOfRowsInSection: section)).map {
            panel.tableView(table, cellForRowAt: IndexPath(row: $0, section: section)).textLabel?.text ?? ""
        }
    }

    private func back(_ panel: KeyboardPanelView) {
        let control = panel.subviews.first { $0.accessibilityIdentifier == "panelBack" } as! UIControl
        control.sendActions(for: .touchUpInside)
    }

    private let state = KeyboardPanelView.State(
        privateMode: false, learningEnabled: true,
        learnedWords: [.init(word: "cursive", count: 3), .init(word: "swipe", count: 2)],
        notYetSwipeable: [.init(word: "blorp", count: 1)], swipeSampleCount: 0,
        demotedWords: []
    )

    @Test func learnedWordsPageShowsSwipeableWordsUnderTheOtherLists() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        #expect(texts(panel, table, section: 0) == ["Not swipeable yet"]) // empty lists left out
        #expect(texts(panel, table, section: 2) == ["cursive", "swipe"])
    }

    @Test func otherListsOpenTheirOwnPageAndBackReturns() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0)) // Not swipeable yet
        #expect(panel.numberOfSections(in: table) == 1)
        #expect(texts(panel, table, section: 0) == ["blorp"])

        back(panel)
        #expect(texts(panel, table, section: 2) == ["cursive", "swipe"])
        back(panel)
        #expect(texts(panel, table, section: 1) == ["Learned words"])
    }
}

/// My added words: a page with the type-out button above a list you can tick words off
/// (user, 2026-11-13).
@MainActor
struct AddedWordsPageTests {
    @Test func tickedWordsAreTyped() {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        panel.show(.init(
            privateMode: false, learningEnabled: true, learnedWords: [.init(word: "cursive", count: 3)],
            swipeSampleCount: 0, addedNotInPersonalDictionary: ["teh", "spaxr"]
        ))
        let table = panel.subviews.compactMap { $0 as? UITableView }.first!
        var typed: [[String]] = []
        panel.onAction = { if case let .typeAddedWords(words) = $0 { typed.append(words) } }
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        let first = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0)).textLabel?.text
        #expect(first == "My added words")
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // leave out "teh"
        #expect(panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0)).textLabel?.text == "Type 1 word")
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        #expect(typed == [["spaxr"]])
    }
}
