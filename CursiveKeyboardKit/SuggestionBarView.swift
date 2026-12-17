import UIKit

/// The suggestions bar across the top of the keyboard: three equal slots separated by thin
/// lines. The centre slot shows the word in the text (bold); the side slots show alternatives
/// the user can tap. After a swipe, more alternatives follow on the right: the bar scrolls
/// sideways to them, slot by slot (user, 2026-11-19). With more to come the slots narrow a
/// little so the next word peeks in at the right edge, and the first time ever the bar nudges
/// left and back to show it moves.
public final class SuggestionBarView: UIView, UIScrollViewDelegate {
    /// Called with the tapped slot's word.
    public var onSelect: ((String) -> Void)?
    /// Called with a long-pressed slot's word (not while actions are shown).
    public var onLongPress: ((String) -> Void)?

    /// A button shown in place of words (e.g. "Add “teh”", or Forget / Cancel).
    public struct Action {
        public var title: String
        public var style: ActionStyle
        public var handler: () -> Void

        public init(title: String, style: ActionStyle = .normal, handler: @escaping () -> Void) {
            self.title = title
            self.style = style
            self.handler = handler
        }
    }

    public enum ActionStyle {
        case normal, destructive, done
    }

    public var theme: KeyboardTheme {
        didSet {
            guard theme != oldValue else { return }
            separators.forEach { $0.backgroundColor = theme.barText.withAlphaComponent(0.25) }
            switch shown {
            case let .slots(slots, preview): show(slots: slots, preview: preview)
            case let .actions(actions): showActions(actions)
            }
        }
    }

    /// What the bar shows, to draw it again in a new theme.
    private enum Shown {
        case slots([SwipeSuggestions.Slot?], preview: Bool)
        case actions([Action?])
    }

    /// Draws underlines on interactive suggestion/action buttons when Button Shapes is enabled.
    public var showsButtonShapes = false {
        didSet { if showsButtonShapes != oldValue { redrawShown() } }
    }

    /// Marks the active center suggestion without relying on color contrast alone.
    public var differentiatesWithoutColor = false {
        didSet { if differentiatesWithoutColor != oldValue { redrawShown() } }
    }

    /// Suppresses the scroll-hint nudge animation when Reduce Motion is enabled.
    public var reducesMotion = false

    private var shown = Shown.slots([], preview: false)
    private(set) var buttons: [UIButton] = []
    private var separators: [UIView] = []
    private var words: [String?] = Array(repeating: nil, count: SuggestionBarView.maxSlots)
    private var actions: [Action?] = Array(repeating: nil, count: SuggestionBarView.maxSlots)
    /// The slots in use: three, or more after a swipe with more alternatives.
    private(set) var slotsInUse = SwipeSuggestions.slotCount
    let scroll = BarScrollView()

    /// Three slots and as many more as a swipe can bring (`SwipeDecoderEngine.resultLimit`).
    static let maxSlots = 12

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.delaysContentTouches = false
        scroll.canCancelContentTouches = true
        scroll.decelerationRate = .fast
        Self.hideEdgeEffects(scroll)
        scroll.delegate = self
        scroll.accessibilityIdentifier = "suggestionScroll"
        addSubview(scroll)
        registerForTraitChanges(
            [UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]
        ) { (bar: Self, _) in
            bar.redrawShown()
        }
        for index in 0 ..< Self.maxSlots {
            let button = UIButton(type: .custom)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.titleLabel?.lineBreakMode = .byClipping
            button.accessibilityIdentifier = "suggestion\(index)"
            button.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
            press.minimumPressDuration = 0.5
            button.addGestureRecognizer(press)
            button.isHidden = index >= SwipeSuggestions.slotCount
            scroll.addSubview(button)
            buttons.append(button)
        }
        for _ in 1 ..< Self.maxSlots {
            let line = UIView()
            line.backgroundColor = theme.barText.withAlphaComponent(0.25)
            scroll.addSubview(line)
            separators.append(line)
        }
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// What the three slots in view at rest show, for tests (quotes included).
    var shownTitles: [String?] {
        buttons.prefix(SwipeSuggestions.slotCount).map { $0.attributedTitle(for: .normal)?.string }
    }

    /// Every slot in use, the ones scrolled to included.
    var allTitles: [String?] {
        buttons.prefix(slotsInUse).map { $0.attributedTitle(for: .normal)?.string }
    }

    /// Shows the suggestions' slots and, scrolled to on the right, their other alternatives;
    /// or clears the bar.
    public func show(_ suggestions: SwipeSuggestions?) {
        guard let suggestions else {
            show(slots: Array(repeating: nil, count: SwipeSuggestions.slotCount))
            return
        }
        show(slots: suggestions.slots + suggestions.moreSlots.map(Optional.some))
        if wantsScrollHint, slotsInUse > SwipeSuggestions.slotCount {
            wantsScrollHint = false
            onScrollHintShown?()
            nudge()
        }
    }

