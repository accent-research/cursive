import UIKit

enum ShiftState {
    case off
    case once
    case locked
}

@MainActor
protocol KeyboardViewDelegate: AnyObject {
    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction)
    func keyboardViewNextKeyboard(_ view: KeyboardView, from: UIView, with event: UIEvent)
}

/// A single key cap: rounded background plus a text or SF Symbol label.
final class KeyCapView: UIView {
    let spec: KeySpec
    private let label = UILabel()
    private let imageView = UIImageView()
    private let theme: KeyboardTheme

    var isPressed = false {
        didSet { updateFill() }
    }

    init(spec: KeySpec, theme: KeyboardTheme) {
        self.spec = spec
        self.theme = theme
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous

        label.textAlignment = .center
        label.textColor = theme.keyText
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        imageView.tintColor = theme.keyText
        imageView.contentMode = .center
        addSubview(label)
        addSubview(imageView)
        updateFill()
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

    func configure(shift: ShiftState) {
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        label.text = nil
        imageView.image = nil
        switch spec.action {
        case let .character(char):
            label.text = shift == .off ? char : char.uppercased()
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
        case .returnKey:
            label.text = "return"
            label.font = .systemFont(ofSize: 16)
        case let .switchLayer(layer):
            label.text = switch layer {
            case .letters: "ABC"
            case .numbers: "123"
            case .symbols: "#+="
            }
            label.font = .systemFont(ofSize: 16)
        case .nextKeyboard:
            imageView.image = UIImage(systemName: "globe", withConfiguration: symbolConfig)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        imageView.frame = bounds
    }

    private func updateFill() {
        if isPressed {
            backgroundColor = theme.pressedFill
        } else {
            backgroundColor = isSpecial ? theme.specialKeyFill : theme.keyFill
        }
    }
}

/// Lays out the keys and does its own touch handling (instead of one UIButton per key).
/// Owning the touch stream means taps land on the nearest key even in the gaps, and it is
/// the hook point for capturing swipe paths later.
final class KeyboardView: UIView {
    weak var delegate: KeyboardViewDelegate?

    private let theme: KeyboardTheme
    private var keyViews: [[KeyCapView]] = []
    private var activeTouches: [ObjectIdentifier: KeyCapView] = [:]
    private var repeatTimer: Timer?

    private(set) var currentLayer: KeyboardLayer = .letters
    var showGlobe = true {
        didSet {
            if showGlobe != oldValue {
                rebuild()
            }
        }
    }

    var shiftState: ShiftState = .once {
        didSet { refreshLabels() }
    }

    init(theme: KeyboardTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = theme.background
        isMultipleTouchEnabled = true
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setLayer(_ newLayer: KeyboardLayer) {
        guard newLayer != currentLayer else { return }
        currentLayer = newLayer
        rebuild()
    }

    private func rebuild() {
        keyViews.flatMap(\.self).forEach { $0.removeFromSuperview() }
        keyViews = KeyboardLayout.rows(for: currentLayer, showGlobe: showGlobe).map { row in
            row.map { spec in
                let view = KeyCapView(spec: spec, theme: theme)
                addSubview(view)
                return view
            }
        }
        refreshLabels()
        setNeedsLayout()
    }

    private func refreshLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        keyViews.flatMap(\.self).forEach { $0.configure(shift: effectiveShift) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let hGap: CGFloat = 6
        let vGap: CGFloat = 11
        let sideInset: CGFloat = 3
        let rowCount = CGFloat(keyViews.count)
        guard rowCount > 0 else { return }
        let rowHeight = (bounds.height - vGap * rowCount) / rowCount
        // Unit width is set by the widest row (the 10-key top row).
        let maxUnits = keyViews.map { $0.reduce(0) { $0 + $1.spec.width } }.max() ?? 10
        let maxCount = CGFloat(keyViews.map(\.count).max() ?? 10)
        let unit = (bounds.width - 2 * sideInset - hGap * (maxCount - 1)) / maxUnits

        for (rowIndex, row) in keyViews.enumerated() {
            let units = row.reduce(0) { $0 + $1.spec.width }
            var rowWidth = units * unit + hGap * CGFloat(row.count - 1)
            var stretch: CGFloat = 1
            // The bottom row always spans the full width.
            if rowIndex == keyViews.count - 1 {
                let target = bounds.width - 2 * sideInset
                stretch = (target - hGap * CGFloat(row.count - 1)) / (units * unit)
                rowWidth = target
            }
            var x = (bounds.width - rowWidth) / 2
            let y = vGap / 2 + CGFloat(rowIndex) * (rowHeight + vGap)
            for key in row {
                let width = key.spec.width * unit * stretch
                key.frame = CGRect(x: x, y: y, width: width, height: rowHeight)
                x += width + hGap
            }
        }
    }

    // MARK: - Touch handling

    /// The key whose (gap-expanded) area contains the point, else the nearest key center.
    private func key(at point: CGPoint) -> KeyCapView? {
        let all = keyViews.flatMap(\.self)
        if let hit = all.first(where: { $0.frame.insetBy(dx: -3, dy: -6).contains(point) }) {
            return hit
        }
        return all.min { lhs, rhs in
            distanceSquared(lhs.center, point) < distanceSquared(rhs.center, point)
        }
    }

    private func distanceSquared(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        let dx = first.x - second.x
        let dy = first.y - second.y
        return dx * dx + dy * dy
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = key(at: touch.location(in: self)) else { continue }
            activeTouches[ObjectIdentifier(touch)] = key
            key.isPressed = true
            switch key.spec.action {
            case .backspace:
                delegate?.keyboardView(self, didTrigger: .backspace)
                startRepeat()
            case .nextKeyboard:
                if let event {
                    delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                }
            default:
                break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Swipe path capture will go here. For now a tap tracks the key under the finger,
        // so sliding off a key before lifting types the key you end on.
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if activeTouches[id]?.spec.action == .nextKeyboard, let event {
                delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                continue
            }
            guard let current = activeTouches[id], current.spec.action != .backspace,
                  current.spec.action != .nextKeyboard,
                  let key = key(at: touch.location(in: self)), key !== current else { continue }
            current.isPressed = false
            key.isPressed = true
            activeTouches[id] = key
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = activeTouches.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            key.isPressed = false
            switch key.spec.action {
            case .backspace:
                stopRepeat()
            case .nextKeyboard:
                // The system input-mode list wants every touch phase (tap switches, hold shows the list).
                if let event {
                    delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                }
            default:
                delegate?.keyboardView(self, didTrigger: key.spec.action)
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent?) {
        for touch in touches {
            activeTouches.removeValue(forKey: ObjectIdentifier(touch))?.isPressed = false
        }
        stopRepeat()
    }

    private func startRepeat() {
        stopRepeat()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.delegate?.keyboardView(self, didTrigger: .backspace)
                    }
                }
            }
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}
