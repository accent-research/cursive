import CursiveKeyboardKit
import UIKit

/// The text around the cursor, read from the text field once per event cycle and cached, so
/// one key press doesn't make a dozen separate XPC `textDocumentProxy` reads (roadmap §2.2).
/// Invalidated whenever the keyboard mutates the field, and when `textDidChange`,
/// `selectionDidChange` or `endSession` fires.
struct FieldSnapshot: Equatable {
    struct Context: Equatable {
        var before: String
        var after: String
        var selected: String
    }

    private var cached: Context?

    @MainActor
    mutating func context(from proxy: UITextDocumentProxy) -> Context {
        if let cached {
            return cached
        }
        let context = Context(
            before: proxy.documentContextBeforeInput ?? "",
            after: proxy.documentContextAfterInput ?? "",
            selected: proxy.selectedText ?? ""
        )
        cached = context
        return context
    }

    mutating func invalidate() {
        cached = nil
    }
}

/// Throttles App Group settings `stat()` checks to at most one per `minimumInterval` (roadmap §2.2).
struct SettingsStatThrottle: Equatable {
    var lastCheckTime: TimeInterval = -.infinity
    static let minimumInterval: TimeInterval = 0.5

    mutating func shouldCheck(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        force: Bool = false
    ) -> Bool {
        guard force || now - lastCheckTime >= Self.minimumInterval else { return false }
        lastCheckTime = now
        return true
    }

    mutating func reset() {
        lastCheckTime = -.infinity
    }
}

/// Consolidated suggestion-bar state machine (roadmap §2.2), replacing 9 coupled properties on
/// `KeyboardViewController` so predictions and tap-typing state are mutually exclusive while a
/// 1-candidate active swipe can coexist with next-word predictions.
struct BarState: Equatable {
    struct ActiveSwipe: Equatable {
        var suggestions: SwipeSuggestions
        var isRecalled = false
        var recalledAfterCount = 0
        var isConfirmed = false
    }

    enum Overlay: Equatable {
        case none
        case predictions([String])
        case typing(word: String, tail: Int, suggestions: [String])
    }

    enum SelectionAction: Equatable {
        case selection
        case prediction
        case typing(typed: String)
        case swipe
        case none
    }

    var activeSwipe: ActiveSwipe?
    var overlay: Overlay = .none
    var selectionSuggestions: SwipeSuggestions?
    var isConfirmingForget = false

    var suggestions: SwipeSuggestions? {
        get { activeSwipe?.suggestions }
        set { setSwipe(newValue) }
    }

    var isRecalled: Bool {
        get { activeSwipe?.isRecalled ?? false }
        set {
            guard activeSwipe != nil else { return }
            activeSwipe?.isRecalled = newValue
        }
    }

    var isSwipeConfirmed: Bool {
        activeSwipe?.isConfirmed ?? false
    }

    mutating func confirmSwipe() {
        guard activeSwipe != nil else { return }
        activeSwipe?.isConfirmed = true
        activeSwipe?.suggestions.swipeScores = [:]
    }

    var recalledAfterCount: Int {
        get { activeSwipe?.recalledAfterCount ?? 0 }
        set {
            guard activeSwipe != nil else { return }
            activeSwipe?.recalledAfterCount = newValue
        }
    }

    var predictions: [String] {
        get {
            if case let .predictions(list) = overlay { return list }
            return []
        }
        set { showPredictions(newValue) }
    }

    var typingSuggestions: [String] {
        get {
            if case let .typing(_, _, list) = overlay { return list }
            return []
        }
        set {
            if case let .typing(word, tail, _) = overlay {
                overlay = .typing(word: word, tail: tail, suggestions: newValue)
            }
        }
    }

    var typedWord: String? {
        get {
            if case let .typing(word, _, _) = overlay { return word }
            return nil
        }
        set {
            guard let newValue else {
                if case .typing = overlay { overlay = .none }
                return
            }
            if case let .typing(_, tail, list) = overlay {
                overlay = .typing(word: newValue, tail: tail, suggestions: list)
            } else {
                overlay = .typing(word: newValue, tail: 0, suggestions: [])
            }
        }
    }

    var typedWordTail: Int {
        get {
            if case let .typing(_, tail, _) = overlay { return tail }
            return 0
        }
        set {
            if case let .typing(word, _, list) = overlay {
                overlay = .typing(word: word, tail: newValue, suggestions: list)
            }
        }
    }

