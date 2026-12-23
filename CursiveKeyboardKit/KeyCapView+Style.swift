import UIKit

extension KeyCapView {
    static func identifier(for action: KeyAction) -> String {
        switch action {
        case let .character(char): "key-\(char)"
        case .shift: "key-shift"
        case .backspace: "key-backspace"
        case .space: "key-space"
        case .returnKey: "key-return"
        case let .switchLayer(layer): "key-layer-\(layer)"
        case .nextKeyboard: "key-globe"
        case .tab: "key-tab"
        case .capsLock: "key-capslock"
        case .dismissKeyboard: "key-dismiss"
        case .emoji: "key-emoji"
        }
    }

    static func spokenName(for action: KeyAction) -> String {
        KeyAccessibility.spokenName(for: action)
    }

    func applyTheme() {
        label.textColor = theme.keyText
        imageView.tintColor = theme.keyText
        hintLabel.textColor = theme.barText
        updateFill()
    }

    /// How much of the key's colour tints its glass.
    static let glassTint: CGFloat = 0.45

    private static func blend(_ base: UIColor, _ tint: UIColor, _ amount: CGFloat) -> UIColor {
        var (baseRed, baseGreen, baseBlue, baseAlpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        var (tintRed, tintGreen, tintBlue, tintAlpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        base.getRed(&baseRed, green: &baseGreen, blue: &baseBlue, alpha: &baseAlpha)
        tint.getRed(&tintRed, green: &tintGreen, blue: &tintBlue, alpha: &tintAlpha)
        return UIColor(
            red: baseRed + (tintRed - baseRed) * amount,
            green: baseGreen + (tintGreen - baseGreen) * amount,
            blue: baseBlue + (tintBlue - baseBlue) * amount,
            alpha: max(baseAlpha, tintAlpha * amount)
        )
    }

    func updateFill() {
        let base = isPressed ? theme.pressedFill : isSpecial ? theme.specialKeyFill : theme.keyFill
        // Toned down so the label keeps its contrast on every theme (user, 2026-11-25: the solid
        // accent was unreadable on Amber): a light tint of the accent, the start key a little
        // more and ringed in the accent.
        let fill = switch practiceMark {
        case .none: base
        case .word: Self.blend(base, theme.swipeTrail, 0.22)
        case .start: Self.blend(base, theme.swipeTrail, 0.32)
        }
        if practiceMark == .start {
            layer.borderWidth = 2.5
            layer.borderColor = theme.swipeTrail.cgColor
        } else if showsHighContrastBorder {
            layer.borderWidth = 1
            layer.borderColor = theme.barText.withAlphaComponent(0.45).cgColor
        } else {
            layer.borderWidth = 0
            layer.borderColor = nil
        }
        updatePracticeDashBorder()
        // Practice marks are drawn solid: through glass their tint washes out.
        guard theme.usesLiquidGlass, practiceMark == .none else {
            glassView?.removeFromSuperview()
            glassView = nil
            backgroundColor = fill
            return
        }
        backgroundColor = .clear
        let glass = glassView ?? {
            let view = UIVisualEffectView()
            view.isUserInteractionEnabled = false
            view.layer.cornerRadius = layer.cornerRadius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
            view.frame = bounds
            insertSubview(view, at: 0)
            glassView = view
            return view
        }()
        let effect = UIGlassEffect(style: .regular)
        effect.tintColor = fill.withAlphaComponent(Self.glassTint)
        glass.effect = effect
    }

    func updatePracticeDashBorder() {
        guard practiceMark == .word, differentiatesWithoutColor else {
            practiceDashLayer?.isHidden = true
            return
        }
        let dash = practiceDashLayer ?? {
            let layer = CAShapeLayer()
            layer.fillColor = nil
            layer.lineWidth = 2.0
            layer.lineDashPattern = [5, 3]
            self.layer.addSublayer(layer)
            practiceDashLayer = layer
            return layer
        }()
        KeyAccessibility.withoutImplicitAnimation {
            dash.isHidden = false
            dash.strokeColor = theme.swipeTrail.cgColor
            dash.frame = bounds
            dash.path = UIBezierPath(
                roundedRect: bounds.insetBy(dx: 1.0, dy: 1.0), cornerRadius: layer.cornerRadius
            ).cgPath
        }
    }
}
