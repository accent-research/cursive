import AudioToolbox
import UIKit

public enum ShiftState {
    case off
    case once
    case locked
}

@MainActor
public protocol KeyboardViewDelegate: AnyObject {
    func keyboardViewWillBeginInteraction(_ view: KeyboardView)
    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction)
    func keyboardViewNextKeyboard(_ view: KeyboardView, from: UIView, with event: UIEvent)
    func keyboardViewAdvanceToNextInputMode(_ view: KeyboardView)
    func keyboardViewDeleteWord(_ view: KeyboardView)
    func keyboardViewDidEndDeletingWords(_ view: KeyboardView)
    func keyboardViewWillBeginBackspaceHold(_ view: KeyboardView)
    func keyboardViewDidBeginRepeatingBackspace(_ view: KeyboardView)
    func keyboardViewDidEndBackspaceHold(_ view: KeyboardView, showUndo: Bool)
    func keyboardViewCanReinterpretBackspaceAsSwipe(_ view: KeyboardView) -> Bool
    func keyboardViewRestoreAbortedBackspaceForSwipe(_ view: KeyboardView)
    func keyboardView(_ view: KeyboardView, moveCursorBy offset: Int)
    func keyboardViewLockNumbers(_ view: KeyboardView)
    /// A finished swipe and the decoder's candidates for it, best first (may be empty).
    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String])
    /// The words before the cursor in the current sentence (see `SwipeContext`), for the
    /// decoder's context model.
    func keyboardViewSwipeContext(_ view: KeyboardView) -> [String]
    /// While swiping: the words the swipe would give if
    /// released now, best first; nil when the swipe ends without a word (cancelled).
    func keyboardView(_ view: KeyboardView, previewSwipe candidates: [String]?)
}

/// A finger down (see `KeyboardView.touchRecords`).
struct TouchRecord {
    weak var touch: UITouch?
}

public extension KeyboardViewDelegate {
    func keyboardViewWillBeginInteraction(_: KeyboardView) {}
    func keyboardViewAdvanceToNextInputMode(_: KeyboardView) {}
    func keyboardView(_: KeyboardView, previewSwipe _: [String]?) {}
    func keyboardViewDidEndDeletingWords(_: KeyboardView) {}
    func keyboardViewWillBeginBackspaceHold(_: KeyboardView) {}
    func keyboardViewDidBeginRepeatingBackspace(_: KeyboardView) {}
    func keyboardViewDidEndBackspaceHold(_ view: KeyboardView, showUndo: Bool) {
        if showUndo {
            keyboardViewDidEndDeletingWords(view)
        }
    }
    func keyboardViewCanReinterpretBackspaceAsSwipe(_: KeyboardView) -> Bool { true }
    func keyboardViewRestoreAbortedBackspaceForSwipe(_: KeyboardView) {}
    func keyboardViewLockNumbers(_ view: KeyboardView) { view.setLayer(.numbers) }
}

/// Lays out the keys and does its own touch handling (instead of one UIButton per key).
/// Owning the touch stream means taps land on the nearest key even in the gaps, and lets one
/// finger either tap or swipe.
///
/// Long press, space-bar cursor, and backspace repeat live in `KeyboardView+Gestures.swift`,
/// swipe capture in `KeyboardView+Swipe.swift`; state they share with this file is internal
/// rather than private for that reason.
public final class KeyboardView: UIView {
    public weak var delegate: KeyboardViewDelegate?

    /// The keyboard's colors; the controller swaps it for Light/Dark Mode and app changes.
    public var theme: KeyboardTheme {
        didSet {
            guard theme != oldValue else { return }
            backgroundColor = theme.surface
            trailView.color = theme.swipeTrail
            updateOneHandedButtons()
            keyViews.flatMap(\.self).forEach { $0.theme = theme }
        }
    }

    /// Draws crisp key borders when Increase Contrast is active (`KeyboardViewController+Theme`).
    public var showsHighContrastBorders = false {
        didSet {
            guard showsHighContrastBorders != oldValue else { return }
            keyViews.flatMap(\.self).forEach { $0.showsHighContrastBorder = showsHighContrastBorders }
        }
    }

    public var showsButtonShapes = false {
        didSet {
            guard showsButtonShapes != oldValue else { return }
            updateOneHandedButtons()
        }
    }

    public var differentiatesWithoutColor = false {
        didSet {
            guard differentiatesWithoutColor != oldValue else { return }
            keyViews.flatMap(\.self).forEach { $0.differentiatesWithoutColor = differentiatesWithoutColor }
        }
    }

    public var reducesMotion = false {
        didSet {
            guard reducesMotion != oldValue else { return }
            if reducesMotion {
                trailView.clear()
                endPreviews()
            }
        }
    }

    public internal(set) var swipeUpHapticCount = 0