    /// Set by the keyboard until the hint has been shown once (`onScrollHintShown`): the next
    /// time there are more words than slots, the bar slides a little way left and back.
    public var wantsScrollHint = false
    public var onScrollHintShown: (() -> Void)?

    /// Shows a swipe still under way (live preview): its words greyed out and not tappable,
    /// so they don't read as buttons.
    public func showPreview(_ suggestions: SwipeSuggestions) {
        show(slots: suggestions.slots, preview: true)
    }

    /// Shows next-word predictions (best first), the best in the middle like the system bar.
    public func showPredictions(_ predictions: [String]) {
        let order = [1, 0, 2]
        show(slots: order.map { index in
            index < predictions.count ? SwipeSuggestions.Slot(word: predictions[index], isCurrent: false) : nil
        })
    }

    /// Shows words to pick (best first, the best in the middle), any beyond three scrolled to.
    public func showWords(_ words: [String]) {
        let slot = { (index: Int) in
            index < words.count ? SwipeSuggestions.Slot(word: words[index], isCurrent: false) : nil
        }
        show(slots: [slot(1), slot(0), slot(2)] + words.dropFirst(3).map { .init(word: $0, isCurrent: false) })
    }

    /// Shows buttons (one per slot, nil for an empty slot) instead of words.
    public func showActions(_ newActions: [Action?]) {
        shown = .actions(newActions)
        let previous = slotsInUse
        setSlotsInUse(SwipeSuggestions.slotCount)
        for index in 0 ..< max(previous, slotsInUse) {
            let button = buttons[index]
            let action = index < newActions.count ? newActions[index] : nil
            words[index] = nil
            actions[index] = action
            let color: UIColor = switch action?.style {
            case .destructive: .systemRed
            case .done: theme.barText
            default: theme.keyText
            }
            button.setAttributedTitle(action.map {
                let underline = KeyAccessibility.barUnderlineStyle(
                    isInteractive: $0.style != .done, isCurrent: false,
                    showsButtonShapes: showsButtonShapes, differentiatesWithoutColor: differentiatesWithoutColor
                )
                return KeyAccessibility.barAttributedTitle(
                    $0.title, font: barFont(weight: $0.style == .done ? .regular : .semibold),
                    color: color, underlineStyle: underline
                )
            }, for: .normal)
            button.isEnabled = action != nil && action?.style != .done
            button.accessibilityLabel = action?.title
            button.accessibilityValue = nil
            button.accessibilityUserInputLabels = action.map { [$0.title] } ?? []
            button.accessibilityCustomActions = nil
        }
        separators.forEach { $0.isHidden = true }
    }

    /// Shows the word being typed in the middle and suggestions for it on either side. A word
    /// the dictionaries don't know is shown in quotes, like the system keyboard, so a plain
    /// word in the middle means it's a real word (user, 2026-11-14). Tapping it still gives
    /// the word without quotes.
    public func showTyping(_ typed: String, suggestions: [String], isKnown: Bool = true) {
        show(slots: [
            suggestions.first.map { SwipeSuggestions.Slot(word: $0, isCurrent: false) },
            SwipeSuggestions.Slot(word: typed, isCurrent: true, isQuoted: !isKnown),
            suggestions.dropFirst().first.map { SwipeSuggestions.Slot(word: $0, isCurrent: false) },
        ])
    }

