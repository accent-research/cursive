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
    private var lastShiftTap: Date?
    /// What the proxy reported, and what we expect after our deletes, during word delete.
    private var wordDeleteContext: BackspaceRepeat.WordDeleteRecord?
    /// A held backspace is deleting whole words: the bar shows nothing until the next key or a
    /// cursor move (user report, 2026-11-18: rebuilt from the app's lagging report of the
    /// text, it showed part of the word just deleted).
    var isDeletingWords = false
    private var heightConstraint: NSLayoutConstraint?
    /// The top bar's distance from the top: 0, or while searching the panel's list the room
    /// the panel takes above the keys (see `KeyboardViewController+Search.swift`).
    var topBarTop: NSLayoutConstraint?
    /// The panel's bottom: the keyboard's bottom, or while searching the top bar's bottom.
    var panelBottomFull: NSLayoutConstraint?
    var panelBottomSearch: NSLayoutConstraint?
    /// The panel's list is being searched with the keyboard's keys.
    var isPanelSearching = false
    /// The emoji picker and its search (see `+Emoji.swift`), made the first time they open.
    var emojiPicker: EmojiPickerView?
    var emojiSearchView: EmojiSearchView?
    /// Emoji are being searched with the keyboard's keys.
    var isEmojiSearching = false
    lazy var emojiHistory = EmojiHistory(directory: emojiDirectory)
    /// The top bar's horizontal layout for each hand (settings button at that hand's side).
    private var rightHandedTopBar: [NSLayoutConstraint] = []
    private var leftHandedTopBar: [NSLayoutConstraint] = []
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
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    /// UIKit never frees a `UIInputView` (even a bare one, outside any controller), so each
    /// keyboard session's root view outlives its controller, and with it everything inside:
    /// iOS makes a new controller at every app switch while the process lives on, so memory
    /// grew ~1.2 MB a switch until the 77 MB limit killed the keyboard (device, 2026-11-12).
    /// Empty the root as the controller goes, so what's left behind is a bare shell.
    isolated deinit {
        inputView?.subviews.forEach { $0.removeFromSuperview() }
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

    override func viewWillLayoutSubviews() {
        keyboardView.showGlobe = needsInputModeSwitchKey
        let isLandscape = traitCollection.verticalSizeClass == .compact
        // The iPad's full-width keyboard; its floating keyboard is phone-sized (compact width)
        // and lays out like the iPhone's.
        let isPad = traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .regular
        // The iPhone Duo unfolded: an iPhone with a screen no iPhone otherwise has (every other
        // one is under 450 pt on its short side). It can have the split keyboard in either
        // orientation, each set on its own.
        let screen = view.window?.windowScene?.screen.bounds.size ?? .zero
        let isWideScreen = traitCollection.userInterfaceIdiom == .phone
            && min(screen.width, screen.height) >= Self.wideScreenMinimum
        isWideLandscape = isWideScreen && screen.width > screen.height
        keyboardView.isWideScreen = isWideScreen
        keyboardView.isDuoOuterScreen = KeyboardSettings.isDuoOuterScreen(
            isPhone: traitCollection.userInterfaceIdiom == .phone, screen: screen
        )
        let wideSetting = wideScreenKeys(isLandscape: isWideLandscape)
        let wideSplit = Self.usesWideSplit(
            isWideScreen: isWideScreen,
            isLandscape: isWideLandscape,
            setting: splitOverride(basis: wideSplitBasis).map { $0 ? .split : .fullWidth } ?? wideSetting,
            isPartlyFolded: keyboardView.foldGap != nil
        )
        // The iPad's floating keyboard: its frame has rounded top corners and the keys' square
        // ones showed past them (user's screenshots, iPad Air, 2026-11-14). The system's own
        // row (globe, dictation) sits below the keys, so only the top two are rounded.
        let isFloating = traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .compact
        if let inputView, inputView.layer.masksToBounds != isFloating {
            inputView.layer.cornerRadius = isFloating ? Self.floatingCornerRadius : 0
            inputView.layer.cornerCurve = .continuous
            inputView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            inputView.layer.masksToBounds = isFloating
        }
        keyboardView.hasDismissKey = isPad
        panel.showsHideKeyboardButton = !isPad
        isSplitSlot = isPad || isWideScreen
        keyboardView
            .padKeyWidth = isPad ? padKeyWidth(app: keyboardView.settings.padKeyWidth) : (wideSplit ? .split : nil)
        let extra = isPanelSearching ? Self.searchRoom(isLandscape: isLandscape)
            : isEmojiSearching ? EmojiSearchView.height : 0
        let height = KeyboardView.preferredHeight(
            isLandscape: isLandscape, layout: keyboardView.letterLayout,
            scale: keyboardView.settings.keyboardHeight, isPad: isPad,
            isSplit: (isPad && keyboardView.padKeyWidth == .split) || wideSplit
        ) + extra
        topBarTop?.constant = extra
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
        // One-handed doesn't apply in landscape, on the iPad, or on the Duo's inner screen; on
        // the iPad and the Duo's inner screen the same button splits the keys instead.
        panel.oneHandedButton.isHidden = !isSplitSlot && (isLandscape || isWideScreen)
        updateOneHandedButton()
        super.viewWillLayoutSubviews()
    }

    /// The floating keyboard's corner radius (estimated; not published by Apple).
    static let floatingCornerRadius: CGFloat = 20

    /// The Duo's inner screen: split as set in the app for the orientation; in landscape
    /// always split while partly folded, like Apple's keyboard (user, 2026-11-14, from a video
    /// of it). Portrait split is the user's choice (2026-11-16: 669 pt is too wide for one
    /// thumb); partly folded in portrait keeps its setting.
    static func usesWideSplit(
        isWideScreen: Bool, isLandscape: Bool, setting: WideScreenKeys, isPartlyFolded: Bool
    ) -> Bool {
        isWideScreen && (setting == .split || (isLandscape && isPartlyFolded))
    }

    /// Short side of the screen above which an iPhone counts as wide (the Duo's inner screen is
    /// 669 pt; other iPhones are at most 440).
    static let wideScreenMinimum: CGFloat = 600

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
        // The user put the cursor somewhere (not our own edit): a swiped word there gets its
        // alternatives back.
        if suggestions == nil, userMoved, !isDeletingWords {
            recallSwipe(before: before, after: after)
        }
        if suggestions == nil {
            updatePredictions()
        }
    }

    // MARK: - Hand and one-handed keyboard

    private func setUpHandedness() {
        // In the panel next to its hide button; tapping it closes the panel so the change shows.
        panel.oneHandedButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if isSplitSlot {
                toggleSplit()
            } else {
                setOneHanded(keyboardView.oneHandedSide == nil)
            }
            panel.isHidden = true
        }, for: .touchUpInside)
        // Right hand: [suggestions][settings]; left hand the mirror image.
        rightHandedTopBar = [
            settingsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -6),
            suggestionBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor),
            spikeLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            spikeLabel.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -4),
        ]
        leftHandedTopBar = [
            settingsButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 6),
            suggestionBar.leadingAnchor.constraint(equalTo: settingsButton.trailingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            spikeLabel.leadingAnchor.constraint(equalTo: settingsButton.trailingAnchor, constant: 4),
            spikeLabel.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -8),
        ]
        NSLayoutConstraint.activate(rightHandedTopBar)
        keyboardView.oneHandedSide = UserDefaults.standard.string(forKey: Self.oneHandedKey).flatMap(Hand.init)
        keyboardView.onOneHandedChange = { [weak self] side in
            UserDefaults.standard.set(side?.rawValue, forKey: Self.oneHandedKey)
            self?.updateOneHandedButton()
        }
        updateOneHandedButton()
    }

    /// The button shows the side the keys go to (or would go to), in the accent color while
    /// one-handed is on.
    func updateOneHandedButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        if isSplitSlot {
            let isSplit = keyboardView.padKeyWidth == .split
            panel.oneHandedButton.setImage(
                UIImage(
                    systemName: isSplit ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                    withConfiguration: config
                ),
                for: .normal
            )
            panel.oneHandedButton.tintColor = isSplit ? theme.swipeTrail : theme.keyText
            panel.oneHandedButton.accessibilityLabel = "Split keyboard"
            panel.oneHandedButton.accessibilityValue = isSplit ? "On" : "Off"
            return
        }
        let side = keyboardView.oneHandedSide ?? keyboardView.settings.hand
        panel.oneHandedButton.setImage(
            UIImage(systemName: "keyboard.onehanded.\(side.rawValue)", withConfiguration: config), for: .normal
        )
        let isOn = keyboardView.oneHandedSide != nil
        panel.oneHandedButton.tintColor = isOn ? theme.swipeTrail : theme.keyText
        panel.oneHandedButton.accessibilityLabel = "One-handed keyboard"
        panel.oneHandedButton.accessibilityValue = isOn ? "On" : "Off"
    }

    /// The app's hand: the settings button, the panel's buttons and return move to its side.
    private func applyHand() {
        let isLeft = keyboardView.settings.hand == .left
        guard keyboardView.isMirrored != isLeft || panel.isMirrored != isLeft else { return }
        keyboardView.isMirrored = isLeft
        panel.isMirrored = isLeft
        NSLayoutConstraint.deactivate(isLeft ? rightHandedTopBar : leftHandedTopBar)
        NSLayoutConstraint.activate(isLeft ? leftHandedTopBar : rightHandedTopBar)
        updateOneHandedButton()
    }

    /// The app's letter layout: the keys, and the neighbours typo correction uses.
    private func applyLetterLayout() {
        let layout = keyboardView.settings.letterLayout
        TypingLayout.set(layout)
        Self.removeSwipeLearningData()
        view.setNeedsLayout() // the keyboard height setting may have changed
        guard keyboardView.letterLayout != layout else { return }
        keyboardView.letterLayout = layout
        view.setNeedsLayout()
    }

    /// The panel's split button (iPad, and the Duo's inner screen; user, 2026-11-14, portrait
    /// 2026-11-16): a shortcut for the app's setting, kept inside the keyboard (it can't change
    /// the app's settings). It holds until the app's setting changes, which then wins. The Duo
    /// in portrait keeps its choice under its own key, so each orientation keeps its own.
    static let splitOverrideKey = "splitOverride"
    static let portraitSplitOverrideKey = "splitOverridePortrait"

    /// Where the split button's choice made against `basis` is kept.
    static func splitOverrideKey(basis: String) -> String {
        basis.hasPrefix("wideportrait:") ? portraitSplitOverrideKey : splitOverrideKey
    }

    /// The split button's choice, if it was made against the app's current `basis` setting.
    func splitOverride(basis: String) -> Bool? {
        guard let stored = UserDefaults.standard.dictionary(forKey: Self.splitOverrideKey(basis: basis)),
              stored["basis"] as? String == basis
        else { return nil }
        return stored["split"] as? Bool
    }

    /// The iPad's key width: the app's, or the split button's choice made against it (not
    /// split means the app's choice, or Full width when the app's is Split).
    func padKeyWidth(app: PadKeyWidth) -> PadKeyWidth {
        guard let split = splitOverride(basis: "pad:" + app.rawValue) else { return app }
        return split ? .split : (app == .split ? .fullWidth : app)
    }

    func toggleSplit() {
        let isPad = keyboardView.hasDismissKey
        let basis = isPad ? "pad:" + keyboardView.settings.padKeyWidth.rawValue : wideSplitBasis
        UserDefaults.standard.set(
            ["split": keyboardView.padKeyWidth != .split, "basis": basis], forKey: Self.splitOverrideKey(basis: basis)
        )
        view.setNeedsLayout()
        view.layoutIfNeeded()
        updateOneHandedButton()
    }

    /// The top bar's button: narrow the keys toward the app's hand, or back to full width.
    func setOneHanded(_ isOn: Bool) {
        let side = isOn ? keyboardView.settings.hand : nil
        keyboardView.oneHandedSide = side
        UserDefaults.standard.set(side?.rawValue, forKey: Self.oneHandedKey)
        updateOneHandedButton()
    }

    // MARK: - Settings button

    /// Opens the keyboard's own settings panel (private mode, learned words, swipe learning).
    private func setUpSettingsButton() {
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.accessibilityIdentifier = "keyboardSettings"
        settingsButton.accessibilityLabel = "Keyboard settings"
        settingsButton.accessibilityHint = "Long-press to show the decoder's timing readout."
        settingsButton.addAction(UIAction { [weak self] _ in self?.showPanel() }, for: .touchUpInside)
        topBar.addSubview(settingsButton)
        NSLayoutConstraint.activate([
            settingsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 40),
            settingsButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        // Long press: show or hide the decoder's debug readout instead of the suggestions.
        settingsButton.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(decoderReadoutLongPressed(_:))
        ))
        updateSettingsButton()
    }

    @objc func decoderReadoutLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        setDecoderReadoutShown(spikeLabel.isHidden)
    }

    /// The debug readout in place of the suggestions bar, or the bar back. Long-pressing the
    /// settings button or the readout itself switches (the readout's long press was missing,
    /// user report 2026-11-12).
    func setDecoderReadoutShown(_ show: Bool) {
        UserDefaults.standard.set(show, forKey: Self.readoutKey)
        spikeLabel.isHidden = !show
        suggestionBar.isHidden = show
        showFieldReadout()
    }

    /// Puts the keyboard away (the hide button in the settings panel).
    func hideKeyboard() {
        panel.isHidden = true
        #if DEBUG
            if let testEnvironment {
                testEnvironment.keyboardHidden = true
                return
            }
        #endif
        dismissKeyboard()
    }

    /// The button's icon also shows private mode (eye crossed out).
    func updateSettingsButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        let name = isPrivateModeOn ? "eye.slash" : "slider.horizontal.3"
        settingsButton.setImage(UIImage(systemName: name, withConfiguration: config), for: .normal)
        settingsButton.tintColor = theme.barText
        settingsButton.accessibilityValue = isPrivateModeOn ? "Private mode on" : nil
    }

    /// The bar shows nothing worked out from the text: no echo of the word being typed or its
    /// completions, no next-word predictions, no recalled swipes. In sensitive fields and in
    /// private mode switched on in the panel (user, 2026-11-12: words typed in manual private
    /// mode, e.g. a password in a remote-desktop app, were echoed in the bar).
    /// Also while the field doesn't show its text (what it reports isn't what was typed), and
    /// where the field turns autocorrection off, as the system keyboard does (user,
    /// 2026-11-17: in Termius, Ctrl then "w" showed "w" in the bar). A swipe's alternatives stay.
    var hidesTypedText: Bool {
        isPrivateModeOn || isFieldBlind || textDocumentProxy.autocorrectionType == .no
    }

    /// Fields where nothing may be learned or logged (private mode in `docs/requirements.md`).
    var isSensitiveField: Bool {
        let proxy = textDocumentProxy
        if proxy.isSecureTextEntry == true {
            return true
        }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .numbersAndPunctuation, .decimalPad,
             .namePhonePad, .asciiCapableNumberPad, .webSearch:
            return true
        default:
            break
        }
        let sensitiveTypes: Set<UITextContentType> = [
            .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .username, .password,
            .newPassword, .emailAddress,
        ]
        // `UITextContentType!` behind an optional protocol member: flatten it, or a field that
        // reports no type at all traps (found by the unit tests' fake field, 2026-11-11).
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        return contentType.map { sensitiveTypes.contains($0) } ?? false
    }

    // MARK: - Text logic

    func updateAutoShift() {
        guard keyboardView.shiftState != .locked else { return }
        keyboardView.shiftState = shouldAutoCapitalize() ? .once : .off
    }

    private func shouldAutoCapitalize() -> Bool {
        let proxy = textDocumentProxy
        switch proxy.autocapitalizationType ?? .sentences {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            guard let before = proxy.documentContextBeforeInput, let last = before.last else { return true }
            return last.isWhitespace
        case .sentences:
            guard let before = proxy.documentContextBeforeInput else { return true }
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return true
            }
            if before.last == "\n" {
                return true
            }
            // ". ", and also '." ' or '.) ' (closing quotes and brackets after the period).
            guard before.last?.isWhitespace == true else { return false }
            return PunctuationSpacing.endsSentence(trimmed)
        @unknown default:
            return false
        }
    }

    private func handleShiftTap() {
        let now = Date()
        let isDoubleTap = lastShiftTap.map { now.timeIntervalSince($0) < 0.3 } ?? false
        lastShiftTap = now
        switch keyboardView.shiftState {
        case .off:
            keyboardView.shiftState = .once
        case .once:
            keyboardView.shiftState = isDoubleTap ? .locked : .off
        case .locked:
            keyboardView.shiftState = .off
        }
    }
}

extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction) {
        if isPanelSearching {
            typeIntoPanelSearch(action, in: view)
            return
        }
        if isEmojiSearching {
            typeIntoEmojiSearch(action, in: view)
            return
        }
        refreshSettingsIfChanged()
        noteTypingPosition(for: action)
        if case .backspace = action, undoPairRevision() {
            updateAutoShift()
            noteOwnEdit()
            return
        }
        lastPairRevision = nil
        noteActionForSwipeCorrection(action)
        wordDeleteContext = nil
        isDeletingWords = false
        isConfirmingForget = false
        let swipeBeingDeleted = deletedSwipeCandidate(for: action)
        deletedSwipe = nil
        // A backspace tap right after a correction undoes it; a space or punctuation may
        // correct the tapped word before it.
        var (undid, newCorrection) = handleCorrection(for: action)
        guard !undid, !undoDoubleSpacePeriod(for: action) else { return }
        // A backspace tap right after a swipe deletes the whole swiped word (before it's
        // learned, so a wrong swipe isn't learned either); a letter starts a new word.
        let followsSwipe = !isRecalled
            && suggestions?.isStillCurrent(textBeforeCursor: textDocumentProxy.documentContextBeforeInput ?? "") == true
        var backspaceCount = 1
        if case .backspace = action, followsSwipe, let swiped = suggestions?.current {
            backspaceCount = swiped.count
            collectOutcome(.delete, of: suggestions)
        }
        let afterAutomaticSpace = isAfterAutomaticSpace
        if !action.keepsTextUnchanged {
            automaticSpaceContext = nil
        }
        switch action {
        case let .character(char):
            if !(char.first?.isLetter ?? false), !(char.first?.isNumber ?? false), char != "'", char != "’" {
                learnFinishedWord()
            }
            clearSuggestions()
        case .space, .returnKey, .tab:
            learnFinishedWord()
            clearSuggestions()
        case .backspace:
            clearSuggestions()
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji:
            break
        }
        let proxy = textDocumentProxy
        switch action {
        case let .character(char):
            let spaced = insertTappedCharacter(
                char, in: view, followsSwipe: followsSwipe, afterAutomaticSpace: afterAutomaticSpace
            )
            if char.count == 1, let first = char.first, first.isLetter || first.isNumber, !spaced {
                checkFieldShows(inserted: char)
            }
            // A correction's separator includes that space, so a backspace still undoes it.
            if spaced {
                newCorrection?.separator += " "
            }
        case .shift:
            handleShiftTap()
            return
        case .capsLock:
            keyboardView.shiftState = keyboardView.shiftState == .locked ? .off : .locked
            return
        case .dismissKeyboard:
            dismissKeyboard()
            return
        case .backspace:
            for _ in 0 ..< backspaceCount {
                proxy.deleteBackward()
            }
            if let swipeBeingDeleted {
                deletedSwipe = (swipeBeingDeleted, proxy.documentContextBeforeInput ?? "")
            }
            // A swiped word reached: what's typed in its place corrects it.
            beginSwipeCorrectionAfterDeletion(textBefore: proxy.documentContextBeforeInput ?? "")
        case .space:
            // Swallowed once: a second space goes in as usual.
            if !isSpaceAlreadyAdded(afterAutomaticSpace: afterAutomaticSpace) {
                insertSpace()
            }
            // 123 and #+= go back to letters after a space, like the system keyboard; the
            // math layer stays, so "α + β" can be typed without switching back each time.
            if view.currentLayer == .numbers || view.currentLayer == .symbols {
                view.setLayer(.letters)
            }
        case .returnKey:
            // A space the keyboard added by itself (after punctuation, or a picked suggestion)
            // doesn't stay at the end of the line (user, 2026-11-14): "word. " + return gives
            // "word.\n".
            if afterAutomaticSpace, proxy.documentContextBeforeInput?.hasSuffix(" ") == true {
                proxy.deleteBackward()
            }
            proxy.insertText("\n")
        case .tab:
            proxy.insertText("\t")
        case let .switchLayer(layer):
            view.setLayer(layer)
            return
        case .nextKeyboard:
            return
        case .emoji:
            showEmojiPicker()
            return
        }
        lastCorrection = newCorrection
        noteBlindFieldTyping(action, backspaceCount: backspaceCount)
        updateAutoShift()
        // After a space this offers next words; after a letter it clears them.
        updatePredictions()
        noteOwnEdit()
    }

    /// How a swiped word is cased: by the shift key, or capitalised at a sentence start.
    func swipeCasing(_ view: KeyboardView) -> SwipeSuggestions.Casing {
        let casing: SwipeSuggestions.Casing = switch view.shiftState {
        case .off: .asIs
        case .once: .capitalized
        case .locked: .upper
        }
        if casing == .asIs, swipeStartsSentence(after: textDocumentProxy.documentContextBeforeInput ?? "") {
            return .capitalized
        }
        return casing
    }

    /// Live preview while swiping: the bar shows the words the swipe would give if released
    /// now, nothing tappable until it's finished. A cancelled swipe puts the bar back.
    func keyboardView(_ view: KeyboardView, previewSwipe candidates: [String]?) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        let changes = dictionaryChanges
        if let candidates = candidates.map({ changes.isEmpty ? $0 : $0.filter { !changes.isTurnedOff($0) } }),
           !candidates.isEmpty
        {
            if let preview = SwipeSuggestions(candidates: candidates, casing: swipeCasing(view)) {
                suggestionBar.showPreview(preview)
            }
        } else if let suggestions {
            suggestionBar.show(suggestions)
        } else {
            updatePredictions()
        }
    }

    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
        isDeletingWords = false
        // While searching the panel's list, a swiped word is the search.
        if isPanelSearching {
            if let word = candidates.first {
                panel.setSearchQuery(word)
            }
            return
        }
        if isEmojiSearching {
            if let word = candidates.first {
                swipeIntoEmojiSearch(word)
            }
            return
        }
        refreshSettingsIfChanged()
        // Swipe collection (temporary): the swipe before, if this one follows its word.
        let textBefore = textDocumentProxy.documentContextBeforeInput ?? ""
        let previousSwipe = isRecalled || suggestions?.isStillCurrent(textBeforeCursor: textBefore) != true
            ? nil : suggestions
        finishSwipeCorrection()
        wordDeleteContext = nil
        isConfirmingForget = false
        lastCorrection = nil
        updateSpikeLabel(word: candidates.first)
        // Words turned off in the app's Built-in dictionary page never come up.
        let changes = dictionaryChanges
        let candidates = changes.isEmpty ? candidates : candidates.filter { !changes.isTurnedOff($0) }
        guard let swiped = SwipeSuggestions(candidates: candidates, casing: swipeCasing(view)),
              !swiped.current.isEmpty
        else {
            clearSuggestions()
            return
        }
        var new = noteReswipe(swiped)
        new.sampleID = collectedSwipeID()
        new.swipeScores = decoderEngine?.lastSwipeScores ?? [:]
        let passedOver = new.candidates != swiped.candidates
        revisePreviousSwipe(previousSwipe, new: &new, textBefore: textBefore)
        let word = new.current
        let proxy = textDocumentProxy
        // Swiped words are separated automatically, like other swipe keyboards.
        // After a word, or punctuation that ends one ("word," or a closing quote), but not
        // after an opening quote or bracket.
        // A field that doesn't show its text: going by what the keyboard typed there, so
        // swiped words don't run together.
        let spaced = PunctuationSpacing.needsSpaceBeforeWord(after: textBeforeForSpacing)
        if spaced {
            // "i" then a swiped word: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            learnFinishedWord()
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        checkFieldShows(inserted: (spaced ? " " : "") + word)
        noteSwipedWord(new)
        showSuggestions(new)
        updatePredictions()
        if new.sampleID != nil {
            collectSwipe(
                new, passedOver: passedOver, path: path, shown: candidates,
                context: SwipeContext.words(before: textBefore), previous: previousSwipe
            )
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
        updateAutoShift()
        noteOwnEdit()
    }

    func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
        // Asked right before a swipe is decoded: pick up settings changed in the app first, so
        // the swipe uses them (checked only after decoding, a switch flipped in the app took
        // effect a swipe late, 2026-11-13).
        refreshSettingsIfChanged()
        decoderEngine?.recordsDetail = collectsSwipesHere
        // Not from a field whose report isn't what was typed into it.
        guard !isFieldBlind else { return [] }
        return SwipeContext.words(before: textDocumentProxy.documentContextBeforeInput ?? "")
    }

    func keyboardViewNextKeyboard(_: KeyboardView, from: UIView, with event: UIEvent) {
        handleInputModeList(from: from, with: event)
    }

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        clearSuggestions()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func keyboardViewDeleteWord(_: KeyboardView) {
        if isPanelSearching {
            panel.setSearchQuery("")
            return
        }
        if isEmojiSearching {
            emojiSearchView?.setQuery("")
            return
        }
        clearSuggestions()
        isDeletingWords = true
        showNothingInBar()
        let proxy = textDocumentProxy
        let reported = proxy.documentContextBeforeInput ?? ""
        // The proxy can lag behind our own deletes or briefly report nothing; see
        // `BackspaceRepeat.wordDeleteBase`.
        let before = BackspaceRepeat.wordDeleteBase(reported: reported, last: wordDeleteContext)
        let count = BackspaceRepeat.wordDeleteLength(before: before)
        if !spikeLabel.isHidden {
            spikeLabel.text = "word delete: \(count) chars · context \(before.count) (app reported \(reported.count))"
        }
        for _ in 0 ..< count {
            proxy.deleteBackward()
        }
        wordDeleteContext = .init(
            reported: reported, expected: String(before.dropLast(count)), deleted: String(before.suffix(count))
        )
        // The proxy can lag here (see above): use the text we expect.
        beginSwipeCorrectionAfterDeletion(textBefore: String(before.dropLast(count)))
        updateAutoShift()
        noteOwnEdit()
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
