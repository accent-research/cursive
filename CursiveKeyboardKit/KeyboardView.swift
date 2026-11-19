import AudioToolbox
import UIKit

public enum ShiftState {
    case off
    case once
    case locked
}

@MainActor
public protocol KeyboardViewDelegate: AnyObject {
    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction)
    func keyboardViewNextKeyboard(_ view: KeyboardView, from: UIView, with event: UIEvent)
    func keyboardViewDeleteWord(_ view: KeyboardView)
    func keyboardView(_ view: KeyboardView, moveCursorBy offset: Int)
    /// A finished swipe and the decoder's candidates for it, best first (may be empty).
    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String])
    /// The words before the cursor in the current sentence (see `SwipeContext`), for the
    /// decoder's context model.
    func keyboardViewSwipeContext(_ view: KeyboardView) -> [String]
    /// While swiping: the words the swipe would give if
    /// released now, best first; nil when the swipe ends without a word (cancelled).
    func keyboardView(_ view: KeyboardView, previewSwipe candidates: [String]?)
    /// Something odd about a touch (`TouchDiagnostic`).
    func keyboardView(_ view: KeyboardView, diagnostic: TouchDiagnostic)
}

/// A finger down (see `KeyboardView.touchRecords`).
struct TouchRecord {
    weak var touch: UITouch?
    let origin: CGPoint
    let start: TimeInterval
}

/// Something odd about a touch, for the swipe collection (user report, 2026-11-19: swipes
/// that left no trail and did nothing, as if the touch never registered).
public enum TouchDiagnostic: Sendable {
    /// iOS cancelled a touch: how long it lasted (s), how far it moved (pt), whether it had
    /// become a swipe, and the gesture recognizers it was going to (class names and states).
    case cancelled(duration: Double, distance: Double, swiping: Bool, recognizers: [String])
    /// A touch iOS had ended without telling us was still counted as down; cleared when the
    /// next finger landed (`age`: s since it began).
    case stale(age: Double)
}

public extension KeyboardViewDelegate {
    func keyboardView(_: KeyboardView, previewSwipe _: [String]?) {}
    func keyboardView(_: KeyboardView, diagnostic _: TouchDiagnostic) {}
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

    var keyViews: [[KeyCapView]] = []
    var activeTouches: [ObjectIdentifier: KeyCapView] = [:]
    /// Every finger down, to spot one whose end never reached us (`purgeEndedTouches`).
    var touchRecords: [ObjectIdentifier: TouchRecord] = [:]
    /// When the last word-delete tap played (`playWordDeleteTap`).
    var lastRepeatTap: TimeInterval = 0
    var repeatTimer: Timer?

    var repeatStart: TimeInterval = 0
    var repeatNextTick: TimeInterval = 0