    var keyViews: [[KeyCapView]] = []
    var activeTouches: [ObjectIdentifier: KeyCapView] = [:]
    /// Every finger down, to spot one whose end never reached us (`purgeEndedTouches`).
    var touchRecords: [ObjectIdentifier: TouchRecord] = [:]
    /// When the last word-delete tap played (`playWordDeleteTap`).
    var lastRepeatTap: TimeInterval = 0
    var repeatTimer: Timer?

    var repeatStart: TimeInterval = 0
    var repeatNextTick: TimeInterval = 0
    var backspaceHold: BackspaceHold?

    /// Settings from the container app (see `KeyboardSettings`), read on `viewWillAppear`.
    public var settings = KeyboardSettings.defaults {
        didSet {
            backspaceRepeat = BackspaceRepeat(settings: settings)
            trailView.apply(settings)
            if settings.symbolHintsShown != oldValue.symbolHintsShown {
                refreshLabels()
            }
            if settings.uppercaseKeys != oldValue.uppercaseKeys {
                refreshUppercaseLetters()
            }
            if settings.oneHandedWidth != oldValue.oneHandedWidth {
                setNeedsLayout()
            }
        }
    }

    private(set) var backspaceRepeat = BackspaceRepeat(settings: .defaults)

    /// Room above the keys that a pop-up may cover (the suggestions bar).
    public var popupHeadroom: CGFloat = 0

    var holdCandidate: HoldCandidate?
    var holdTimer: Timer?
    var popup: VariantPopupView?
    var popupTouch: ObjectIdentifier?
    var heldKey: HeldKey?
    var kanaFlickTracking: KanaFlickTracking?
    public internal(set) var lastActionWasKanaFlick = false
    var spaceDrag: SpaceDrag?

    var swipeTracking: SwipeTracking?
    lazy var trailView = makeTrailView()
    /// Live previews under way off the main thread (`requestPreview`).
    var previews = PreviewQueue()
    /// Key actions and finished swipes on their way to the delegate (`send`, `drainOutbox`).
    var outbox = Outbox()
    /// Ephemeral pitch-normalized tap positions for the word currently being typed (`+TapContext.swift`).
    var wordTaps = WordTapBuffer()
    /// Ephemeral pitch-normalized position of the most recent `.space` tap (`+TapContext.swift`).
    var lastSpaceTap: (point: TapPoint, keyCentres: [TapPoint])?
    /// Decode finished swipes off the main thread (the keyboard turns it on; tests that drive
    /// the view directly get their swipes at once).
    public var decodesInBackground = false
    /// The practice game's current word, tinted on the keys (`KeyboardView+Practice.swift`).
    public var practiceHint: PracticeHint? {
        didSet {
            guard practiceHint != oldValue else { return }
            applyPracticeHint()
        }
    }

    /// Turns finished swipes into word candidates. The keyboard installs `SwipeDecoderEngine`
    /// when its model and lexicon load; the stub is the fallback.
    public var swipeDecoder: any SwipeDecoder = KeySequenceDecoder()

    public private(set) var currentLayer: KeyboardLayer = .letters
    public var showGlobe = true {
        didSet {
            if showGlobe != oldValue {
                rebuild()
            }
        }
    }

    /// The active language (currency key and language-prioritized accent pop-ups).
    public var language = KeyboardLanguage.enUS {
        didSet {
            if language != oldValue {
                rebuild()
            }
        }
    }

    /// The letters' layout (see `LetterLayout`).
    public var letterLayout = LetterLayout.qwerty {
        didSet {
            if letterLayout != oldValue {
                rebuild()
            }
        }
    }

    /// Left hand: the bottom row is mirrored (see `KeyboardLayout.rows`).
    public var isMirrored = false {
        didSet {
            if isMirrored != oldValue {
                rebuild()
            }
        }
    }

    /// The one-handed keyboard's side, or nil for the full width. Ignored in landscape.
    public var oneHandedSide: Hand? {
        didSet {
            if oneHandedSide != oldValue {
                updateOneHandedButtons()
                setNeedsLayout()
            }
        }
    }

    /// The user switched one-handed with the buttons beside the narrowed keys (flip sides, or
    /// nil for full width). The controller keeps the choice.
    public var onOneHandedChange: ((Hand?) -> Void)?

    lazy var oneHandedButtons = makeOneHandedButtons()

    /// The iPad's full-size keyboard: every layout has a key that puts it away. Set by the
    /// keyboard controller.
    public var hasDismissKey = false {
        didSet {
            if hasDismissKey != oldValue {
                rebuild()
            }
        }
    }

    /// An iPhone screen far wider than any phone's (the Duo's inner screen), set by the
    /// keyboard controller.
    public var isWideScreen = false {
        didSet {
            if isWideScreen != oldValue {
                updateOneHandedButtons()
                setNeedsLayout()
            }
        }
    }

    /// The iPhone Duo's outer screen (folded), set by the keyboard controller: two-thumb words
    /// are on there by default.
    public var isDuoOuterScreen = false

