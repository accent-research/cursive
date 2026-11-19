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

    var theme: KeyboardTheme {
        didSet { applyTheme() }
    }

    var isPressed = false {
        didSet { updateFill() }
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
        accessibilityTraits = .keyboardKey
        accessibilityIdentifier = Self.identifier(for: spec.action)
        accessibilityLabel = Self.spokenName(for: spec.action)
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
        switch action {
        case let .character(char): char
        case .shift: "Shift"
        case .backspace: "Delete"
        case .space: "Space"
        case .returnKey: "Return"
        case .switchLayer(.letters): "Letters"
        case .switchLayer(.numbers): "Numbers"
        case .switchLayer(.symbols): "Symbols"
        case .switchLayer(.math): "Math symbols"
        case .nextKeyboard: "Next keyboard"
        case .tab: "Tab"
        case .capsLock: "Caps lock"
        case .dismissKeyboard: "Hide keyboard"
        case .emoji: "Emoji"
        }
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
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        label.text = nil
        imageView.image = nil
        switch spec.action {
        case let .character(char):
            label.text = heldText ?? (shift == .off ? char : char.uppercased())
            label.font = .systemFont(ofSize: 23)
        case .shift:
            let name = switch shift {
            case .off: "shift"
            case .once: "shift.fill"
            case .locked: "capslock.fill"
            }
            imageView.image = UIImage(systemName: name, withConfiguration: symbolConfig)
        case .backspace:
            imageView.image = UIImage(systemName: "delete.left", withConfiguration: symbolConfig)
        case .space:
            label.text = "space"
            label.font = .systemFont(ofSize: 16)
            // Hint that the space bar also moves the cursor left/right (drag or hold).
            imageView.image = UIImage(
                systemName: "arrow.left.and.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            )
            imageView.alpha = isContentDimmed ? 0.12 : 0.6
        case .returnKey:
            label.text = "return"
            label.font = .systemFont(ofSize: 16)
        case let .switchLayer(layer):
            label.text = switch layer {
            case .letters: "ABC"
            case .numbers: "123"
            case .symbols: "#+="
            case .math: "π∫"
            }
            label.font = .systemFont(ofSize: 16)
        case .nextKeyboard:
            imageView.image = UIImage(systemName: "globe", withConfiguration: symbolConfig)
        case .tab:
            label.text = "tab"
            label.font = .systemFont(ofSize: 16)
        case .capsLock:
            imageView.image = UIImage(
                systemName: shift == .locked ? "capslock.fill" : "capslock", withConfiguration: symbolConfig
            )
        case .dismissKeyboard:
            imageView.image = UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: symbolConfig)
        case .emoji:
            imageView.image = UIImage(systemName: "face.smiling", withConfiguration: symbolConfig)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        hintLabel.frame = CGRect(x: 2, y: 2, width: bounds.width - 5, height: 12)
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

    private func applyTheme() {
        label.textColor = theme.keyText
        imageView.tintColor = theme.keyText
        hintLabel.textColor = theme.barText
        updateFill()
    }

    private func updateFill() {
        if isPressed {
            backgroundColor = theme.pressedFill
        } else {
            backgroundColor = isSpecial ? theme.specialKeyFill : theme.keyFill
        }
    }
}
