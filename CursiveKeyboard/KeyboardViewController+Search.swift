import CursiveKeyboardKit
import UIKit

/// Searching a list in the keyboard's panel (user, 2026-11-13: the word lists grow unwieldy).
/// The panel covers the keys, so while searching the keyboard grows taller: the panel sits
/// above the keys, and the keys type into the search instead of the app. Return, the search
/// row's stop button, Done, Back and closing the keyboard end it.
extension KeyboardViewController {
    /// How much taller the keyboard grows while searching.
    static func searchRoom(isLandscape: Bool) -> CGFloat {
        isLandscape ? 120 : 260
    }

    func beginPanelSearch() {
        guard !isPanelSearching else { return }
        isPanelSearching = true
        panel.setSearchQuery("")
        panelBottomFull?.isActive = false
        panelBottomSearch?.isActive = true
        isOneShotNumbers = false
        keyboardView.setLayer(.letters)
        keyboardView.shiftState = .off
        updateCoveredViews()
        view.setNeedsLayout()
    }

    func endPanelSearch() {
        guard isPanelSearching else { return }
        isPanelSearching = false
        panel.setSearchQuery(nil)
        panelBottomSearch?.isActive = false
        panelBottomFull?.isActive = true
        updateAutoShift()
        updateCoveredViews()
        view.setNeedsLayout()
    }

    /// A key while searching: letters and symbols add to the search, backspace takes one
    /// away, return ends the search. Nothing reaches the app, and nothing is learned.
    func typeIntoPanelSearch(_ action: KeyAction, in view: KeyboardView) {
        let query = panel.searchQuery ?? ""
        switch action {
        case let .character(char):
            panel.setSearchQuery(query + char)
            consumeOneShotNumbersIfNeeded(in: view)
        case .space:
            panel.setSearchQuery(query + " ")
            if view.currentLayer == .numbers || view.currentLayer == .symbols {
                isOneShotNumbers = false
                view.setLayer(.letters)
            }
        case .backspace:
            panel.setSearchQuery(String(query.dropLast()))
        case .returnKey:
            endPanelSearch()
        case let .switchLayer(layer):
            switchKeyboardLayer(to: layer, in: view)
        case .dismissKeyboard:
            endPanelSearch()
        case .shift, .capsLock, .tab, .nextKeyboard, .emoji:
            break
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
    }
}
