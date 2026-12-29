import CursiveKeyboardKit
import UIKit

final class KeyboardViewController: UIInputViewController {
    /// The first thing the controller's init does (stored properties start in order): `StartupSignposts`.
    private let initStarted: Void = StartupSignposts.mark("controller init")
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
    lazy var keyboardView = KeyboardView(theme: theme, showGlobe: needsInputModeSwitchKey)
    /// Top bar: the suggestions bar, plus the button for the keyboard's settings panel.
    let topBar = UIView()
    /// The keyboard's solid background, under everything else: painted here rather than as the
    /// root's background colour, which the root's `.keyboard` style tints (#2D2D2F showed as
    /// #3B3B3E, 2026-11-19).
    let backgroundView = UIView()
    lazy var suggestionBar = SuggestionBarView(theme: theme)
    /// Consolidated per-session bar, snapshot, throttle, turn, and undo state (`TypingSession.swift`).
    var typingSession = TypingSession()
    /// Next-word predictions and typing suggestions are worked out off the main thread
    /// (2026-11-25: up to ~15 ms on a first lookup); a newer key press makes older work stale.
    let barWork = BarWork()
    /// The practice game's hint watch (`KeyboardViewController+Practice.swift`).
    var practiceTimer: Timer?
    var practiceHintDate: Date?
    let retroWork = RetroWork()
    var barGeneration = 0
    var retroGeneration = 0
    /// Between `viewWillAppear` and `viewWillDisappear`. Work landing outside it is dropped:
    /// the text proxy has let go of the field, and reading its settings crashed the keyboard.
    var isOnScreen = false
    /// The text field the settings were last read for, and the settings file's date then.
    var settingsDocument: UUID?
    var settingsStamp: Date?
    /// Last synced non-trait accessibility snapshot from the container app and its mtime.
    var cachedSystemAccessibility: SystemAccessibility?
    var systemAccessibilityStamp: Date??
    /// Ephemeral RAM-only words and pairs confirmed in `sessionDocument` (`+SessionCache.swift`).
    var sessionCache = SessionCache.empty
    var sessionDocument: UUID?
    /// Process-wide (or per-test) background I/O state for learned stores and App Group dictionaries.
    static var sharedBackgroundIO = BackgroundIOState()
    var backgroundIO: BackgroundIOState {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync }
        #endif
        return Self.sharedBackgroundIO
    }

    /// The personal dictionary file's date when it was last read (`.some(nil)`: no file).
    /// Process-wide, like the decoder that holds it, so a new controller doesn't rebuild it.
    var personalDictionaryStamp: Date?? {
        get { backgroundIO.personalDictionaryStamp }
        set { backgroundIO.personalDictionaryStamp = newValue }
    }

    /// The app's Built-in dictionary changes (words ranked down or turned off).
    var dictionaryChanges: DictionaryChanges {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background.dictionaryChanges }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync.dictionaryChanges }
            if let testEnvironment { return testEnvironment.dictionaryChanges }
        #endif
        return Self.sharedBackgroundIO.dictionaryChanges
    }

    var dictionaryChangesVersion: UInt64 {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background.dictionaryChangesVersion }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync.dictionaryChangesVersion }
            if let testEnvironment { return testEnvironment.dictionaryChangesVersion }
        #endif
        return Self.sharedBackgroundIO.dictionaryChangesVersion
    }
    var suggestedLessCache = SuggestedLessCache()

    let settingsButton = UIButton(type: .system)
    /// What the keyboard has learned (keyboard container only; see `docs/privacy.md`).
    /// Shared by every keyboard controller in the process (see `sharedDecoder`), so a new
    /// controller sees what the last one learned before it saved.
    var learnedWords: LearnedWords {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background.learnedWords }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync.learnedWords }
        #endif
        return Self.sharedBackgroundIO.learnedWords
    }
    var activeLanguage: KeyboardLanguage = .enUS
    var decoderLanguage: KeyboardLanguage = .enUS
    var learnedPhrases: LearnedPhrases {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background.learnedPhrases }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync.learnedPhrases }
            if let testEnvironment { return testEnvironment.learnedPhrases }
        #endif
        return Self.sharedBackgroundIO.learnedPhrases
    }
    var supplementaryLexicon: SupplementaryLexicon {
        #if DEBUG
            if let background = testEnvironment?.backgroundIO { return background.supplementaryLexicon }
            if let sync = testEnvironment?.synchronousBackgroundIO { return sync.supplementaryLexicon }
            if let testEnvironment { return testEnvironment.supplementaryLexicon }
        #endif
        return Self.sharedBackgroundIO.supplementaryLexicon
    }
    /// Private mode switched on in the panel: stays on, in every keyboard that comes up, until
    /// it's turned off there (user, 2026-11-28). Kept in the keyboard's own defaults (one flag;
    /// `docs/privacy.md`). Sensitive fields turn it on automatically too, for that field only:
    /// see `isPrivateModeOn`.
    var isPrivateMode: Bool {
        get { keyboardDefaults.bool(forKey: Self.privateModeKey) }
        set { keyboardDefaults.set(newValue, forKey: Self.privateModeKey) }
    }

    static let privateModeKey = "privateModeOn"
    var recordsSinceSave = 0
    /// The field type the keys were last chosen for (`applyFieldLayer`).
    var layerChosenFor: UIKeyboardType?
    /// The field doesn't show the keyboard what's typed into it, like a terminal (see
    /// `+BlindField.swift`).
    var blindField: BlindField?
    /// A word the app itself added to while it was being typed (see `+BlindField.swift`).
    var foreignWord: String?
    /// The settings panel, made the first time it's needed (cold start doesn't build it;
    /// see `panel` and `showPanel` in `+Learning.swift`).
    var panelIfLoaded: KeyboardPanelView?
    var panelWordListLock = PanelWordListLock()
    /// The swipe decoder (see `SwipeDecoderEngine`) and a debug readout of its cost, shown in
    /// place of the suggestions bar when turned on (long-press the settings button).
    var decoderEngine: SwipeDecoderEngine?
    let spikeLabel = UILabel()
    var lastShiftTap: Date?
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
    /// The wait for a memory warning (clears the idle caches; see `handleMemoryWarning`).
    var memoryWarningObserver: NSObjectProtocol?
    /// The app's settings read at cold start, before the first styling (`loadInitialSettings`).
    var initialSettings: KeyboardSettings?
    /// The emoji picker and its search (see `+Emoji.swift`), made each time they open and
    /// let go when they close.
    var emojiPicker: EmojiPickerView?
    var emojiSearchView: EmojiSearchView?
    /// Emoji are being searched with the keyboard's keys.
    var isEmojiSearching = false
    /// The emoji picker's recents, read from disk the first time they're needed (cold start
    /// doesn't; `applyLearningSettings` only touches a history already loaded).
    var emojiHistoryLoaded: EmojiHistory?
    lazy var emojiHistory: EmojiHistory = {
        let history = EmojiHistory(directory: emojiDirectory)
        history.includedInBackups = keyboardView.settings.learnedDataInBackups
        emojiHistoryLoaded = history
        return history
    }()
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
        // A custom root view so the system key click can play (see `KeyboardInputView`),
        // `.keyboard` style: `.default` didn't stop memory growing across sessions (2026-11-19).
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    /// UIKit never frees a `UIInputView`, so each session's root view outlives its controller
    /// (memory grew ~1.2 MB a switch until the 77 MB limit killed the keyboard, 2026-11-12).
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
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        unregisterAccessibilityObservers()
    }

    override func viewDidLoad() {
        StartupSignposts.mark("viewDidLoad")
        super.viewDidLoad()
        guard let inputView else { return }
        loadInitialSettings()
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
        // Light/Dark Mode or Increase Contrast switched while the keyboard is open.
        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]
        ) { (controller: Self, _) in
            controller.updateTheme()
        }
        registerAccessibilityObservers()
    }

    override func viewDidAppear(_ animated: Bool) {
        StartupSignposts.mark("viewDidAppear")
        super.viewDidAppear(animated)
        allowTouchesAtScreenEdges()
        startLearningLoadIfNeeded()
        startSupplementaryLexiconLoadIfNeeded()
        startDecoderLoad()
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
        StartupSignposts.mark("viewWillAppear")
        super.viewWillAppear(animated)
        isOnScreen = true
        forgetBlindField()
        beginSessionTracking()
        reloadSettings()
        layerChosenFor = nil
        applyFieldLayer()
        updatePredictions()
        showFieldReadout()
        startPracticeWatch()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endSession()
    }

}

