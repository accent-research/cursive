import CursiveKeyboardKit
import UIKit

/// Forwarding accessors and `UITextInputDelegate` hooks connecting `KeyboardViewController` to
/// `TypingSession` (`TypingSession.swift`, roadmap §2.2).
extension KeyboardViewController {
    var fieldSnapshot: FieldSnapshot {
        get { typingSession.fieldSnapshot }
        set { typingSession.fieldSnapshot = newValue }
    }

    var settingsStatThrottle: SettingsStatThrottle {
        get { typingSession.settingsStatThrottle }
        set { typingSession.settingsStatThrottle = newValue }
    }

    var suggestions: SwipeSuggestions? {
        get { typingSession.bar.suggestions }
        set { typingSession.bar.suggestions = newValue }
    }

    var isRecalled: Bool {
        get { typingSession.bar.isRecalled }
        set { typingSession.bar.isRecalled = newValue }
    }

    var isSwipeConfirmed: Bool {
        typingSession.bar.isSwipeConfirmed
    }

    var recalledAfterCount: Int {
        get { typingSession.bar.recalledAfterCount }
        set { typingSession.bar.recalledAfterCount = newValue }
    }

    var predictions: [String] {
        get { typingSession.bar.predictions }
        set { typingSession.bar.predictions = newValue }
    }

    var typingSuggestions: [String] {
        get { typingSession.bar.typingSuggestions }
        set { typingSession.bar.typingSuggestions = newValue }
    }

    var typedWord: String? {
        get { typingSession.bar.typedWord }
        set { typingSession.bar.typedWord = newValue }
    }

    var typedWordTail: Int {
        get { typingSession.bar.typedWordTail }
        set { typingSession.bar.typedWordTail = newValue }
    }

    var selectionSuggestions: SwipeSuggestions? {
        get { typingSession.bar.selectionSuggestions }
        set { typingSession.bar.selectionSuggestions = newValue }
    }

    var isConfirmingForget: Bool {
        get { typingSession.bar.isConfirmingForget }
        set { typingSession.bar.isConfirmingForget = newValue }
    }

    var pendingWord: (word: String, capitalizedByShift: Bool)? {
        get { typingSession.pendingWord }
        set { typingSession.pendingWord = newValue }
    }

    var pendingWordIsCorrection: Bool {
        get { typingSession.pendingWordIsCorrection }
        set { typingSession.pendingWordIsCorrection = newValue }
    }

    var pendingWordKeptCasing: Bool {
        get { typingSession.pendingWordKeptCasing }
        set { typingSession.pendingWordKeptCasing = newValue }
    }

    var keptLowercaseBeingFinished: Bool {
        get { typingSession.keptLowercaseBeingFinished }
        set { typingSession.keptLowercaseBeingFinished = newValue }
    }

    var correctionBeingFinished: LastCorrection? {
        get { typingSession.correctionBeingFinished }
        set { typingSession.correctionBeingFinished = newValue }
    }

    var pendingPrevious: (word: String, previous: String)? {
        get { typingSession.pendingPrevious }
        set { typingSession.pendingPrevious = newValue }
    }

    var pendingPrePrevious: PendingTriple? {
        get { typingSession.pendingPrePrevious }
        set { typingSession.pendingPrePrevious = newValue }
    }

    var uncorrectedWord: UncorrectedWord? {
        get { typingSession.uncorrectedWord }
        set { typingSession.uncorrectedWord = newValue }
    }

    var lastRetroactiveCorrection: RetroactiveCorrection? {
        get { typingSession.lastRetroactiveCorrection }
        set { typingSession.lastRetroactiveCorrection = newValue }
    }

    var retroactiveUndoBar: RetroactiveCorrection? {
        get { typingSession.retroactiveUndoBar }
        set { typingSession.retroactiveUndoBar = newValue }
    }

    var lastCorrection: LastCorrection? {
        get { typingSession.lastCorrection }
        set { typingSession.lastCorrection = newValue }
    }

    var lastPairRevision: PairRevisionRecord? {
        get { typingSession.lastPairRevision }
        set { typingSession.lastPairRevision = newValue }
    }

    var deletedSwipe: (spelling: String, textBefore: String)? {
        get { typingSession.deletedSwipe }
        set { typingSession.deletedSwipe = newValue }
    }

    var automaticSpace: AutomaticSpace? {
        get { typingSession.automaticSpace }
        set { typingSession.automaticSpace = newValue }
    }

    var automaticSpaceContext: String? {
        get { typingSession.automaticSpace?.context }
        set {
            typingSession.automaticSpace = newValue.map { AutomaticSpace(context: $0, reportedAtInsert: $0) }
        }
    }

    var pendingPunctuationSpace: PendingPunctuationSpace? {
        get { typingSession.pendingPunctuationSpace }
        set { typingSession.pendingPunctuationSpace = newValue }
    }

    var pendingPunctuationSpaceContext: String? {
        get { typingSession.pendingPunctuationSpace?.context }
        set {
            typingSession.pendingPunctuationSpace = newValue.map {
                PendingPunctuationSpace(context: $0, reportedAtInsert: $0)
            }
        }
    }

    var doubleSpacePeriodContext: String? {
        get { typingSession.doubleSpacePeriodContext }
        set { typingSession.doubleSpacePeriodContext = newValue }
    }

    var smartPunctuationUndo: SmartPunctuationUndo? {
        get { typingSession.smartPunctuationUndo }
        set { typingSession.smartPunctuationUndo = newValue }
    }

    var wordDeleteContext: BackspaceRepeat.WordDeleteRecord? {
        get { typingSession.wordDeleteContext }
        set { typingSession.wordDeleteContext = newValue }
    }