    /// Settings from the container app (see `KeyboardSettings`), read on `viewWillAppear`.
    public var settings = KeyboardSettings.defaults {
        didSet {
            backspaceRepeat = BackspaceRepeat(settings: settings)
            trailView.apply(settings)
            if settings.symbolHintsShown != oldValue.symbolHintsShown {
                refreshLabels()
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
    var spaceDrag: SpaceDrag?

    var swipeTracking: SwipeTracking?
    /// TEMPORARY (swipe collection): how the last finished swipe was captured.
    public internal(set) var lastSwipeCapture: SwipeCapture?
    lazy var trailView = makeTrailView()
    /// Live previews under way off the main thread (`requestPreview`).
    var previews = PreviewQueue()
    /// Key actions and finished swipes on their way to the delegate (`send`, `drainOutbox`).
    var outbox = Outbox()
    /// Decode finished swipes off the main thread (the keyboard turns it on; tests that drive
    /// the view directly get their swipes at once).
    public var decodesInBackground = false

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

    /// Where the keys go: the full width, or the one-handed part of it.
    /// The narrowest the keys can be laid out with every key at least `minimumKeyWidth`.
    var minimumKeyAreaWidth: CGFloat {
        let fixedRows = keyViews.filter { !$0.contains(where: \.spec.isFlexible) }
        let units = fixedRows.map { $0.reduce(0) { $0 + $1.spec.width } }.max() ?? 10
        let count = CGFloat(fixedRows.map(\.count).max() ?? 10)
        return units * Self.minimumKeyWidth + (count - 1) * 6 + 2 * 3
    }

    var keyArea: CGRect {
        guard let side = effectiveOneHandedSide else {
            var maxWidth: CGFloat = switch padKeyWidth {
            case .compact: Self.padKeyAreaWidth
            case .split: Self.splitBlockWidth
            default: .infinity
            }
            if letterLayout.isGrid, currentLayer == .letters,
               bounds.width > 2 * bounds.height || padKeyWidth != nil
            {
                maxWidth = min(maxWidth, Self.landscapeGridMaxWidth)
            }
            if bounds.width > maxWidth {
                return CGRect(
                    x: ((bounds.width - maxWidth) / 2).rounded(),
                    y: 0,
                    width: maxWidth,
                    height: bounds.height
                )
            }
            return bounds
        }
        // The one-handed width, but never so narrow the keys get smaller than the minimum (on a
        // small phone, or with Dvorak's eleven-key row, it's wider than the setting).
        let width = min(bounds.width, max((bounds.width * settings.oneHandedWidth).rounded(), minimumKeyAreaWidth))
        return CGRect(x: side == .left ? 0 : bounds.width - width, y: 0, width: width, height: bounds.height)
    }

    /// One-handed only in portrait: landscape is wide and short enough for both thumbs. Never
    /// on the iPad, nor on the iPhone Duo's inner screen in either orientation (user,
    /// 2026-11-14: it's held in both hands; the outer screen keeps it).
    var effectiveOneHandedSide: Hand? {
        padKeyWidth != nil || isWideScreen || bounds.width > 3 * bounds.height || foldGap != nil ? nil : oneHandedSide
    }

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

    /// Two-thumb words on unsplit layouts (Keys → Two-thumb swiping; user, 2026-11-16). Split
    /// layouts always have them.
    var twoThumbsUnsplit: Bool {
        settings.usesTwoThumbs(isDuoOuterScreen: isDuoOuterScreen)
    }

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

    /// The iPad's own rows: full width, except the grid's letters (they keep their block).
    var usesPadRows: Bool {
        padKeyWidth == .fullWidth && !(currentLayer == .letters && letterLayout.isGrid)
    }

    /// The compact iPad keys' block: keys about as wide as on a big iPhone in landscape (iPad
    /// mini in portrait, 744 pt, is just under it and uses its full width).
    public static let padKeyAreaWidth: CGFloat = 760

    /// The split keyboard's two halves together: laid out like a big iPhone's keys in this
    /// width, then pulled apart to the screen's edges (`splitShift`).
    public static let splitBlockWidth: CGFloat = 480

    /// The split keyboard's halves: keys left of `mid` (in the block they're laid out in) move
    /// by `left`, the rest by `right`; the space bar spans the gap. Nil when not split.
    struct SplitShift {
        var mid: CGFloat
        var left: CGFloat
        var right: CGFloat

        /// Where a point on screen was in the block before the split: the path and keys the
        /// swipe model reads, so a split swipe looks like any other. A point in the gap
        /// is spread across the middle.
        func unsplit(_ x: CGFloat) -> CGFloat {
            let leftEnd = mid + left
            let rightStart = mid + right
            if x <= leftEnd {
                return x - left
            }
            if x >= rightStart {
                return x - right
            }
            return mid
        }
    }

    var splitShift: SplitShift?

    /// The iPhone Duo's fold when it's partly folded and crosses the keyboard: Apple's guidance
    /// is to keep content off it (HIG "Designing for iPhone Duo" → Reserved regions). The keys
    /// split around it like the iPad's split keyboard, so the halves stay where they were and
    /// only the middle moves (user, 2026-11-14). Nil when flat, closed, or not on a Duo.
    public var foldGap: CGRect? {
        if let testFoldGap {
            return testFoldGap
        }
        // Reserved regions (the Duo's fold) are iOS 27.1 and later; earlier there's no Duo.
        guard #available(iOS 27.1, *) else { return nil }
        let fold = reservedRegions(kind: .division).first { region in
            region.isActive && region.frame.intersects(bounds)
                && region.frame.height >= bounds.height / 2 && region.frame.width < bounds.width / 3
        }
        return fold.map { $0.frame.intersection(bounds) }
    }

    /// Tests stand in for the fold (the simulator's poses are set in Xcode's Device Hub).
    var testFoldGap: CGRect?

    /// Set after every key (`updateAutoShift`): only a change redraws, and only the keys that
    /// show it (item 19: reconfiguring every key each time showed in the trace, 2026-11-18).
    public var shiftState: ShiftState = .once {
        didSet {
            if shiftState != oldValue {
                refreshShiftLabels()
            }
        }
    }

    public init(theme: KeyboardTheme) {
        self.theme = theme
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
        KeyboardLayout.popupCharacters(for: character, layer: currentLayer, letters: letterLayout) != nil
    }

    public func setLayer(_ newLayer: KeyboardLayer) {
        guard newLayer != currentLayer else { return }
        currentLayer = newLayer
        rebuild()
    }

    private func rebuild() {
        keyViews.flatMap(\.self).forEach { $0.removeFromSuperview() }
        keyViews = KeyboardLayout.rows(
            for: currentLayer, showGlobe: showGlobe, mirrored: isMirrored, letters: letterLayout,
            pad: padKeyWidth == .fullWidth, dismissKey: hasDismissKey
        ).map { row in
            row.map { spec in
                let view = KeyCapView(spec: spec, theme: theme)
                addSubview(view)
                return view
            }
        }
        bringSubviewToFront(trailView)
        refreshLabels()
        setNeedsLayout()
    }

    /// The letter keys and the shift key, the only keys whose look depends on shift.
    private func refreshShiftLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        for key in keyViews.joined() {
            switch key.spec.action {
            case .character, .shift:
                key.configure(shift: effectiveShift)
            default:
                break
            }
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
