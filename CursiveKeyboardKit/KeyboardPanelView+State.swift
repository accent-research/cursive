import Foundation

/// What the keyboard settings panel shows, and what it asks the keyboard to do.
public extension KeyboardPanelView {
    struct State: Equatable {
        public var privateMode: Bool
        /// On because the field is sensitive (the switch can't turn it off there).
        public var privateModeIsAutomatic = false
        /// Learning switched on in the Cursive app.
        public var learningEnabled: Bool
        /// Words that affect swiping.
        public var learnedWords: [LearnedWord]
        /// New words seen once, and typo-like words on trial.
        public var notYetSwipeable: [LearnedWord]
        /// Words added with the bar's Add button that the app's personal dictionary lacks
        /// (offered for typing into the app, which can keep them there).
        public var addedNotInPersonalDictionary: [String] = []
        /// Words ranked lower: asked for, or turned down lately.
        public var demotedWords: [String] = []
        /// TEMPORARY (development builds): the swipe collection's rows; nil hides them.
        public var swipeCollection: SwipeCollectionState?

        /// The emoji picker remembers recent emoji or skin tones (deleted with the rest).
        public var hasEmojiHistory = false

        public var hasLearnedData: Bool {
            !learnedWords.isEmpty || !notYetSwipeable.isEmpty || !demotedWords.isEmpty || hasEmojiHistory
        }

        public init(
            privateMode: Bool, privateModeIsAutomatic: Bool = false, learningEnabled: Bool,
            learnedWords: [LearnedWord],
            notYetSwipeable: [LearnedWord] = [],
            addedNotInPersonalDictionary: [String] = [], demotedWords: [String] = []
        ) {
            self.demotedWords = demotedWords
            self.addedNotInPersonalDictionary = addedNotInPersonalDictionary
            self.privateModeIsAutomatic = privateModeIsAutomatic
            self.privateMode = privateMode
            self.learningEnabled = learningEnabled
            self.learnedWords = learnedWords
            self.notYetSwipeable = notYetSwipeable
        }
    }

    /// TEMPORARY (swipe collection, development builds only).
    struct SwipeCollectionState: Equatable {
        public var isOn: Bool
        public var count: Int
        public var isFull: Bool

        public init(isOn: Bool, count: Int, isFull: Bool) {
            self.isOn = isOn
            self.count = count
            self.isFull = isFull
        }
    }

    struct LearnedWord: Equatable {
        public var word: String
        public var count: Int
        /// Added on purpose with the bar's Add button.
        public var added: Bool

        public init(word: String, count: Int, added: Bool = false) {
            self.word = word
            self.count = count
            self.added = added
        }
    }

    enum Action: Equatable {
        case close
        /// Put the keyboard away (the button in the panel's top bar).
        case hideKeyboard
        case setPrivateMode(Bool)
        case forget(String)
        case deleteAllLearned
        /// Type these added words into the text field, one per line.
        case typeAddedWords([String])
        /// Suggest a demoted word normally again.
        case restore(String)
        /// Make a word that isn't swipeable yet swipeable now (like the bar's Add button).
        case addNow(String)
        /// Start searching the list: the keyboard grows and its keys type into the search.
        case beginSearch
        /// Stop searching.
        case endSearch
        /// The learned-word lists by use (true) or alphabetically; for the keyboard to keep.
        case setSortByUse(Bool)
        /// TEMPORARY (development builds): swipe collection on or off, and delete what it stored.
        case setSwipeCollection(Bool)
        case deleteCollectedSwipes
    }
}
