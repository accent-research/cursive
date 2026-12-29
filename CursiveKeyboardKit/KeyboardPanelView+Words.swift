import UIKit

extension KeyboardPanelView {
    public var isSearching: Bool {
        searchQuery != nil
    }

    public func showWordsPage() {
        showPage(.words)
    }

    public func setSearchQuery(_ query: String?) {
        guard query?.lowercased() != searchQuery else { return }
        searchQuery = query?.lowercased()
        armed = nil
        table.reloadData()
    }

    func matches(_ word: String) -> Bool {
        guard let query = searchQuery, !query.isEmpty else { return true }
        return word.lowercased().contains(query)
    }

    func sorted(_ words: [LearnedWord]) -> [LearnedWord] {
        sortsByUse
            ? words.sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
            : words.sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
    }

    var learnedShown: [LearnedWord] {
        sorted(state.learnedWords.filter { matches($0.word) })
    }

    var waitingShown: [LearnedWord] {
        sorted(state.notYetSwipeable.filter { matches($0.word) })
    }

    var demotedShown: [String] {
        state.demotedWords.filter(matches)
    }

    var addedShown: [String] {
        state.addedNotInPersonalDictionary.filter(matches)
    }

    var includedAdded: [String] {
        state.addedNotInPersonalDictionary.filter { !skippedAdded.contains($0) }
    }
}
