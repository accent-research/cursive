import UIKit

/// A single key cap: rounded background plus a text or SF Symbol label.
final class KeyCapView: UIView {
    let spec: KeySpec
    private let label = UILabel()
    /// What the key shows (tests).
    var labelText: String? {
        label.text
    }

    /// How many times the key was drawn for a shift state (tests: shift changes redraw only
    /// the keys that show them).
    private(set) var shiftConfigurations = 0
    private let imageView = UIImageView()
    /// The symbol a long press offers, small in the top corner (letters only).
    private let hintLabel = UILabel()

    var hint: String? {
        didSet {
            guard hint != oldValue else { return }
            hintLabel.text = hint
            hintLabel.isHidden = hint == nil
        }
    }

    var onAccessibilityActivate: (() -> Bool)?
    var customActionsProvider: (() -> [UIAccessibilityCustomAction]?)?

    var showsHighContrastBorder = false {
        didSet {
            guard showsHighContrastBorder != oldValue else { return }
            updateFill()
        }
    }

    /// Always draw letter caps in uppercase A–Z while leaving VoiceOver spoken case unshifted.
    var showsUppercaseLetters = false {
        didSet {
            guard showsUppercaseLetters != oldValue else { return }
            refreshTypography()
        }
    }

    /// Adds a dashed border around `.word` practice hints so target keys don't rely on color tint alone.
    var differentiatesWithoutColor = false {
        didSet {
            guard differentiatesWithoutColor != oldValue else { return }
            updateFill()
        }
    }

    var labelFont: UIFont {
        label.font
    }

    var hintFont: UIFont {
        hintLabel.font
    }

    var showsPracticeDashBorder: Bool {
        practiceDashLayer != nil && practiceDashLayer?.isHidden == false
    }

    var practiceDashPathBounds: CGRect {
        practiceDashLayer?.path?.boundingBoxOfPath ?? .zero
    }

    var theme: KeyboardTheme {
        didSet { applyTheme() }
    }

    var isPressed = false {
        didSet { updateFill() }
    }

    /// The practice game's hint on this key (`PracticeHint`): part of the word, or where it starts.
    enum PracticeMark {
        case none, word, start
    }

    var practiceMark = PracticeMark.none {
        didSet {
            guard practiceMark != oldValue else { return }
            updateFill()
        }
    }

    /// Fades the key's label, e.g. while the space bar is moving the cursor.
    var isContentDimmed = false {
        didSet {
            let alpha: CGFloat = isContentDimmed ? 0.2 : 1
            label.alpha = alpha
            imageView.alpha = spec.action == .space ? alpha * 0.6 : alpha
        }
    }

    init(spec: KeySpec, theme: KeyboardTheme) {
        self.spec = spec
        self.theme = theme
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        imageView.contentMode = .center
        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textAlignment = .right
        hintLabel.isHidden = true
        addSubview(label)
        addSubview(imageView)
        addSubview(hintLabel)
        applyTheme()
        // Each key is an accessibility element named after what it does, so VoiceOver can read
        // it and UI tests can find it on any screen size ("key-e", "key-backspace").
        isAccessibilityElement = true
        accessibilityTraits = KeyAccessibility.shiftTraits(for: spec.action, shift: .off)
        accessibilityIdentifier = Self.identifier(for: spec.action)
        accessibilityLabel = KeyAccessibility.spokenName(for: spec.action)
        accessibilityUserInputLabels = KeyAccessibility.userInputLabels(for: spec.action)
        registerForTraitChanges([
            UITraitLegibilityWeight.self, UITraitPreferredContentSizeCategory.self,
        ]) { (view: Self, _) in
            view.refreshTypography()
        }
    }

    override func accessibilityActivate() -> Bool {
        onAccessibilityActivate?() ?? false
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { customActionsProvider?() }
        set {}
    }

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

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isSpecial: Bool {
        if case .character = spec.action {
            return false
        }
        if case .space = spec.action {
            return false
        }
        return true
    }

    /// While the key is held, the character letting go on it will type (its symbol), shown
    /// in place of the letter.
    var heldText: String? {
        didSet {
            guard heldText != oldValue else { return }
            configure(shift: lastShift)
        }
    }

    private var lastShift = ShiftState.off

    func configure(shift: ShiftState) {
        shiftConfigurations += 1
        lastShift = shift
        applyConfiguration(shift: shift)
    }

    private func refreshTypography() {
        applyConfiguration(shift: lastShift)
    }