    var restoredBackspaceBefore: String? {
        get { typingSession.restoredBackspaceBefore }
        set { typingSession.restoredBackspaceBefore = newValue }
    }

    var pendingBackspaceRestoreBase: String? {
        get { typingSession.pendingBackspaceRestoreBase }
        set { typingSession.pendingBackspaceRestoreBase = newValue }
    }

    var suppressSpaceBeforeSwipeAt: String? {
        get { typingSession.suppressSpaceBeforeSwipeAt }
        set { typingSession.suppressSpaceBeforeSwipeAt = newValue }
    }

    var lastSingleLetterSwipeUpBefore: String? {
        get { typingSession.lastSingleLetterSwipeUpBefore }
        set { typingSession.lastSingleLetterSwipeUpBefore = newValue }
    }

    var pinyinBuffer: String {
        get { typingSession.pinyinBuffer }
        set { typingSession.pinyinBuffer = newValue }
    }

    var pinyinCandidates: [PinyinComposer.Candidate] {
        get { typingSession.pinyinCandidates }
        set { typingSession.pinyinCandidates = newValue }
    }

    var isHoldingBackspace: Bool {
        get { typingSession.isHoldingBackspace }
        set { typingSession.isHoldingBackspace = newValue }
    }

    var isDeletingWords: Bool {
        get { typingSession.isDeletingWords }
        set { typingSession.isDeletingWords = newValue }
    }

    var deletedWordsBuffer: String {
        get { typingSession.deletedWordsBuffer }
        set { typingSession.deletedWordsBuffer = newValue }
    }

    var pendingWordDeleteUndo: String? {
        get { typingSession.pendingWordDeleteUndo }
        set { typingSession.pendingWordDeleteUndo = newValue }
    }

    var japaneseRomajiRaw: String {
        get { typingSession.japaneseRomajiRaw }
        set { typingSession.japaneseRomajiRaw = newValue }
    }

    var japaneseDisplayBuffer: String {
        get { typingSession.japaneseDisplayBuffer }
        set { typingSession.japaneseDisplayBuffer = newValue }
    }

    var japaneseCandidates: [JapaneseComposer.Candidate] {
        get { typingSession.japaneseCandidates }
        set { typingSession.japaneseCandidates = newValue }
    }

    var lastKanaTapBase: String? {
        get { typingSession.lastKanaTapBase }
        set { typingSession.lastKanaTapBase = newValue }
    }

    var lastKanaTapTime: TimeInterval {
        get { typingSession.lastKanaTapTime }
        set { typingSession.lastKanaTapTime = newValue }
    }

    var hindiBuffer: String {
        get { typingSession.hindiBuffer }
        set { typingSession.hindiBuffer = newValue }
    }

    var hindiCandidates: [String] {
        get { typingSession.hindiCandidates }
        set { typingSession.hindiCandidates = newValue }
    }

    var isComposingHangul: Bool {
        get { typingSession.isComposingHangul }
        set { typingSession.isComposingHangul = newValue }
    }

    var recentSwipes: [SwipeSuggestions] {
        get { typingSession.recentSwipes }
        set { typingSession.recentSwipes = newValue }
    }

    var recentCorrections: [CorrectionRecord] {
        get { typingSession.recentCorrections }
        set { typingSession.recentCorrections = newValue }
    }

    var swipedWords: [SwipedWord] {
        get { typingSession.swipedWords }
        set { typingSession.swipedWords = newValue }
    }

    var tappedWords: [TappedWordRecord] {
        get { typingSession.tappedWords }
        set { typingSession.tappedWords = newValue }
    }

    var keptOriginals: Set<String> {
        get { typingSession.keptOriginals }
        set { typingSession.keptOriginals = newValue }
    }

    var keptPairOriginals: Set<String> {
        get { typingSession.keptPairOriginals }
        set { typingSession.keptPairOriginals = newValue }
    }

    var keptLowercaseAt: String? {
        get { typingSession.keptLowercaseAt }
        set { typingSession.keptLowercaseAt = newValue }
    }

    var typingBeforeNextWord: Bool {
        get { typingSession.typingBeforeNextWord }
        set { typingSession.typingBeforeNextWord = newValue }
    }

    var ownEditContext: (before: String, after: String)? {
        get { typingSession.ownEditContext }
        set { typingSession.ownEditContext = newValue }
    }

    var swipeCorrection: SwipeCorrection? {
        get { typingSession.swipeCorrection }
        set { typingSession.swipeCorrection = newValue }
    }

    var isOneShotNumbers: Bool {
        get { typingSession.isOneShotNumbers }
        set { typingSession.isOneShotNumbers = newValue }
    }

    var touchCalibration: SessionTouchCalibration {
        get { typingSession.touchCalibration }
        set { typingSession.touchCalibration = newValue }
    }

    var pendingTouchTurn: PendingTouchTurn? {
        get { typingSession.pendingTouchTurn }
        set { typingSession.pendingTouchTurn = newValue }
    }

    var cachedTextBefore: String { typingSession.fieldSnapshot.context(from: textDocumentProxy).before }
    var cachedTextAfter: String { typingSession.fieldSnapshot.context(from: textDocumentProxy).after }
    var cachedSelectedText: String { typingSession.fieldSnapshot.context(from: textDocumentProxy).selected }

    override func textWillChange(_: UITextInput?) {
        typingSession.fieldSnapshot.invalidate()
    }

    override func textDidChange(_: UITextInput?) {
        typingSession.fieldSnapshot.invalidate()
        contextDidChange()
    }

    override func selectionDidChange(_: UITextInput?) {
        typingSession.fieldSnapshot.invalidate()
        typingSession.isHoldingBackspace = false
        typingSession.isDeletingWords = false
        contextDidChange()
    }
}
