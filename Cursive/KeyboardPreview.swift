import CursiveKeyboardKit
import SwiftUI
import UIKit

/// The keyboard's own views (bar and keys) drawn in a theme, with a live static swipe trail
/// on swipeable layouts and a soft backdrop when Liquid Glass is enabled. Not interactive.
struct KeyboardPreview: UIViewRepresentable {
    let theme: KeyboardTheme
    var language: KeyboardLanguage = .enUS
    var layout: LetterLayout = .qwerty

    func makeUIView(context _: Context) -> KeyboardPreviewView {
        KeyboardPreviewView(theme: theme, language: language, layout: layout)
    }

    func updateUIView(_ view: KeyboardPreviewView, context _: Context) {
        view.update(theme: theme, language: language, layout: layout)
    }
}

final class KeyboardPreviewView: UIView {
    private let glassBackdrop = GlassBackdropView()
    private let bar: SuggestionBarView
    private let keys: KeyboardView

    private var theme: KeyboardTheme
    private var language: KeyboardLanguage
    private var layout: LetterLayout

    init(theme: KeyboardTheme, language: KeyboardLanguage = .enUS, layout: LetterLayout = .qwerty) {
        self.theme = theme
        self.language = language
        self.layout = layout
        bar = SuggestionBarView(theme: theme)
        keys = KeyboardView(theme: theme, showGlobe: true)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        keys.shiftState = .off
        keys.language = language
        keys.letterLayout = layout
        keys.showsStaticPreviewTrail = true
        addSubview(glassBackdrop)
        addSubview(bar)
        addSubview(keys)
        applyConfiguration()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(theme: KeyboardTheme, language: KeyboardLanguage, layout: LetterLayout) {
        let changed = self.theme != theme || self.language != language || self.layout != layout
        self.theme = theme
        self.language = language
        self.layout = layout
        if changed {
            applyConfiguration()
        }
    }

    private func applyConfiguration() {
        overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        glassBackdrop.isHidden = !theme.usesLiquidGlass
        glassBackdrop.isDark = theme.isDark
        backgroundColor = theme.usesLiquidGlass ? .clear : theme.background
        bar.theme = theme
        keys.theme = theme
        keys.language = language
        keys.letterLayout = layout
        keys.showsStaticPreviewTrail = true
        let alternatives = language.isEnglish
            ? ["Curious", "Cursor"]
            : [language.title, layout.title]
        bar.showTyping("Cursive", suggestions: alternatives)
        keys.setNeedsLayout()
        keys.layoutIfNeeded()
        keys.updateStaticPreviewTrail()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassBackdrop.frame = bounds
        let barHeight = KeyboardView.topBarHeight
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        keys.frame = CGRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
    }
}

/// Subtle tinted gradient + blur placed behind the preview only when Liquid Glass is active,
/// so toggling Liquid Glass shows translucent glass keys over the host surface.
private final class GlassBackdropView: UIView {
    private let gradient = CAGradientLayer()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    var isDark = false {
        didSet { updateColors() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(gradient)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        addSubview(blur)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateColors() {
        if isDark {
            gradient.colors = [
                UIColor(red: 0.14, green: 0.16, blue: 0.24, alpha: 1).cgColor,
                UIColor(red: 0.11, green: 0.19, blue: 0.22, alpha: 1).cgColor,
                UIColor(red: 0.20, green: 0.15, blue: 0.22, alpha: 1).cgColor,
            ]
        } else {
            gradient.colors = [
                UIColor(red: 0.80, green: 0.87, blue: 0.96, alpha: 1).cgColor,
                UIColor(red: 0.87, green: 0.91, blue: 0.86, alpha: 1).cgColor,
                UIColor(red: 0.93, green: 0.86, blue: 0.82, alpha: 1).cgColor,
            ]
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
        blur.frame = bounds
    }
}