    mutating func setSwipe(_ new: SwipeSuggestions?) {
        let keepRecall = new?.candidates == activeSwipe?.suggestions.candidates
        let recalled = keepRecall ? (activeSwipe?.isRecalled ?? false) : false
        let afterCount = keepRecall ? (activeSwipe?.recalledAfterCount ?? 0) : 0
        activeSwipe = new.map { ActiveSwipe(suggestions: $0, isRecalled: recalled, recalledAfterCount: afterCount) }
        overlay = .none
    }

    mutating func showPredictions(_ new: [String]) {
        overlay = new.isEmpty ? .none : .predictions(new)
    }

    mutating func showTyping(word: String, tail: Int, suggestions: [String]) {
        activeSwipe = nil
        overlay = .typing(word: word, tail: tail, suggestions: suggestions)
    }

    mutating func clearOverlay() {
        overlay = .none
    }

    mutating func resetAll() {
        activeSwipe = nil
        overlay = .none
        selectionSuggestions = nil
        isConfirmingForget = false
    }

    func action(for word: String) -> SelectionAction {
        if selectionSuggestions != nil {
            return .selection
        }
        switch overlay {
        case let .predictions(list) where list.contains(word):
            return .prediction
        case let .typing(typed, _, list) where activeSwipe == nil && (list.contains(word) || word == typed):
            return .typing(typed: typed)
        default:
            return activeSwipe != nil ? .swipe : .none
        }
    }
}

/// One tap-typed word awaiting confirmation, so its taps can be folded into the session's
/// online touch calibration once the word is actually committed to the field.
struct PendingTouchTurn: Equatable {
    var word: String
    var tapContext: TapContext
}

/// An automatic trailing space inserted by the keyboard (after autocorrection, a bar pick, or
/// a reflexive space after punctuation). Tracks the expected post-space context as well as
/// the reported proxy context at insertion (to tolerate 1-step XPC proxy lag) and whether a
/// reflexive space-bar tap already swallowed it.
struct AutomaticSpace: Equatable {
    var context: String
    var reportedAtInsert: String = ""
    var swallowedSpace = false

    var isLaggedAtInsert: Bool {
        reportedAtInsert != context
    }
}

/// A deferred post-punctuation space (after `. , ! ? ; :` or double-space period): no trailing
/// space is inserted into the document until a word, opening quote/bracket, or explicit space
/// follows, so sending a message or pressing Return leaves zero trailing whitespace.
struct PendingPunctuationSpace: Equatable {
    var context: String
    var reportedAtInsert: String = ""

    var isLaggedAtInsert: Bool {
        reportedAtInsert != context
    }
}

/// A smart-punctuation replacement (`--` → `—`, `...` → `…`) that one backspace can revert.
struct SmartPunctuationUndo: Equatable {
    var expectedBefore: String
    var replacement: String
    var original: String
    var hadAutomaticSpace = false
    var hadPendingPunctuationSpace = false
}

/// A recent tap autocorrection so tapping back into that word later can offer the original.
struct CorrectionRecord: Equatable {
    var original: String
    var replacement: String
}

struct PendingTriple: Equatable {
    var word: String
    var first: String
    var second: String
}