    private func show(slots: [SwipeSuggestions.Slot?], preview: Bool = false) {
        shown = .slots(slots, preview: preview)
        let previous = slotsInUse
        setSlotsInUse(min(max(slots.count, SwipeSuggestions.slotCount), Self.maxSlots))
        // Only the slots in use now or just before: the rest are hidden and stay as they were
        // (item 19, 2026-11-19: every live preview redrew all twelve).
        for index in 0 ..< max(previous, slotsInUse) {
            let button = buttons[index]
            let slot = index < slots.count ? slots[index] : nil
            words[index] = slot?.word
            actions[index] = nil
            let weight: UIFont.Weight = slot?.isCurrent == true ? .semibold : .regular
            button.setAttributedTitle(slot.map {
                let color = preview ? theme.barText.withAlphaComponent(0.5)
                    : $0.isCurrent ? theme.keyText : theme.barText
                let underline = KeyAccessibility.barUnderlineStyle(
                    isInteractive: !preview, isCurrent: $0.isCurrent,
                    showsButtonShapes: showsButtonShapes, differentiatesWithoutColor: differentiatesWithoutColor
                )
                return KeyAccessibility.barAttributedTitle(
                    $0.isQuoted ? "“\($0.word)”" : $0.word,
                    font: barFont(weight: weight), color: color, underlineStyle: underline
                )
            }, for: .normal)
            button.isEnabled = slot != nil && !preview
            button.accessibilityLabel = slot?.word
            button.accessibilityValue = (!preview && slot?.isCurrent == true) ? "Current word" : nil
            if let slot, !preview {
                button.accessibilityUserInputLabels = [slot.word, "Suggestion \(index + 1)"]
                button.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: "Word options") { [weak self] _ in
                        guard let self, let word = words[index] else { return false }
                        onLongPress?(word)
                        return true
                    },
                ]
            } else {
                button.accessibilityUserInputLabels = []
                button.accessibilityCustomActions = nil
            }
        }
        let empty = slots.allSatisfy { $0 == nil }
        for (index, line) in separators.enumerated() {
            line.isHidden = empty || index + 1 >= slotsInUse
        }
    }

    /// How many slots fit across the bar: three, or a little more when there are more words,
    /// so the next one peeks in at the right edge.
    static let peekSlots: CGFloat = 3.4

    /// One slot's width.
    var slotWidth: CGFloat {
        bounds.width / (slotsInUse > SwipeSuggestions.slotCount ? Self.peekSlots : CGFloat(SwipeSuggestions.slotCount))
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let width = slotWidth
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
        }
        let lineHeight = bounds.height * 0.5
        for (index, line) in separators.enumerated() {
            let scale = traitCollection.displayScale
            line.frame = CGRect(
                x: CGFloat(index + 1) * width, y: (bounds.height - lineHeight) / 2,
                width: 1 / max(scale, 1), height: lineHeight
            )
        }
        scroll.contentSize = CGSize(width: width * CGFloat(slotsInUse), height: bounds.height)
    }

    @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let button = gesture.view as? UIButton,
              let index = buttons.firstIndex(of: button), let word = words[index]
        else { return }
        onLongPress?(word)
    }
}

extension SuggestionBarView {
    private func barFont(weight: UIFont.Weight) -> UIFont {
        let effectiveWeight: UIFont.Weight = if traitCollection.legibilityWeight == .bold {
            weight == .semibold ? .bold : .medium
        } else {
            weight
        }
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traitCollection)
        return .systemFont(ofSize: min(max(scaled, 15), 22), weight: effectiveWeight)
    }

    private func redrawShown() {
        switch shown {
        case let .slots(slots, preview): show(slots: slots, preview: preview)
        case let .actions(actions): showActions(actions)
        }
    }

    func nudge() {
        guard !reducesMotion, !UIAccessibility.isReduceMotionEnabled else { return }
        let distance = slotWidth * 0.6
        UIView.animate(withDuration: 0.35, delay: 0.4, options: [.curveEaseOut, .allowUserInteraction]) {
            self.scroll.contentOffset.x = distance
        } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 0.1, options: [.curveEaseInOut, .allowUserInteraction]) {
                self.scroll.contentOffset.x = 0
            }
        }
    }

    /// Uses `count` slots: the scrollable width, back at the start for each new set of words.
    /// Lays out again only when the count changes.
    private func setSlotsInUse(_ count: Int) {
        if scroll.contentOffset != .zero {
            scroll.contentOffset = .zero
        }
        guard count != slotsInUse else { return }
        slotsInUse = count
        for (index, button) in buttons.enumerated() {
            button.isHidden = index >= count
        }
        setNeedsLayout()
    }

    /// Whether more slots lie to the right.
    var hasMoreToTheRight: Bool {
        scroll.contentOffset.x + scroll.bounds.width < scroll.contentSize.width - 1
    }

    /// Lands on a slot boundary, so a word is never cut in half at rest.
    public func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity _: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let width = slotWidth
        guard width > 0 else { return }
        let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        targetContentOffset.pointee.x = min(maxX, (targetContentOffset.pointee.x / width).rounded() * width)
    }

    private func select(_ index: Int) {
        if let action = actions[index] {
            action.handler()
        } else if let word = words[index] {
            onSelect?(word)
        }
    }

    @discardableResult
    func tapAction(at index: Int) -> Bool {
        guard actions.indices.contains(index), let action = actions[index], action.style != .done else { return false }
        action.handler()
        return true
    }

    /// iOS 26 softens a scroll view's edges ("scroll edge effects"); in a 40-pt bar that's all
    /// edge, and the words came out frosted (user's screenshot, 2026-11-19). The keyboard's
    /// scroll views turn them off.
    /// (iOS 18 has no edge effects.)
    public static func hideEdgeEffects(_ scrollView: UIScrollView) {
        guard #available(iOS 26.0, *) else { return }
        for effect in [
            scrollView.topEdgeEffect, scrollView.bottomEdgeEffect, scrollView.leftEdgeEffect,
            scrollView.rightEdgeEffect,
        ] {
            effect.isHidden = true
        }
    }
}

/// The bar's scroll view. Every slot is a button, and a scroll view doesn't take a touch away
/// from a button by default, so a drag never scrolled (user report, 2026-11-19): here a drag
/// that starts on a slot scrolls, and a tap still picks the word.
final class BarScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIControl ? true : super.touchesShouldCancel(in: view)
    }
}
