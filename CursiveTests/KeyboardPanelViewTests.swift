@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The keyboard panel's learned-words page: one row per list, each opening its own page
/// (user, 2026-11-13).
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

    private let state = KeyboardPanelView.State(
        privateMode: false, learningEnabled: true,
        learnedWords: [.init(word: "cursive", count: 3), .init(word: "swipe", count: 2)],
        notYetSwipeable: [.init(word: "blorp", count: 1)], swipeSampleCount: 0,
        demotedWords: []
    )

    @Test func learnedWordsPageListsOnlyNonEmptyLists() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1)) // Learned words
        #expect(texts(panel, table, section: 0) == ["Swipeable", "Not swipeable yet"])
    }

    @Test func eachListOpensItsOwnPageAndBackReturns() {
        let (panel, table) = makePanel(state)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        panel.tableView(table, didSelectRowAt: IndexPath(row: 1, section: 0)) // Not swipeable yet
        #expect(panel.numberOfSections(in: table) == 1)
        #expect(texts(panel, table, section: 0) == ["blorp"])

        let back = panel.subviews.compactMap { $0 as? UIStackView }.first!.arrangedSubviews
            .compactMap { $0 as? UIButton }.first!
        back.sendActions(for: .touchUpInside)
        #expect(texts(panel, table, section: 0) == ["Swipeable", "Not swipeable yet"])

        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0)) // Swipeable
        #expect(texts(panel, table, section: 0) == ["cursive", "swipe"])
    }
}
