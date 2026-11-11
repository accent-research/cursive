import Foundation

/// What the keyboard settings panel shows, and what it asks the keyboard to do.
public extension KeyboardPanelView {
    struct State: Equatable {
        public var privateMode: Bool
        /// Learning switched on in the Cursive app.
        public var learningEnabled: Bool
        /// Words that affect swiping.
        public var learnedWords: [LearnedWord]
        /// New words seen once, and typo-like words on trial.
        public var notYetSwipeable: [LearnedWord]
        public var swipeLogEnabled: Bool
        public var swipeLogEntries: Int

        public var hasLearnedData: Bool {
            !learnedWords.isEmpty || !notYetSwipeable.isEmpty
        }

        public init(
            privateMode: Bool, learningEnabled: Bool, learnedWords: [LearnedWord],
            notYetSwipeable: [LearnedWord] = [], swipeLogEnabled: Bool, swipeLogEntries: Int
        ) {
            self.privateMode = privateMode
            self.learningEnabled = learningEnabled
            self.learnedWords = learnedWords
            self.notYetSwipeable = notYetSwipeable
            self.swipeLogEnabled = swipeLogEnabled
            self.swipeLogEntries = swipeLogEntries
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
        case setPrivateMode(Bool)
        case forget(String)
        case deleteAllLearned
        case setSwipeLog(Bool)
        case clearSwipeLog
    }
}
