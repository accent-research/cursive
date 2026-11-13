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
        /// Confirmed swipes kept for it.
        public var swipeSampleCount: Int
        /// Whether swipe tuning is on and what it has done so far, in a sentence or two.
        public var swipeTuningSummary: String
        /// Words added with the bar's Add button that the app's personal dictionary lacks
        /// (offered for typing into the app, which can keep them there).
        public var addedNotInPersonalDictionary: [String] = []
        /// Words ranked lower: asked for, or turned down lately.
        public var demotedWords: [String] = []
        /// The keyboard is narrowed toward `hand`.
        public var oneHanded = false
        /// The hand set in the app.
        public var hand = Hand.right

        public var hasLearnedData: Bool {
            !learnedWords.isEmpty || !notYetSwipeable.isEmpty || !demotedWords.isEmpty
        }

        public init(
            privateMode: Bool, privateModeIsAutomatic: Bool = false, learningEnabled: Bool,
            learnedWords: [LearnedWord],
            notYetSwipeable: [LearnedWord] = [], swipeSampleCount: Int,
            swipeTuningSummary: String = "",
            addedNotInPersonalDictionary: [String] = [], demotedWords: [String] = [],
            oneHanded: Bool = false, hand: Hand = .right
        ) {
            self.oneHanded = oneHanded
            self.hand = hand
            self.demotedWords = demotedWords
            self.addedNotInPersonalDictionary = addedNotInPersonalDictionary
            self.privateModeIsAutomatic = privateModeIsAutomatic
            self.privateMode = privateMode
            self.learningEnabled = learningEnabled
            self.learnedWords = learnedWords
            self.notYetSwipeable = notYetSwipeable
            self.swipeSampleCount = swipeSampleCount
            self.swipeTuningSummary = swipeTuningSummary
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
        /// Delete the kept swipes and the tuning made from them.
        case deleteSwipeData
        /// Type `addedNotInPersonalDictionary` into the text field, one per line.
        case typeAddedWords
        /// Suggest a demoted word normally again.
        case restore(String)
        /// Make a word that isn't swipeable yet swipeable now (like the bar's Add button).
        case addNow(String)
        /// Narrow the keyboard toward the hand, or back to full width.
        case setOneHanded(Bool)
    }
}
