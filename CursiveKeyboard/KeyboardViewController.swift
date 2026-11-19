import CursiveKeyboardKit
import UIKit

final class KeyboardViewController: UIInputViewController {
    /// The colors in use: the app's Light or Dark Mode theme (see `updateTheme`).
    var theme = KeyboardTheme.amber {
        didSet {
            if theme != oldValue {
                applyTheme()
            }
        }
    }

    /// The app's themes, read with the settings.
    var themeLibrary = ThemeLibrary()
    lazy var keyboardView = KeyboardView(theme: theme)
    /// Top bar: the suggestions bar, plus the button for the keyboard's settings panel.
    let topBar = UIView()
    /// The keyboard's solid background, under everything else: painted here rather than as the
    /// root's background colour, which the root's `.keyboard` style tints (#2D2D2F showed as
    /// #3B3B3E, 2026-11-19).
    let backgroundView = UIView()
    lazy var suggestionBar = SuggestionBarView(theme: theme)
    /// The bar's state after a swipe; nil once the user moves on.
    var suggestions: SwipeSuggestions?
    /// Next-word predictions shown while no swipe suggestions are (best first).
    var predictions: [String] = []
    /// Tap-typing suggestions shown for `typedWord` (the word at the cursor), and how many of
    /// its characters are after the cursor.
    var typingSuggestions: [String] = []
    var typedWord: String?
    var typedWordTail = 0
    /// A "Forget" prompt is showing in the bar (long-press on a learned word).
    var isConfirmingForget = false
    /// Recent swipes and their alternatives, so tapping back into a swiped word brings them
    /// back. Memory only, cleared when the keyboard closes.
    var recentSwipes: [SwipeSuggestions] = []
    /// `suggestions` came back from `recentSwipes`, and this many of its characters are after
    /// the cursor.
    var isRecalled = false
    var recalledAfterCount = 0
    /// The text around the cursor after our own last edit, to tell the user's cursor moves
    /// from our edits in `textDidChange`.
    var ownEditContext: (before: String, after: String)?
    /// The text field the settings were last read for, and the settings file's date then.
    private var settingsDocument: UUID?
    private var settingsStamp: Date?
    /// The personal dictionary file's date when it was last read (`.some(nil)`: no file).
    /// Process-wide, like the decoder that holds it, so a new controller doesn't rebuild it.
    var personalDictionaryStamp: Date?? {
        get { Self.sharedPersonalDictionaryStamp }
        set { Self.sharedPersonalDictionaryStamp = newValue }
    }

    static var sharedPersonalDictionaryStamp: Date??
    /// The app's Built-in dictionary changes (words ranked down or turned off) and the
    /// file's date when last read. Process-wide, like the personal dictionary.
    static var sharedDictionaryChanges = DictionaryChanges()
    static var sharedDictionaryChangesStamp: Date??
    var dictionaryChanges: DictionaryChanges {
        Self.sharedDictionaryChanges
    }

    let settingsButton = UIButton(type: .system)
    /// What the keyboard has learned (keyboard container only; see `docs/privacy.md`).
    /// Shared by every keyboard controller in the process (see `sharedDecoder`), so a new
    /// controller sees what the last one learned before it saved.
    let learnedWords = KeyboardViewController.sharedLearnedWords
    static var sharedLearnedWords = LearnedWords()
    var learnedPhrases: LearnedPhrases {
        Self.sharedLearnedPhrases
    }

