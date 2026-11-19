import UIKit

/// The suggestions bar across the top of the keyboard: three equal slots separated by thin
/// lines. The centre slot shows the word in the text (bold); the side slots show alternatives
/// the user can tap.
public final class SuggestionBarView: UIView {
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

    private var shown = Shown.slots([], preview: false)
    private var buttons: [UIButton] = []
    private var separators: [UIView] = []
    private var words: [String?] = Array(repeating: nil, count: SwipeSuggestions.slotCount)
    private var actions: [Action?] = Array(repeating: nil, count: SwipeSuggestions.slotCount)

    public init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        for index in 0 ..< SwipeSuggestions.slotCount {
            let button = UIButton(type: .custom)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.titleLabel?.lineBreakMode = .byClipping
            button.accessibilityIdentifier = "suggestion\(index)"
            button.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
            press.minimumPressDuration = 0.5
            button.addGestureRecognizer(press)
            addSubview(button)
            buttons.append(button)
        }
        for _ in 1 ..< SwipeSuggestions.slotCount {
            let line = UIView()
            line.backgroundColor = theme.barText.withAlphaComponent(0.25)
            addSubview(line)
            separators.append(line)
        }
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// What each slot shows, for tests (quotes included).
    var shownTitles: [String?] {
        buttons.map { $0.attributedTitle(for: .normal)?.string }
    }

    /// Shows the suggestions' slots, or clears the bar.
    public func show(_ suggestions: SwipeSuggestions?) {
        show(slots: suggestions?.slots ?? Array(repeating: nil, count: SwipeSuggestions.slotCount))
    }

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

    /// Shows buttons (one per slot, nil for an empty slot) instead of words.
    public func showActions(_ newActions: [Action?]) {
        shown = .actions(newActions)
        for (index, button) in buttons.enumerated() {
            let action = index < newActions.count ? newActions[index] : nil
            words[index] = nil
            actions[index] = action
            let color: UIColor = switch action?.style {
            case .destructive: .systemRed
            case .done: theme.barText
            default: theme.keyText
            }
            button.setAttributedTitle(action.map {
                NSAttributedString(string: $0.title, attributes: [
                    .font: UIFont.systemFont(ofSize: 17, weight: $0.style == .done ? .regular : .semibold),
                    .foregroundColor: color,
                ])
            }, for: .normal)
            button.isEnabled = action != nil && action?.style != .done
            button.accessibilityLabel = action?.title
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
        for (index, button) in buttons.enumerated() {
            let slot = index < slots.count ? slots[index] : nil
            words[index] = slot?.word
            actions[index] = nil
            let weight: UIFont.Weight = slot?.isCurrent == true ? .semibold : .regular
            button.setAttributedTitle(slot.map {
                NSAttributedString(string: $0.isQuoted ? "“\($0.word)”" : $0.word, attributes: [
                    .font: UIFont.systemFont(ofSize: 17, weight: weight),
                    .foregroundColor: preview ? theme.barText.withAlphaComponent(0.5)
                        : $0.isCurrent ? theme.keyText : theme.barText,
                ])
            }, for: .normal)
            button.isEnabled = slot != nil && !preview
            button.accessibilityLabel = slot?.word
        }
        separators.forEach { $0.isHidden = slots.allSatisfy { $0 == nil } }
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width / CGFloat(buttons.count)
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
    }

    private func select(_ index: Int) {
        if let action = actions[index] {
            action.handler()
        } else if let word = words[index] {
            onSelect?(word)
        }
    }

    @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let button = gesture.view as? UIButton,
              let index = buttons.firstIndex(of: button), let word = words[index]
        else { return }
        onLongPress?(word)
    }
}