    private func applyConfiguration(shift: ShiftState) {
        let isBold = traitCollection.legibilityWeight == .bold
        let weight: UIFont.Weight = isBold ? .semibold : .regular
        let symbolWeight: UIImage.SymbolWeight = isBold ? .semibold : .regular
        accessibilityLabel = KeyAccessibility.spokenName(for: spec.action, shift: shift)
        accessibilityUserInputLabels = KeyAccessibility.userInputLabels(for: spec.action, shift: shift)
        accessibilityTraits = KeyAccessibility.shiftTraits(for: spec.action, shift: shift)
        accessibilityValue = KeyAccessibility.shiftValue(for: spec.action, shift: shift)
        let hintSize = KeyAccessibility.scaledFontSize(base: 10, maximum: 13, traitCollection: traitCollection)
        hintLabel.font = .systemFont(ofSize: hintSize, weight: weight)
        label.text = nil
        imageView.image = nil
        if let name = symbolName(shift: shift) {
            let symbolSize = KeyAccessibility.scaledFontSize(base: 18, maximum: 22, traitCollection: traitCollection)
            imageView.image = UIImage(
                systemName: name,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: symbolSize, weight: symbolWeight)
            )
            return
        }
        applyTextActionConfiguration(shift: shift, weight: weight, symbolWeight: symbolWeight)
    }

    private func applyTextActionConfiguration(
        shift: ShiftState, weight: UIFont.Weight, symbolWeight: UIImage.SymbolWeight
    ) {
        switch spec.action {
        case let .character(char):
            // Keys that type more than one character (".com") stay as they are with shift, smaller.
            let upper = (shift != .off || showsUppercaseLetters) && char.count == 1
            label.text = heldText ?? (upper ? char.uppercased() : char)
            let size = KeyAccessibility.scaledFontSize(
                base: char.count > 1 ? 18 : 23,
                maximum: char.count > 1 ? 21 : 28,
                traitCollection: traitCollection
            )
            label.font = .systemFont(ofSize: size, weight: weight)
        case .space:
            label.text = "space"
            label.font = .systemFont(
                ofSize: KeyAccessibility.scaledFontSize(base: 16, maximum: 19, traitCollection: traitCollection),
                weight: weight
            )
            // Hint that the space bar also moves the cursor left/right (drag or hold).
            imageView.image = UIImage(
                systemName: "arrow.left.and.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: symbolWeight)
            )
            imageView.alpha = isContentDimmed ? 0.12 : 0.6
        case .returnKey, .switchLayer, .tab:
            label.text = switch spec.action {
            case .returnKey: "return"
            case .switchLayer(.letters): "ABC"
            case .switchLayer(.numbers), .switchLayer(.digits): "123"
            case .switchLayer(.symbols): "#+="
            case .switchLayer(.math): "π∫"
            case .tab: "tab"
            default: nil
            }
            label.font = .systemFont(
                ofSize: KeyAccessibility.scaledFontSize(base: 16, maximum: 19, traitCollection: traitCollection),
                weight: weight
            )
        case .shift, .backspace, .nextKeyboard, .capsLock, .dismissKeyboard, .emoji:
            break
        }
    }

    /// The SF Symbol for keys shown as a symbol, nil for keys with a label.
    private func symbolName(shift: ShiftState) -> String? {
        switch spec.action {
        case .shift:
            switch shift {
            case .off: "shift"
            case .once: "shift.fill"
            case .locked: "capslock.fill"
            }
        case .backspace: "delete.left"
        case .nextKeyboard: "globe"
        case .capsLock: shift == .locked ? "capslock.fill" : "capslock"
        case .dismissKeyboard: "keyboard.chevron.compact.down"
        case .emoji: "face.smiling"
        case .character, .space, .returnKey, .switchLayer, .tab: nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView?.frame = bounds
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        let hintHeight = max(12, ceil(hintLabel.font.lineHeight))
        hintLabel.frame = CGRect(x: 2, y: 2, width: bounds.width - 5, height: hintHeight)
        updatePracticeDashBorder()
        if spec.action == .space {
            // Small icon at the trailing end, clear of the centered "space" label.
            let size: CGFloat = 20
            imageView.frame = CGRect(
                x: bounds.maxX - size - 8, y: bounds.midY - size / 2, width: size, height: size
            )
        } else {
            imageView.frame = bounds
        }
    }

    /// Liquid Glass keys (iOS 26): glass tinted with the key's colour (user, 2026-11-24). One
    /// glass view per key; measured on the phone, it costs nothing over solid keys, and one
    /// shared glass container saved nothing (`decisions.md`, 2026-11-24).
    private var glassView: UIVisualEffectView?
    private var practiceDashLayer: CAShapeLayer?
}

extension KeyCapView {
    private func applyTheme() {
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

    private func updateFill() {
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
        guard theme.usesLiquidGlass, practiceMark == .none, #available(iOS 26.0, *) else {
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

    private func updatePracticeDashBorder() {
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