/// Value-typed container consolidating `KeyboardViewController`'s per-session editing, undo,
/// suggestion-bar, and field-snapshot state (roadmap §2.2).
struct TypingSession {
    var bar = BarState()
    var fieldSnapshot = FieldSnapshot()
    var settingsStatThrottle = SettingsStatThrottle()
    var pendingWord: (word: String, capitalizedByShift: Bool)? {
        didSet {
            pendingWordIsCorrection = false
            pendingWordKeptCasing = false
        }
    }
    var pendingWordIsCorrection = false
    var pendingWordKeptCasing = false
    var keptLowercaseBeingFinished = false
    var correctionBeingFinished: KeyboardViewController.LastCorrection?
    var pendingPrevious: (word: String, previous: String)?
    var pendingPrePrevious: PendingTriple?
    var uncorrectedWord: KeyboardViewController.UncorrectedWord?
    var lastRetroactiveCorrection: KeyboardViewController.RetroactiveCorrection?
    var retroactiveUndoBar: KeyboardViewController.RetroactiveCorrection?
    var lastCorrection: KeyboardViewController.LastCorrection?
    var lastPairRevision: KeyboardViewController.PairRevisionRecord?
    var deletedSwipe: (spelling: String, textBefore: String)?
    var automaticSpace: AutomaticSpace?
    var pendingPunctuationSpace: PendingPunctuationSpace?
    var doubleSpacePeriodContext: String?
    var smartPunctuationUndo: SmartPunctuationUndo?
    var wordDeleteContext: BackspaceRepeat.WordDeleteRecord?
    /// Exact text expected before the cursor right after restoring an aborted `⌫` deletion for a
    /// reinterpreted swipe (§6.1b), so a 1-step lagging proxy still inserts a leading space.
    var restoredBackspaceBefore: String?
    /// Pre-delete text captured while an undoable Backspace hold is armed; promoted to
    /// `restoredBackspaceBefore` only if `keyboardViewRestoreAbortedBackspaceForSwipe` restores it.
    var pendingBackspaceRestoreBase: String?
    /// Exact text before the cursor after Backspace deleted a trailing space, suppressing the
    /// next single-letter swipe-up's automatic leading space (e.g., `P ` → `⌫` → swipe-up `R` → `PR`).
    var suppressSpaceBeforeSwipeAt: String?
    /// Exact text before the cursor immediately after a single-letter swipe-up capital, so a
    /// consecutive single-letter swipe-up chains without a space without affecting words like `NASA`.
    var lastSingleLetterSwipeUpBefore: String?
    /// Active Simplified/Traditional Chinese Pinyin pre-edit buffer and its ranked candidates.
    var pinyinBuffer = ""
    var pinyinCandidates: [PinyinComposer.Candidate] = []
    /// Active Japanese Romaji/Kana pre-edit state and its ranked candidates.
    var japaneseRomajiRaw = ""
    var japaneseDisplayBuffer = ""
    var japaneseCandidates: [JapaneseComposer.Candidate] = []
    var lastKanaTapBase: String?
    var lastKanaTapTime: TimeInterval = 0
    var hindiBuffer = ""
    var hindiCandidates: [String] = []
    var isComposingHangul = false
    var isHoldingBackspace = false
    var isDeletingWords = false
    var deletedWordsBuffer = ""
    var pendingWordDeleteUndo: String?
    var recentSwipes: [SwipeSuggestions] = []
    var recentCorrections: [CorrectionRecord] = []
    var swipedWords: [KeyboardViewController.SwipedWord] = []
    var tappedWords: [KeyboardViewController.TappedWordRecord] = []
    var keptOriginals: Set<String> = []
    var keptPairOriginals: Set<String> = []
    var keptLowercaseAt: String?
    var typingBeforeNextWord = false
    var ownEditContext: (before: String, after: String)?
    var swipeCorrection: KeyboardViewController.SwipeCorrection?
    var isOneShotNumbers = false
    var touchCalibration = SessionTouchCalibration()
    var pendingTouchTurn: PendingTouchTurn?

    mutating func resetTouchCalibration() {
        touchCalibration.reset()
        pendingTouchTurn = nil
    }

    mutating func clearTransientEditingState() {
        bar.resetAll()
        fieldSnapshot.invalidate()
        pendingWord = nil
        pendingWordIsCorrection = false
        pendingWordKeptCasing = false
        keptLowercaseBeingFinished = false
        correctionBeingFinished = nil
        pendingPrevious = nil
        pendingPrePrevious = nil
        uncorrectedWord = nil
        lastRetroactiveCorrection = nil
        retroactiveUndoBar = nil
        lastCorrection = nil
        lastPairRevision = nil
        deletedSwipe = nil
        restoredBackspaceBefore = nil
        pendingBackspaceRestoreBase = nil
        suppressSpaceBeforeSwipeAt = nil
        lastSingleLetterSwipeUpBefore = nil
        pinyinBuffer = ""
        pinyinCandidates = []
        japaneseRomajiRaw = ""
        japaneseDisplayBuffer = ""
        japaneseCandidates = []
        lastKanaTapBase = nil
        lastKanaTapTime = 0
        hindiBuffer = ""
        hindiCandidates = []
        isComposingHangul = false
        automaticSpace = nil
        pendingPunctuationSpace = nil
        doubleSpacePeriodContext = nil
        smartPunctuationUndo = nil
        wordDeleteContext = nil
        isHoldingBackspace = false
        isDeletingWords = false
        deletedWordsBuffer = ""
        pendingWordDeleteUndo = nil
        recentSwipes = []
        recentCorrections = []
        swipedWords = []
        tappedWords = []
        keptOriginals = []
        keptPairOriginals = []
        keptLowercaseAt = nil
        typingBeforeNextWord = false
        ownEditContext = nil
        swipeCorrection = nil
        isOneShotNumbers = false
        resetTouchCalibration()
    }
}
