import UIKit

/// A single key cap: rounded background plus a text or SF Symbol label.
final class KeyCapView: UIView {
    let spec: KeySpec
    let language: KeyboardLanguage
    let isPadKey: Bool
    let label = UILabel()
    /// What the key shows (tests).
    var labelText: String? {
        label.text
    }

    /// How many times the key was drawn for a shift state (tests: shift changes redraw only
    /// the keys that show them).
    private(set) var shiftConfigurations = 0
    let imageView = UIImageView()
    /// The symbol a long press offers, small in the top corner (letters only).
    let hintLabel = UILabel()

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

    init(spec: KeySpec, theme: KeyboardTheme, language: KeyboardLanguage = .enUS, isPadKey: Bool = false) {
        self.spec = spec
        self.theme = theme
        self.language = language
        self.isPadKey = isPadKey
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = isPadKey ? 8.5 : 6
        layer.cornerCurve = .continuous

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        imageView.contentMode = .center
        hintLabel.font = .systemFont(ofSize: isPadKey ? 11 : 10)
        hintLabel.textAlignment = isPadKey ? .center : .right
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
        let hintSize = KeyAccessibility.scaledFontSize(
            base: isPadKey ? 11 : 10, maximum: isPadKey ? 14 : 13, traitCollection: traitCollection
        )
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
            let upper = (shift != .off || (showsUppercaseLetters && language.script.hasCase)) && char.count == 1
            label.text = heldText ?? (upper ? language.uppercasedCharacter(char) : char)
            let size = KeyAccessibility.scaledFontSize(
                base: char.count > 1 ? 18 : 23,
                maximum: char.count > 1 ? 21 : 28,
                traitCollection: traitCollection
            )
            label.font = .systemFont(ofSize: size, weight: weight)
        case .space:
            label.text = language.spaceKeyLabel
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
        case .returnKey, .switchLayer:
            label.text = switch spec.action {
            case .returnKey: language.returnKeyLabel
            case .switchLayer(.letters): "ABC"
            case .switchLayer(.numbers): isPadKey ? ".?123" : "123"
            case .switchLayer(.digits): "123"
            case .switchLayer(.symbols): "#+="
            case .switchLayer(.math): "π∫"
            default: nil
            }
            label.font = .systemFont(
                ofSize: KeyAccessibility.scaledFontSize(base: 16, maximum: 19, traitCollection: traitCollection),
                weight: weight
            )
        case .shift, .backspace, .nextKeyboard, .capsLock, .dismissKeyboard, .emoji, .tab:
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
        case .tab: "arrow.right.to.line"
        case .returnKey: isPadKey ? "return" : nil
        case .character, .space, .switchLayer: nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView?.frame = bounds
        let hintHeight = max(12, ceil(hintLabel.font.lineHeight))
        if isPadKey {
            let hasHint = !hintLabel.isHidden && !(hintLabel.text?.isEmpty ?? true)
            let labelTop: CGFloat = hasHint ? 6 : 0
            label.frame = CGRect(
                x: 2, y: labelTop,
                width: max(0, bounds.width - 4),
                height: max(0, bounds.height - labelTop)
            )
            hintLabel.frame = CGRect(x: 3, y: 4, width: max(0, bounds.width - 6), height: hintHeight)
        } else {
            label.frame = bounds.insetBy(dx: 2, dy: 0)
            hintLabel.frame = CGRect(x: 2, y: 2, width: bounds.width - 5, height: hintHeight)
        }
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
    var glassView: UIVisualEffectView?
    var practiceDashLayer: CAShapeLayer?
}
