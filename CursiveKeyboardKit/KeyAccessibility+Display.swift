import UIKit

/// Display accessibility helpers for Dynamic Type key scaling, Button Shapes, and
/// Differentiate Without Color cues (`docs/roadmap.md` §5.2).
@MainActor
public extension KeyAccessibility {
    /// Scales a baseline key/hint/symbol font size for the current Dynamic Type category,
    /// matching `base` at default `.large` while capping growth so key caps stay legible.
    static func scaledFontSize(base: CGFloat, maximum: CGFloat, traitCollection: UITraitCollection) -> CGFloat {
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traitCollection)
        return min(max(scaled, base * 0.9), maximum)
    }

    /// Styles frameless icon buttons (`settingsButton`, panel utility buttons, one-handed strip
    /// controls) with a subtle bordered container when iOS Button Shapes is enabled.
    static func applyIconButtonShape(to button: UIButton, enabled: Bool, theme: KeyboardTheme) {
        button.backgroundColor = enabled ? theme.keyFill.withAlphaComponent(0.45) : .clear
        button.layer.cornerRadius = enabled ? 8 : 0
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = enabled ? 1 : 0
        button.layer.borderColor = enabled ? theme.barText.withAlphaComponent(0.35).cgColor : nil
    }

    /// Returns the underline style for suggestion bar buttons honoring Button Shapes and
    /// Differentiate Without Color without underlining non-interactive previews.
    static func barUnderlineStyle(
        isInteractive: Bool,
        isCurrent: Bool,
        showsButtonShapes: Bool,
        differentiatesWithoutColor: Bool
    ) -> Int? {
        guard isInteractive else { return nil }
        if differentiatesWithoutColor && isCurrent {
            return (showsButtonShapes ? NSUnderlineStyle.thick : .single).rawValue
        }
        return showsButtonShapes ? NSUnderlineStyle.single.rawValue : nil
    }

    /// Builds an attributed suggestion-bar title with optional accessibility underline styling.
    static func barAttributedTitle(
        _ title: String,
        font: UIFont,
        color: UIColor,
        underlineStyle: Int?
    ) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let underlineStyle {
            attributes[.underlineStyle] = underlineStyle
        }
        return NSAttributedString(string: title, attributes: attributes)
    }
}