    static var sharedLearnedPhrases = LearnedPhrases()
    /// Private mode switched on in the panel, until turned off (keyboard-only, not persisted).
    /// Sensitive fields turn it on automatically too: see `isPrivateModeOn`.
    var isPrivateMode = false
    var recordsSinceSave = 0
    /// The last finished word, learned only once the next word is finished with it still in
    /// place (so a typo the user goes back and fixes isn't learned).
    var pendingWord: (word: String, capitalizedByShift: Bool)?
    /// The word before `pendingWord` in its sentence, for Learn word pairs.
    var pendingPrevious: (word: String, previous: String)?
    /// The last automatic correction (see `KeyboardViewController+Autocorrect.swift`).
    var lastCorrection: LastCorrection?
    /// The text before the cursor right after the keyboard added a trailing space itself
    /// (see `KeyboardViewController+Spacing.swift`).
    var automaticSpaceContext: String?
    /// The text before the cursor right after a double space put in a period, so a backspace
    /// tap right after can put the two spaces back (`undoDoubleSpacePeriod`).
    var doubleSpacePeriodContext: String?
    /// Words (lowercased) whose correction the user undid. Memory only, cleared when the
    /// keyboard closes: they aren't corrected again, and are learned as words, not typos.
    var keptOriginals: Set<String> = []
    /// The text before the cursor where a capital was just put back down ("I" → "i"): that
    /// one stays lowercase, the next one is capitalised again (user, 2026-11-14).
    var keptLowercaseAt: String?
    /// A swiped word just deleted with one backspace tap, and the text left before the
    /// cursor: a different word swiped straight back in rejects it.
    var deletedSwipe: (spelling: String, textBefore: String)?
    /// A recalled swiped word being fixed by typing (see `+SwipeCorrection.swift`).
    var swipeCorrection: SwipeCorrection?
    /// Recently swiped words and where they are, for corrections (memory only).
    var swipedWords: [SwipedWord] = []
    /// The last pair revision (see `+Pairs.swift`), for the backspace that undoes it.
    var lastPairRevision: PairRevisionRecord?
    /// First words whose pair revision was undone: not revised again while the keyboard is open.
    var keptPairOriginals: Set<String> = []
    /// A new word is being typed right in front of the next one (no space between): only
    /// the text before the cursor is the word (see `+Insertion.swift`).
    var typingBeforeNextWord = false
    /// The field doesn't show the keyboard what's typed into it, like a terminal (see
    /// `+BlindField.swift`).
    var blindField: BlindField?
    /// A word the app itself added to while it was being typed (see `+BlindField.swift`).
    var foreignWord: String?
    lazy var panel = KeyboardPanelView(theme: theme)
    /// The swipe decoder (see `SwipeDecoderEngine`) and a debug readout of its cost, shown in
    /// place of the suggestions bar when turned on (long-press the settings button).
    var decoderEngine: SwipeDecoderEngine?
    let spikeLabel = UILabel()
    var lastShiftTap: Date?
    /// What the proxy reported, and what we expect after our deletes, during word delete.
    var wordDeleteContext: BackspaceRepeat.WordDeleteRecord?
    /// A held backspace is deleting whole words: the bar shows nothing until the next key or a
    /// cursor move (user report, 2026-11-18: rebuilt from the app's lagging report of the
    /// text, it showed part of the word just deleted).
    var isDeletingWords = false
    var heightConstraint: NSLayoutConstraint?
    /// The top bar's distance from the top: 0, or while searching the panel's list the room
    /// the panel takes above the keys (see `KeyboardViewController+Search.swift`).
    var topBarTop: NSLayoutConstraint?
    /// The panel's bottom: the keyboard's bottom, or while searching the top bar's bottom.
    var panelBottomFull: NSLayoutConstraint?
    var panelBottomSearch: NSLayoutConstraint?
    /// The panel's list is being searched with the keyboard's keys.
    var isPanelSearching = false
    /// The first keyboard's wait for the shared decoder (see `+Decoder.swift`).
    var decoderObserver: NSObjectProtocol?
    /// When the last swiped word went into the text (uptime), for the swipe collection's
    /// lift-to-text breakdown (item 19, 2026-11-19).
    var swipeTextInTime: TimeInterval = 0
    /// What the bar shows for a selected word (see `+Selection.swift`), while it's selected.
    var selectionSuggestions: SwipeSuggestions?
    /// Checkpoints between a swipe's result arriving and its word going in (uptime), for the
    /// insert stage's breakdown (item 19, 2026-11-19; `liftStages`).
    var swipeMarks: [(name: String, time: TimeInterval)] = []
    /// The emoji picker and its search (see `+Emoji.swift`), made each time they open and
    /// let go when they close.
    var emojiPicker: EmojiPickerView?
    var emojiSearchView: EmojiSearchView?
    /// Emoji are being searched with the keyboard's keys.
    var isEmojiSearching = false
    lazy var emojiHistory = EmojiHistory(directory: emojiDirectory)
    /// The top bar's horizontal layout for each hand (settings button at that hand's side).
    var rightHandedTopBar: [NSLayoutConstraint] = []
    var leftHandedTopBar: [NSLayoutConstraint] = []
    /// Where the keyboard keeps its one-handed choice (its own defaults: it can't write the
    /// App Group). Absent: full width.
    static let oneHandedKey = "oneHandedSide"
    /// The panel's one-handed button splits the keys instead (iPad, Duo's inner screen).
    var isSplitSlot = false
    /// The Duo's inner screen in landscape (false in portrait and on every other screen).
    var isWideLandscape = false

