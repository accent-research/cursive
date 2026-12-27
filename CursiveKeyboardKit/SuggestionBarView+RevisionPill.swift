import UIKit

/// Non-modal leading revision pill beside the three main suggestion slots (`T1.5`), allowing
/// retroactive tap and swipe pair revisions to be transparently reverted with one tap without
/// hijacking live predictions, typing suggestions, or swipe alternatives.
extension SuggestionBarView {
    public var revisionPillTitle: String? {
        revisionPill.isHidden ? nil : revisionPill.attributedTitle(for: .normal)?.string
    }

    func setUpRevisionPill() {
        revisionPill.accessibilityIdentifier = "revisionPill"
        revisionPill.titleLabel?.adjustsFontSizeToFitWidth = true
        revisionPill.titleLabel?.minimumScaleFactor = 0.65
        revisionPill.titleLabel?.lineBreakMode = .byClipping
        revisionPill.layer.cornerCurve = .continuous
        revisionPill.isHidden = true
        revisionPill.addAction(UIAction { [weak self] _ in
            _ = self?.tapRevisionPill()
        }, for: .touchUpInside)
        addSubview(revisionPill)
    }

    public func showRevisionPill(_ action: Action?) {
        revisionPillAction = action
        revisionPill.isHidden = action == nil
        styleRevisionPill()
        setNeedsLayout()
        if bounds.width > 0 {
            layoutIfNeeded()
        }
    }

    @discardableResult
    public func tapRevisionPill() -> Bool {
        guard !revisionPill.isHidden, let action = revisionPillAction else { return false }
        showRevisionPill(nil)
        action.handler()
        return true
    }

    func pillFont() -> UIFont {
        let weight: UIFont.Weight = traitCollection.legibilityWeight == .bold ? .bold : .semibold
        let scaled = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 13, compatibleWith: traitCollection)
        return .systemFont(ofSize: min(max(scaled, 12), 17), weight: weight)
    }

    func styleRevisionPill() {
        if let action = revisionPillAction {
            revisionPill.backgroundColor = theme.keyFill.withAlphaComponent(0.92)
            revisionPill.layer.borderWidth = showsButtonShapes ? 1.5 : 1.0
            revisionPill.layer.borderColor = theme.barText.withAlphaComponent(showsButtonShapes ? 0.55 : 0.25).cgColor
            let underline = KeyAccessibility.barUnderlineStyle(
                isInteractive: true, isCurrent: false,
                showsButtonShapes: showsButtonShapes, differentiatesWithoutColor: false
            )
            let title = KeyAccessibility.barAttributedTitle(
                action.title, font: pillFont(), color: theme.keyText, underlineStyle: underline
            )
            revisionPill.setAttributedTitle(title, for: .normal)
            revisionPill.accessibilityLabel = action.title
            revisionPill.accessibilityUserInputLabels = [action.title]
        } else {
            revisionPill.setAttributedTitle(nil, for: .normal)
            revisionPill.accessibilityLabel = nil
            revisionPill.accessibilityUserInputLabels = []
        }
    }

    func layoutRevisionPillAndScroll() {
        guard !revisionPill.isHidden, bounds.width > 0 else {
            scroll.frame = bounds
            return
        }
        let textWidth = revisionPill.attributedTitle(for: .normal)?.size().width ?? 60
        let maxPill = max(min(bounds.width * 0.40, 148), min(bounds.width * 0.45, 76))
        let pillWidth = min(max(ceil(textWidth) + 20, 64), maxPill)
        let pillHeight = max(bounds.height - 12, 0)
        revisionPill.layer.cornerRadius = pillHeight * 0.5
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            revisionPill.frame = CGRect(
                x: bounds.width - pillWidth - 6, y: 6, width: pillWidth, height: pillHeight
            )
            scroll.frame = CGRect(
                x: 0, y: 0, width: max(bounds.width - pillWidth - 10, 0), height: bounds.height
            )
        } else {
            revisionPill.frame = CGRect(x: 6, y: 6, width: pillWidth, height: pillHeight)
            scroll.frame = CGRect(
                x: pillWidth + 10, y: 0, width: max(bounds.width - pillWidth - 10, 0), height: bounds.height
            )
        }
    }
}