extension KeyboardViewController {
    func contextDidChange() {
        syncSessionDocument()
        refreshSettingsIfChanged()
        // A new field may ask for a dark (or light) keyboard.
        updateTheme()
        applyFieldLayer()
        showFieldReadout()
        isConfirmingForget = false
        updateAutoShift()
        // The field may have changed (a sensitive field turns personalisation off).
        updatePersonalization()
        // The user moved the cursor or the app changed the text: the bar no longer applies.
        let before = cachedTextBefore
        let after = cachedTextAfter
        // The user moved the cursor or the app changed the text (not our own edit): a word
        // started there begins afresh, and the record of our last edit goes too (2026-11-12).
        let userMoved = ownEditContext.map { $0.before != before || $0.after != after } ?? true
        noteFieldChange(before: before, after: after)
        if userMoved {
            typingBeforeNextWord = false
            ownEditContext = nil
            automaticSpace = nil
            pendingPunctuationSpace = nil
            doubleSpacePeriodContext = nil
            smartPunctuationUndo = nil
            if !isHoldingBackspace, !isDeletingWords {
                deletedWordsBuffer = ""
            }
            pendingWordDeleteUndo = nil
            retroactiveUndoBar = nil
            suggestionBar.showRevisionPill(nil)
            clearPinyinComposition()
            clearJapaneseComposition()
            clearHindiComposition()
            isComposingHangul = false
            keyboardView.clearWordTaps()
        }
        refreshSwipeCorrection(before: before, after: after)
        noteTextChangedForLearning(before: before)
        if currentCorrection == nil {
            lastCorrection = nil
        }
        if let suggestions, !suggestions.isStillCurrent(textBeforeCursor: before + after.prefix(recalledAfterCount)) {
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