    #if DEBUG
        /// Unit tests' stand-ins for the text field, settings and decoder (see
        /// `KeyboardViewController+Testing.swift`). Never set outside tests.
        var testEnvironment: KeyboardTestEnvironment?

        override var textDocumentProxy: UITextDocumentProxy {
            testEnvironment?.field ?? super.textDocumentProxy
        }
    #endif

    override func loadView() {
        // A custom root view so the system key click can play (see `KeyboardInputView`).
        // `.keyboard`, as before: `.default` (08:58 build, 2026-11-19) didn't stop memory growing
        // across sessions on the phone, and swipes then sometimes did nothing until the finger
        // lifted (user report).
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    /// UIKit never frees a `UIInputView` (even a bare one, outside any controller), so each
    /// keyboard session's root view outlives its controller, and with it everything inside:
    /// iOS makes a new controller at every app switch while the process lives on, so memory
    /// grew ~1.2 MB a switch until the 77 MB limit killed the keyboard (device, 2026-11-12).
    /// Empty the root as the controller goes, so what's left behind is a bare shell.
    isolated deinit {
        inputView?.subviews.forEach { $0.removeFromSuperview() }
        // What's left is drawn by nothing: no colour, no contents, hidden.
        inputView?.backgroundColor = nil
        inputView?.layer.contents = nil
        inputView?.isHidden = true
        if let decoderObserver {
            NotificationCenter.default.removeObserver(decoderObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let inputView else { return }
        applyTheme()

        topBar.translatesAutoresizingMaskIntoConstraints = false
        setUpSettingsButton()
        setUpSuggestionBar()
        setUpDecoder()

        keyboardView.delegate = self
        keyboardView.popupHeadroom = KeyboardView.topBarHeight
        keyboardView.translatesAutoresizingMaskIntoConstraints = false

        backgroundView.frame = inputView.bounds
        backgroundView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundView.isUserInteractionEnabled = false
        inputView.addSubview(backgroundView)
        inputView.addSubview(topBar)
        inputView.addSubview(keyboardView)
        setUpPanel(in: inputView)
        setUpHandedness()

        let height = inputView.heightAnchor
            .constraint(equalToConstant: KeyboardView.preferredHeight(isLandscape: false))
        height.priority = .defaultHigh
        heightConstraint = height
        let top = topBar.topAnchor.constraint(equalTo: inputView.topAnchor)
        topBarTop = top
        NSLayoutConstraint.activate([
            height,
            top,
            topBar.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: keyboardView.popupHeadroom),
            keyboardView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: inputView.bottomAnchor),
        ])
        // Light/Dark Mode switched while the keyboard is open.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: Self, _) in
            controller.updateTheme()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        allowTouchesAtScreenEdges()
    }

    /// iOS holds back touches that start near the screen's left and right edges (its window
    /// gestures wait to see whether they're edge swipes), so a hold on q, p or the other edge
    /// keys often started late or not at all (user, 2026-11-13). Let those touches through at
    /// once. The simulator's synthesized touches skip this delay, so only the device shows it.
    private func allowTouchesAtScreenEdges() {
        var view: UIView? = inputView
        while let current = view {
            current.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
            view = current.superview
        }
        inputView?.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        forgetBlindField()
        reloadSettings()
        updatePredictions()
        showFieldReadout()
    }

    /// Reads the app's settings (read-only: the keyboard can't write to the App Group with
    /// Full Access off) from the shared file, which is never stale.
    private func reloadSettings() {
        #if DEBUG
            if let testEnvironment {
                keyboardView.settings = testEnvironment.settings
                applyHand()
                applyLetterLayout()
                applyLearningSettings()
                return
            }
        #endif
        settingsDocument = currentDocumentIdentifier
        settingsStamp = KeyboardSettings.sharedFileModificationDate()
        keyboardView.settings = KeyboardSettings.loadShared()
        applyHand()
        applyLetterLayout()
        themeLibrary = ThemeLibrary.loadShared()
        updateTheme()
        reloadPersonalDictionaryIfChanged()
        applyLearningSettings()
    }

    /// The text field's identifier, or nil when the host gives none. UIKit declares
    /// `documentIdentifier` as a non-optional `UUID`, but Safari's private windows return nil,
    /// and reading it the Swift way then traps (device crash reports, 2026-11-11). Read it
    /// through Objective-C, where nil is allowed.
    var currentDocumentIdentifier: UUID? {
        let proxy = textDocumentProxy as NSObjectProtocol
        let selector = NSSelectorFromString("documentIdentifier")
        guard proxy.responds(to: selector) else { return nil }
        return proxy.perform(selector)?.takeUnretainedValue() as? UUID
    }

    /// Picks up settings changed in the app while the keyboard stayed open: when the text
    /// field changes or the app has rewritten the settings file since we read it.
    func refreshSettingsIfChanged() {
        #if DEBUG
            if testEnvironment != nil {
                return
            }
        #endif
        if currentDocumentIdentifier != settingsDocument
            || KeyboardSettings.sharedFileModificationDate() != settingsStamp
        {
            reloadSettings()
        } else {
            reloadPersonalDictionaryIfChanged()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endPanelSearch()
        hideEmojiPicker()
        finishSwipeCorrection()
        swipedWords = []
        lastPairRevision = nil
        keptPairOriginals = []
        typingBeforeNextWord = false
        commitPendingWord(ifLastWordIn: textDocumentProxy.documentContextBeforeInput ?? "")
        learnedWords.save()
        learnedPhrases.save()
        recentSwipes = []
        keptOriginals = []
        keptLowercaseAt = nil
        lastCorrection = nil
        clearSuggestions()
        recordsSinceSave = 0
        forgetBlindField()
    }

    override func textDidChange(_: UITextInput?) {
        contextDidChange()
    }

    /// The user moving the cursor arrives here (not in `textDidChange`).
    override func selectionDidChange(_: UITextInput?) {
        isDeletingWords = false
        contextDidChange()
    }

    private func contextDidChange() {
        refreshSettingsIfChanged()
        // A new field may ask for a dark (or light) keyboard.
        updateTheme()
        showFieldReadout()
        isConfirmingForget = false
        updateAutoShift()
        // The field may have changed (a sensitive field turns personalisation off).
        updatePersonalization()
        // The user moved the cursor or the app changed the text: the bar no longer applies.
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        // The user moved the cursor or the app changed the text (not our own edit): a word
        // started there begins afresh. The record of our last edit goes too, so tapping back to
        // exactly where we last typed still counts as a move (2026-11-12: it didn't, and going
        // back to a corrected word brought no alternatives).
        let userMoved = ownEditContext.map { $0.before != before || $0.after != after } ?? true
        noteFieldChange(before: before, after: after)
        if userMoved {
            typingBeforeNextWord = false
            ownEditContext = nil
        }
        refreshSwipeCorrection(before: before, after: after)
        noteTextChangedForLearning(before: before)
        if currentCorrection == nil {
            lastCorrection = nil
        }
        if let suggestions,
           !suggestions.isStillCurrent(textBeforeCursor: before + after.prefix(recalledAfterCount))
        {
            clearSuggestions()
        }
        // A selected word: its replacements, not predictions (`+Selection.swift`).
        if let word = selectedWord, showSelectionSuggestions(for: word) {
            return
        }
        selectionSuggestions = nil
        // The user put the cursor somewhere (not our own edit): a swiped word there gets its
        // alternatives back.
        if suggestions == nil, userMoved, !isDeletingWords {
            recallSwipe(before: before, after: after)
        }
        if suggestions == nil {
            updatePredictions()
        }
    }
}

// MARK: - The iPhone Duo's inner screen

extension KeyboardViewController {
    /// The app's choice for the Duo's inner screen in this orientation.
    func wideScreenKeys(isLandscape: Bool) -> WideScreenKeys {
        isLandscape ? keyboardView.settings.wideScreenKeys : keyboardView.settings.wideScreenPortraitKeys
    }

    /// What the split button's choice on the Duo is made against: the orientation and its
    /// setting, so a choice made in one orientation doesn't carry to the other.
    var wideSplitBasis: String {
        isWideLandscape ? "wide:" + keyboardView.settings.wideScreenKeys.rawValue
            : "wideportrait:" + keyboardView.settings.wideScreenPortraitKeys.rawValue
    }
}
