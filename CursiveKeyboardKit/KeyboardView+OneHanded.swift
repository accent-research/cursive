import UIKit

/// The one-handed keyboard's strip: the keys narrow toward one hand (`KeyboardView.keyArea`),
/// and the empty side holds two buttons, one to move the keys to the other side and one to
/// widen them again (user, 2026-11-13; like the system keyboard's one-handed mode).
extension KeyboardView {
    func makeOneHandedButtons() -> UIStackView {
        let flip = UIButton(type: .system)
        flip.accessibilityIdentifier = "oneHandedFlip"
        flip.addAction(UIAction { [weak self] _ in
            guard let self, let side = oneHandedSide else { return }
            oneHandedSide = side.other
            onOneHandedChange?(oneHandedSide)
        }, for: .touchUpInside)
        let expand = UIButton(type: .system)
        expand.accessibilityIdentifier = "oneHandedExpand"
        let fullWidth = String(localized: "Full-width keyboard", bundle: KeyboardKitStrings.bundle)
        expand.accessibilityLabel = fullWidth
        expand.accessibilityUserInputLabels = KeyAccessibility.uniqueLabels([
            fullWidth, "Full-width keyboard", "Full width", "Expand keyboard",
        ])
        expand.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            oneHandedSide = nil
            onOneHandedChange?(nil)
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [flip, expand])
        stack.axis = .vertical
        stack.distribution = .fillEqually
        stack.isHidden = true
        addSubview(stack)
        return stack
    }

    func updateOneHandedButtons() {
        let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        let buttons = oneHandedButtons.arrangedSubviews.compactMap { $0 as? UIButton }
        guard buttons.count == 2 else { return }
        // The flip arrow points to where the keys will go.
        let toLeft = oneHandedSide == .right
        buttons[0].setImage(
            UIImage(systemName: toLeft ? "chevron.left" : "chevron.right", withConfiguration: config), for: .normal
        )
        let moveLabel = toLeft
            ? String(localized: "Move keyboard left", bundle: KeyboardKitStrings.bundle)
            : String(localized: "Move keyboard right", bundle: KeyboardKitStrings.bundle)
        buttons[0].accessibilityLabel = moveLabel
        buttons[0].accessibilityUserInputLabels = toLeft
            ? [moveLabel, "Move keyboard left", "Move left", "Left hand"]
            : [moveLabel, "Move keyboard right", "Move right", "Right hand"]
        buttons[1].setImage(
            UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: config), for: .normal
        )
        buttons.forEach { button in
            button.tintColor = theme.keyText
            KeyAccessibility.applyIconButtonShape(to: button, enabled: showsButtonShapes, theme: theme)
        }
    }

    func layoutOneHandedButtons(beside area: CGRect) {
        let strip = area.minX > 0
            ? CGRect(x: 0, y: 0, width: area.minX, height: bounds.height)
            : CGRect(x: area.maxX, y: 0, width: bounds.width - area.maxX, height: bounds.height)
        oneHandedButtons.isHidden = effectiveOneHandedSide == nil || strip.width < 24
        guard !oneHandedButtons.isHidden else { return }
        updateOneHandedButtons()
        let height = min(strip.height * 0.6, 140)
        oneHandedButtons.frame = CGRect(
            x: strip.minX, y: (strip.height - height) / 2, width: strip.width, height: height
        )
    }
}
