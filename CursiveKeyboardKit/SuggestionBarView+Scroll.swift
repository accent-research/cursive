import UIKit

extension SuggestionBarView {
    /// Shows buttons (one per slot, nil for an empty slot) instead of words.
    public func showActions(_ newActions: [Action?], keepRevisionPill: Bool = false) {
        if !keepRevisionPill {
            showRevisionPill(nil)
        }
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
            case .done, .prediction: theme.barText
            default: theme.keyText
            }
            let weight: UIFont.Weight = switch action?.style {
            case .done, .prediction: .regular
            default: .semibold
            }
            button.setAttributedTitle(action.map {
                let underline = KeyAccessibility.barUnderlineStyle(
                    isInteractive: $0.style != .done, isCurrent: false,
                    showsButtonShapes: showsButtonShapes, differentiatesWithoutColor: differentiatesWithoutColor
                )
                return KeyAccessibility.barAttributedTitle(
                    $0.title, font: barFont(weight: weight),
                    color: color, underlineStyle: underline
                )
            }, for: .normal)
            button.isEnabled = action != nil && action?.style != .done
            button.accessibilityLabel = action?.title
            button.accessibilityValue = nil
            button.accessibilityUserInputLabels = action.map { [$0.title] } ?? []
            button.accessibilityCustomActions = nil
        }
        let populated = newActions.prefix(slotsInUse).reduce(0) { $0 + ($1 == nil ? 0 : 1) }
        for (index, line) in separators.enumerated() {
            line.isHidden = populated <= 1 || index + 1 >= slotsInUse
        }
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

    func barFont(weight: UIFont.Weight) -> UIFont {
        let effectiveWeight: UIFont.Weight = if traitCollection.legibilityWeight == .bold {
            weight == .semibold ? .bold : .medium
        } else {
            weight
        }
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traitCollection)
        return .systemFont(ofSize: min(max(scaled, 15), 22), weight: effectiveWeight)
    }

    func redrawShown() {
        styleRevisionPill()
        switch shown {
        case let .slots(slots, preview): show(slots: slots, preview: preview)
        case let .actions(actions): showActions(actions, keepRevisionPill: !revisionPill.isHidden)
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

    func select(_ index: Int) {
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
    public static func hideEdgeEffects(_ scrollView: UIScrollView) {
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
