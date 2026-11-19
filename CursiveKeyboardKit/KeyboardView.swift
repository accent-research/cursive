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
}

public extension KeyboardViewDelegate {
    func keyboardView(_: KeyboardView, previewSwipe _: [String]?) {}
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
            backgroundColor = theme.background
            trailView.color = theme.swipeTrail
            updateOneHandedButtons()
            keyViews.flatMap(\.self).forEach { $0.theme = theme }
        }
    }

    var keyViews: [[KeyCapView]] = []
    var activeTouches: [ObjectIdentifier: KeyCapView] = [:]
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

    /// Height of the bar above the keys (suggestions; pop-ups may cover it).
    public static let topBarHeight: CGFloat = 40

    /// The whole keyboard's height, top bar included. Landscape is shorter, like the
    /// system keyboard.
    /// `scale` is the user's keyboard height (`KeyboardSettings.keyboardHeight`): it scales
    /// the key rows, not the suggestions bar. A fraction of each device's usual height, so it
    /// carries over to other screen sizes.
    /// `isPad`: the iPad's full-width keyboard (not its floating one), a little taller in
    /// both orientations, like the system keyboard.
    public static func preferredHeight(
        isLandscape: Bool, layout: LetterLayout = .qwerty, scale: Double = 1, isPad: Bool = false,
        isSplit: Bool = false
    ) -> CGFloat {
        // The grid layouts have five letter rows: taller, so keys stay a usable size (user,
        // 2026-11-13: not too tall, the grid is meant for one hand).
        let base: CGFloat = if isPad, !isSplit {
            layout.isGrid ? 380 : 310
        } else {
            layout.isGrid ? (isLandscape ? 230 : 320) : (isLandscape ? 200 : 270)
        }
        // Never so short that a row of keys gets thinner than `minimumKeyHeight` (the grid's six
        // rows in landscape at the smallest height did, 2026-11-13).
        let rows: CGFloat = layout.isGrid ? 6 : 4
        let keys = max(((base - topBarHeight) * CGFloat(scale)).rounded(), rows * (minimumKeyHeight + 8))
        return topBarHeight + keys
    }

    /// The smallest keys the layout makes: a floor against squeezed layouts (small phones,
    /// narrow one-handed keyboards, short keyboards), not a comfort target.
    public static let minimumKeyWidth: CGFloat = 24
    public static let minimumKeyHeight: CGFloat = 24

    /// The grid layouts in landscape keep their keys to a block in the middle rather than
    /// stretching eight columns across the whole screen.
    static let landscapeGridMaxWidth: CGFloat = 560

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = theme.background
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

    override public func layoutSubviews() {
        super.layoutSubviews()
        trailView.frame = bounds
        let area = keyArea
        layoutOneHandedButtons(beside: area)
        let hGap: CGFloat = 6
        // Tighter rows when short (landscape), so keys stay a usable height.
        let vGap: CGFloat = bounds.height < 200 ? 8 : 11
        let sideInset: CGFloat = 3
        let rowCount = CGFloat(keyViews.count)
        guard rowCount > 0 else { return }
        let rowHeight = (bounds.height - vGap * rowCount) / rowCount
        // Unit width is set by the widest row (the 10-key top row).
        // Rows with flexible keys fit themselves to the others, so they don't count.
        let fixedRows = keyViews.filter { !$0.contains(where: \.spec.isFlexible) }
        let maxUnits = fixedRows.map { $0.reduce(0) { $0 + $1.spec.width } }.max() ?? 10
        let maxCount = CGFloat(fixedRows.map(\.count).max() ?? 10)
        let unit = (area.width - 2 * sideInset - hGap * (maxCount - 1)) / maxUnits

        // Rows with flexible keys span the same width as the letters layer's shift row (keys
        // may be narrower than letters, down to three quarters: the math row has eight), so
        // their end keys line up with shift and backspace.
        let shiftRow = KeyboardLayout.rows(for: .letters, showGlobe: false, pad: usesPadRows)[2]
        let shiftRowWidth = shiftRow.reduce(0) { $0 + $1.width } * unit
            + hGap * CGFloat(shiftRow.count - 1)

        for (rowIndex, row) in keyViews.enumerated() {
            let gaps = hGap * CGFloat(row.count - 1)
            let fixedUnits = row.filter { !$0.spec.isFlexible }.reduce(0) { $0 + $1.spec.width }
            let flexibleCount = CGFloat(row.count(where: \.spec.isFlexible))
            var flexibleWidth: CGFloat = 0
            var rowWidth = fixedUnits * unit + gaps
            var stretch: CGFloat = 1
            if flexibleCount > 0 {
                // The iPad's rows all span the full width (`KeyboardLayout.padRows`).
                let span = usesPadRows ? area.width - 2 * sideInset : shiftRowWidth
                flexibleWidth = max(unit * 0.75, (span - fixedUnits * unit - gaps) / flexibleCount)
                rowWidth += flexibleWidth * flexibleCount
            } else if rowIndex == keyViews.count - 1 || usesPadRows {
                // The bottom row always spans the full width, and on the iPad every row does
                // (rows with fewer keys have fewer gaps, so their keys widen a little).
                let target = area.width - 2 * sideInset
                stretch = (target - gaps) / (fixedUnits * unit)
                rowWidth = target
            }
            var x = area.minX + (area.width - rowWidth) / 2
            let y = vGap / 2 + CGFloat(rowIndex) * (rowHeight + vGap)
            for key in row {
                let width = key.spec.isFlexible ? flexibleWidth : key.spec.width * unit * stretch
                key.frame = CGRect(x: x, y: y, width: width, height: rowHeight)
                x += width + hGap
            }
        }
        splitKeys(area: area)
    }

    /// Pulls the split keyboard's halves to the screen's edges: each key by its centre, the
    /// space bar stretched across the gap. On a row with an
    /// odd number of letters the middle one goes left ("g" in a s d f g | h j k l, as on
    /// Apple's split keyboard).
    private func splitKeys(area: CGRect) {
        // The split keyboard puts the fold in its gap; otherwise the keys just step off it.
        if padKeyWidth != .split, let fold = foldGap {
            splitShift = nil
            clearFold(fold)
            return
        }
        guard padKeyWidth == .split, bounds.width > area.width + 1 else {
            splitShift = nil
            return
        }
        let shift = SplitShift(mid: area.midX, left: bounds.minX - area.minX, right: bounds.maxX - area.maxX)
        splitShift = shift
        for key in keyViews.joined() {
            var frame = key.frame
            if key.spec.action == .space {
                frame.size.width += shift.right - shift.left
                frame.origin.x += shift.left
            } else {
                frame.origin.x += frame.midX <= shift.mid + 1 ? shift.left : shift.right
            }
            key.frame = frame
        }
    }

    /// The iPhone Duo partly folded: each half of every row is squeezed towards its edge so no
    /// key sits on the fold (a few percent narrower; the space bar still spans it). A middle
    /// key straddling the centre goes to the side its centre is on, trimmed at the fold. The
    /// swipe model reads keys and path where they are on screen, so nothing else changes.
    private func clearFold(_ fold: CGRect) {
        let mid = bounds.midX
        let leftScale = fold.minX / mid
        let rightScale = (bounds.maxX - fold.maxX) / (bounds.maxX - mid)
        func left(_ x: CGFloat) -> CGFloat {
            min(x, mid) * leftScale
        }
        func right(_ x: CGFloat) -> CGFloat {
            fold.maxX + (max(x, mid) - mid) * rightScale
        }
        for key in keyViews.joined() {
            let frame = key.frame
            let (minX, maxX): (CGFloat, CGFloat) = if key.spec.action == .space {
                (left(frame.minX), right(frame.maxX))
            } else if frame.midX <= mid + 1 {
                (left(frame.minX), left(frame.maxX))
            } else {
                (right(frame.minX), right(frame.maxX))
            }
            key.frame = CGRect(x: minX, y: frame.minY, width: maxX - minX, height: frame.height)
        }
    }

    // MARK: - Touch handling

    /// How far a finger may drift and still count as holding still.
    static let holdSlop: CGFloat = 10

    /// The key whose (gap-expanded) area contains the point, else the nearest key center.
    /// Nil beside the one-handed keyboard (that strip has its own buttons).
    func key(at point: CGPoint) -> KeyCapView? {
        let all = keyViews.flatMap(\.self)
        if splitShift != nil {
            // Split: the keys or nothing (the gap between the halves types nothing).
            return all.first { $0.frame.insetBy(dx: -3, dy: -6).contains(point) }
        }
        let area = keyArea
        guard point.x >= area.minX - 6, point.x <= area.maxX + 6 else { return nil }
        if let hit = all.first(where: { $0.frame.insetBy(dx: -3, dy: -6).contains(point) }) {
            return hit
        }
        return all.min { lhs, rhs in
            distanceSquared(lhs.center, point) < distanceSquared(rhs.center, point)
        }
    }

    override public func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Long presses only count for a finger that lands on an otherwise untouched keyboard,
        // so a pop-up never opens mid-typing or mid-swipe. Any new finger cancels a pending one.
        let keyboardWasIdle = activeTouches.isEmpty && touches.count == 1
        // Split keyboard: a thumb on the other half may continue the word under way (unsplit
        // ones too, with Keys → Two-thumb swiping).
        if touches.count == 1, let touch = touches.first, joinSwipe(touch) {
            return
        }
        cancelHold()
        // Likewise a new finger ends a would-be swipe (a swipe already under way carries on).
        if swipeTracking?.isSwiping == false {
            swipeTracking = nil
        }
        for touch in touches {
            let point = touch.location(in: self)
            guard let key = key(at: point) else { continue }
            let id = ObjectIdentifier(touch)
            activeTouches[id] = key
            key.isPressed = true
            UIDevice.current.playInputClick()
            // Once per finger landing, so a swipe taps once at its start, not on every key it
            // crosses.
            if settings.keyHapticsEnabled {
                AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
            }
            switch key.spec.action {
            case .backspace:
                trigger(.backspace)
                startRepeat()
            case .nextKeyboard:
                if let event {
                    delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                }
            case .space:
                spaceDrag = SpaceDrag(touch: id, anchor: point, last: point)
                if keyboardWasIdle {
                    startHold(touch: id, at: point)
                }
            case .emoji:
                if keyboardWasIdle {
                    startHold(touch: id, at: point)
                }
            case let .character(char):
                if keyboardWasIdle, holdOpensPopup(for: char) {
                    startHold(touch: id, at: point)
                }
                if keyboardWasIdle, currentLayer == .letters {
                    beginSwipeTracking(touch, on: key)
                }
            default:
                break
            }
        }
    }

    override public func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A tap tracks the key under the finger, so sliding off a key before lifting types the
        // key you end on, until the finger has gone far enough to count as a swipe.
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            if let hold = holdCandidate, hold.touch == id,
               distanceSquared(point, hold.origin) > Self.holdSlop * Self.holdSlop
            {
                cancelHold()
            }
            if popupTouch == id {
                updateHeld(at: point)
                continue
            }
            if spaceDrag?.touch == id {
                updateSpaceDrag(to: point)
                continue
            }
            if swipeTracking?.others[id] != nil || swipeTracking?.pendingJoin?.id == id {
                trackOtherThumb(touch, with: event)
                if swipeTracking?.isSwiping == true {
                    continue
                }
            }
            if swipeTracking?.touch == id, swipeTracking?.isTouchDown == true, trackSwipe(touch, with: event) {
                continue
            }
            if activeTouches[id]?.spec.action == .nextKeyboard, let event {
                delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                continue
            }
            guard let current = activeTouches[id], current.spec.action != .backspace,
                  current.spec.action != .nextKeyboard,
                  let key = key(at: point), key !== current else { continue }
            if holdCandidate?.touch == id {
                cancelHold()
            }
            current.isPressed = false
            key.isPressed = true
            activeTouches[id] = key
        }
    }

    override public func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if holdCandidate?.touch == id {
                cancelHold()
            }
            if liftThumb(touch) {
                continue
            }
            if let tracking = swipeTracking, tracking.touch == id {
                swipeTracking = nil
                if tracking.isSwiping {
                    activeTouches.removeValue(forKey: id)?.isPressed = false
                    finishSwipe(tracking, lastTouch: touch)
                    continue
                }
            }
            guard let key = activeTouches.removeValue(forKey: id) else { continue }
            key.isPressed = false
            if popupTouch == id {
                let choice = releaseHeld(at: touch.location(in: self))
                dismissPopup()
                if let choice {
                    trigger(.character(choice))
                }
                continue
            }
            if let drag = spaceDrag, drag.touch == id {
                spaceDrag = nil
                if drag.isMovingCursor {
                    setCursorMode(false)
                    continue
                }
            }
            switch key.spec.action {
            case .backspace:
                stopRepeat()
            case .nextKeyboard:
                // The system input-mode list wants every touch phase (tap switches, hold shows the list).
                if let event {
                    delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                }
            default:
                trigger(key.spec.action)
            }
        }
    }

    override public func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent?) {
        for touch in touches {
            activeTouches.removeValue(forKey: ObjectIdentifier(touch))?.isPressed = false
        }
        stopRepeat()
        cancelHold()
        dismissPopup()
        endPreviews()
        if swipeTracking?.previewed == true {
            delegate?.keyboardView(self, previewSwipe: nil)
        }
        swipeTracking = nil
        trailView.clear()
        if spaceDrag?.isMovingCursor == true {
            setCursorMode(false)
        }
        spaceDrag = nil
    }
}
