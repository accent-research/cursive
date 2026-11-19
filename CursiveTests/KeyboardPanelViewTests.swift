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
        let table = panel.subviews.lazy.compactMap { $0 as? UITableView }.first ?? UITableView()
        return (panel, table)
    }

    private func texts(_ panel: KeyboardPanelView, _ table: UITableView, section: Int) -> [String] {
        (0 ..< panel.tableView(table, numberOfRowsInSection: section)).map {
            panel.tableView(table, cellForRowAt: IndexPath(row: $0, section: section)).textLabel?.text ?? ""
        }
    }

    private func back(_ panel: KeyboardPanelView) {
        guard let control = panel.subviews.first(where: { $0.accessibilityIdentifier == "panelBack" }) as? UIControl
        else {
            Issue.record("no back button")
            return
        }
        control.sendActions(for: .touchUpInside)
    }

    private let state = KeyboardPanelView.State(
        privateMode: false, learningEnabled: true,
        learnedWords: [.init(word: "cursive", count: 3), .init(word: "swipe", count: 2)],
        notYetSwipeable: [.init(word: "blorp", count: 1)],
        demotedWords: []
    )

    @Test func learnedWordsPageShowsSwipeableWordsUnderTheOtherLists() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        #expect(texts(panel, table, section: 0) == ["Not swipeable yet"]) // empty lists left out
        #expect(texts(panel, table, section: 4) == ["cursive", "swipe"])
    }

    @Test func otherListsOpenTheirOwnPageAndBackReturns() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0)) // Not swipeable yet
        #expect(panel.numberOfSections(in: table) == 3) // sort, search, then the list
        #expect(texts(panel, table, section: 2) == ["blorp"])

        back(panel)
        #expect(texts(panel, table, section: 4) == ["cursive", "swipe"])
        back(panel)
        #expect(texts(panel, table, section: 1) == ["Learned words"])
    }
}

/// My added words: a page with the type-out button above a list you can tick words off
/// (user, 2026-11-13).
@MainActor
struct AddedWordsPageTests {
    @Test func tickedWordsAreTyped() throws {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        panel.show(.init(
            privateMode: false, learningEnabled: true, learnedWords: [.init(word: "cursive", count: 3)],
            addedNotInPersonalDictionary: ["teh", "spaxr"]
        ))
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)
        var typed: [[String]] = []
        panel.onAction = {
            if case let .typeAddedWords(words) = $0 {
                typed.append(words)
            }
        }
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        let first = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0)).textLabel?.text
        #expect(first == "My added words")
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 2)) // leave out "teh"
        #expect(panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0)).textLabel?.text == "Type 1 word")
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        #expect(typed == [["spaxr"]])
    }

    /// Searching a list with the keyboard's own keys (user, 2026-11-13).
    @MainActor
    struct PanelSearchTests {
        @Test func searchFiltersTheListAndHidesTheRest() throws {
            let panel = KeyboardPanelView(theme: .light)
            panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
            panel.show(.init(
                privateMode: false, learningEnabled: true,
                learnedWords: ["cursive", "swipe", "curious"].map { .init(word: $0, count: 1) },
                notYetSwipeable: [.init(word: "blorp", count: 1)]
            ))
            let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)
            var actions: [KeyboardPanelView.Action] = []
            panel.onAction = { actions.append($0) }
            panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
            panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 3)) // Search
            #expect(actions == [.beginSearch])
            panel.setSearchQuery("cur")
            #expect(panel.numberOfSections(in: table) == 2, "only the search and the list while searching")
            let words = (0 ..< panel.tableView(table, numberOfRowsInSection: 1)).map {
                panel.tableView(table, cellForRowAt: IndexPath(row: $0, section: 1)).textLabel?.text ?? ""
            }
            #expect(words == ["curious", "cursive"], "alphabetical by default")
            panel.setSearchQuery("zzz")
            #expect(panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 1)).textLabel?.text == "No matches")
        }

        @Test func keysTypeIntoTheSearchNotTheApp() throws {
            let harness = try KeyboardHarness(text: "hello ")
            let controller = harness.controller
            controller.showPanel()
            controller.panel.onAction?(.beginSearch)
            #expect(controller.isPanelSearching)
            harness.type("cu")
            harness.tap(.backspace)
            harness.tap(.character("r"))
            #expect(controller.panel.searchQuery == "cr")
            #expect(harness.text == "hello ", "nothing typed into the app")
            harness.tap(.returnKey)
            #expect(!controller.isPanelSearching)
            #expect(controller.panel.searchQuery == nil)
            #expect(harness.text == "hello ")
        }
    }

    @Test func sortsAlphabeticallyOrByUse() throws {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        panel.show(.init(
            privateMode: false, learningEnabled: true,
            learnedWords: [
                .init(word: "zebra", count: 9),
                .init(word: "apple", count: 1),
                .init(word: "Mango", count: 4),
            ]
        ))
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        func words() -> [String] {
            (0 ..< panel.tableView(table, numberOfRowsInSection: 4)).map {
                panel.tableView(table, cellForRowAt: IndexPath(row: $0, section: 4)).textLabel?.text ?? ""
            }
        }
        #expect(words() == ["apple", "Mango", "zebra"])
        panel.sortsByUse = true
        #expect(words() == ["zebra", "Mango", "apple"])
    }
}