    /// The iPad's full-size keyboard and how wide its keys spread (`PadKeyWidth`); nil on the
    /// iPhone and on the iPad's phone-sized floating keyboard. Full width has the iPad's own
    /// rows (`KeyboardLayout.padRows`); compact keeps the iPhone's rows in a centred block
    /// `padKeyAreaWidth` wide. The grid layouts keep to `landscapeGridMaxWidth` on the iPad
    /// either way. No one-handed keyboard on the iPad.
    public var padKeyWidth: PadKeyWidth? {
        didSet {
            if padKeyWidth != oldValue {
                rebuild()
            }
        }
    }

    var splitShift: SplitShift?
    /// Cached normalised `SwipeKey` frames for the current laid-out geometry, invalidated on
    /// `rebuild()` and `layoutSubviews()`.
    var swipeLayoutCache: (bounds: CGRect, keys: [SwipeKey])?
    var lastLaidOutSize: CGSize = .zero

    /// Tests stand in for the fold (the simulator's poses are set in Xcode's Device Hub).
    var testFoldGap: CGRect?
    /// Draws a static tapering preview swipe trail (used by the app's theme preview card).
    public var showsStaticPreviewTrail = false {
        didSet { if showsStaticPreviewTrail != oldValue { updateStaticPreviewTrail() } }
    }

    /// Set after every key (`updateAutoShift`): only a change redraws, and only the keys that
    /// show it (item 19: reconfiguring every key each time showed in the trace, 2026-11-18).
    public var shiftState: ShiftState = .once {
        didSet {
            if shiftState != oldValue {
                refreshShiftLabels()
            }
        }
    }

    /// `showGlobe`: the controller's `needsInputModeSwitchKey`, so the keys are built once with
    /// it rather than rebuilt at the first layout (2026-11-29: ~8 ms of a cold start).
    public init(theme: KeyboardTheme, showGlobe: Bool = true) {
        self.theme = theme
        self.showGlobe = showGlobe
        super.init(frame: .zero)
        backgroundColor = theme.surface
        isMultipleTouchEnabled = true
        addSubview(trailView)
        rebuild()
    }

    @available(*, unavailable)
    public required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Holding this character's key opens a pop-up: every letter (its symbol, user
    /// 2026-11-12; before, only letters with accents did) and characters with variants.
    func holdOpensPopup(for character: String) -> Bool {
        KeyboardLayout.popupCharacters(
            for: character, layer: currentLayer, letters: letterLayout, language: language
        ) != nil
    }

    public func setLayer(_ newLayer: KeyboardLayer) {
        guard newLayer != currentLayer else { return }
        currentLayer = newLayer
        rebuild()
    }

    /// The bottom row the field asks for (`FieldKeys`: web address, email, web search).
    public var fieldKeys: FieldKeys = .standard {
        didSet {
            if fieldKeys != oldValue {
                rebuild()
            }
        }
    }

    /// The number pad's decimal key (a decimal pad's separator), or none.
    public private(set) var digitsDecimal: String?

    /// Shows the number pad, with `decimal` as its decimal key (nil: none).
    public func showDigits(decimal: String?) {
        guard currentLayer != .digits || digitsDecimal != decimal else { return }
        digitsDecimal = decimal
        currentLayer = .digits
        rebuild()
    }

    private func rebuild() {
        keyViews.flatMap(\.self).forEach { $0.removeFromSuperview() }
        keyViews = KeyboardLayout.rows(
            for: currentLayer, showGlobe: showGlobe, mirrored: isMirrored, letters: letterLayout,
            pad: usesPadRows, dismissKey: hasDismissKey, decimal: digitsDecimal,
            fieldKeys: fieldKeys, language: language
        ).map { row in
            row.map { spec in
                let view = KeyCapView(spec: spec, theme: theme, language: language)
                wireKeyAccessibility(view)
                addSubview(view)
                return view
            }
        }
        bringSubviewToFront(trailView)
        swipeLayoutCache = nil
        refreshLabels()
        applyPracticeHint()
        setNeedsLayout()
    }

    /// The letter keys and the shift key, the only keys whose look depends on shift.
    private func refreshShiftLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        for key in keyViews.joined() {
            switch key.spec.action {
            case .character, .shift, .capsLock:
                key.configure(shift: effectiveShift)
            default:
                break
            }
        }
    }

    private func refreshUppercaseLetters() {
        let upper = settings.uppercaseKeys && currentLayer == .letters
        for key in keyViews.joined() {
            key.showsUppercaseLetters = upper
        }
    }

    private func refreshLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        for key in keyViews.flatMap(\.self) {
            key.configure(shift: effectiveShift)
            if case let .character(char) = key.spec.action, settings.symbolHintsShown {
                key.hint = KeyboardLayout.secondary(for: char, layer: currentLayer, letters: letterLayout)
            } else if key.spec.action == .emoji, settings.symbolHintsShown {
                // What holding it opens.
                key.hint = currentLayer == .math ? "123" : "π∫"
            } else {
                key.hint = nil
            }
        }
    }
}
