import UIKit

/// How see-through keys are drawn (2026-11-24, to measure on the phone; Release builds always
/// draw `.perKey`).
public enum KeyGlassMode: Int, CaseIterable, Sendable {
    /// Each key its own `UIGlassEffect` view (shipped).
    case perKey
    /// The keys' glass views inside one `UIGlassContainerEffect`, rendered in one pass.
    case container
    /// Solid keys whatever the theme says, for a baseline.
    case solid

    public var name: String {
        switch self {
        case .perKey: "per-key glass"
        case .container: "glass container"
        case .solid: "solid keys"
        }
    }
}

extension KeyboardView {
    /// The theme the keys draw with: the keyboard's, with see-through keys off in `.solid`.
    var keyTheme: KeyboardTheme {
        guard keyGlassMode == .solid else { return theme }
        var solid = theme
        solid.transparentKeys = false
        return solid
    }

    /// Where the key views go: the glass container's content view in `.container` (made on
    /// first use, behind everything else), otherwise the keyboard view itself.
    func keyHost() -> UIView {
        guard keyGlassMode == .container, #available(iOS 26.0, *) else {
            glassContainer?.removeFromSuperview()
            glassContainer = nil
            return self
        }
        if let glassContainer { return glassContainer.contentView }
        let effect = UIGlassContainerEffect()
        // Below the 6 pt key gap, so neighbouring keys keep their own shapes.
        effect.spacing = 0
        let container = UIVisualEffectView(effect: effect)
        // Touches go to the keyboard view, which finds keys by position.
        container.isUserInteractionEnabled = false
        container.frame = bounds
        insertSubview(container, at: 0)
        glassContainer = container
        return container.contentView
    }
}
