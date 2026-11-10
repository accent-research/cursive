import UIKit

final class KeyboardViewController: UIInputViewController {
    private let theme = KeyboardTheme.darkYellow
    private lazy var keyboardView = KeyboardView(theme: theme)
    /// Top bar: future home of suggestions; for now shows the App Group probe result.
    private let barLabel = UILabel()
    private var lastShiftTap: Date?

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let inputView else { return }
        inputView.backgroundColor = theme.background

        barLabel.font = .systemFont(ofSize: 11)
        barLabel.textColor = theme.barText
        barLabel.numberOfLines = 2
        barLabel.adjustsFontSizeToFitWidth = true
        barLabel.minimumScaleFactor = 0.6
        barLabel.text = "Full Access: \(hasFullAccess ? "ON" : "off") · " + AppGroupProbe.run().summary
        barLabel.translatesAutoresizingMaskIntoConstraints = false

        keyboardView.delegate = self
        keyboardView.translatesAutoresizingMaskIntoConstraints = false

        inputView.addSubview(barLabel)
        inputView.addSubview(keyboardView)

        let height = inputView.heightAnchor.constraint(equalToConstant: 270)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            barLabel.topAnchor.constraint(equalTo: inputView.topAnchor),
            barLabel.leadingAnchor.constraint(equalTo: inputView.leadingAnchor, constant: 8),
            barLabel.trailingAnchor.constraint(equalTo: inputView.trailingAnchor, constant: -8),
            barLabel.heightAnchor.constraint(equalToConstant: 40),
            keyboardView.topAnchor.constraint(equalTo: barLabel.bottomAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: inputView.bottomAnchor),
        ])
    }

    override func viewWillLayoutSubviews() {
        keyboardView.showGlobe = needsInputModeSwitchKey
        super.viewWillLayoutSubviews()
    }

    override func textDidChange(_: UITextInput?) {
        updateAutoShift()
    }

    // MARK: - Text logic

    private func updateAutoShift() {
        guard keyboardView.shiftState != .locked else { return }
        keyboardView.shiftState = shouldAutoCapitalize() ? .once : .off
    }

    private func shouldAutoCapitalize() -> Bool {
        let proxy = textDocumentProxy
        switch proxy.autocapitalizationType ?? .sentences {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            guard let before = proxy.documentContextBeforeInput, let last = before.last else { return true }
            return last.isWhitespace
        case .sentences:
            guard let before = proxy.documentContextBeforeInput else { return true }
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return true
            }
            if before.last == "\n" {
                return true
            }
            guard before.last?.isWhitespace == true, let end = trimmed.last else { return false }
            return ".!?".contains(end)
        @unknown default:
            return false
        }
    }

    private func handleShiftTap() {
        let now = Date()
        let isDoubleTap = lastShiftTap.map { now.timeIntervalSince($0) < 0.3 } ?? false
        lastShiftTap = now
        switch keyboardView.shiftState {
        case .off:
            keyboardView.shiftState = .once
        case .once:
            keyboardView.shiftState = isDoubleTap ? .locked : .off
        case .locked:
            keyboardView.shiftState = .off
        }
    }

    private func insertSpace() {
        let proxy = textDocumentProxy
        // Double-space inserts a period, like the system keyboard.
        if let before = proxy.documentContextBeforeInput, before.hasSuffix(" "),
           before.count >= 2
        {
            let previous = before[before.index(before.endIndex, offsetBy: -2)]
            if previous.isLetter || previous.isNumber {
                proxy.deleteBackward()
                proxy.insertText(". ")
                return
            }
        }
        proxy.insertText(" ")
    }
}

extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction) {
        let proxy = textDocumentProxy
        switch action {
        case let .character(char):
            let shifted = view.currentLayer == .letters && view.shiftState != .off
            proxy.insertText(shifted ? char.uppercased() : char)
            if view.shiftState == .once {
                view.shiftState = .off
            }
            if view.currentLayer != .letters, char == "'" {
                view.setLayer(.letters)
            }
        case .shift:
            handleShiftTap()
            return
        case .backspace:
            proxy.deleteBackward()
        case .space:
            insertSpace()
            if view.currentLayer != .letters {
                view.setLayer(.letters)
            }
        case .returnKey:
            proxy.insertText("\n")
        case let .switchLayer(layer):
            view.setLayer(layer)
            return
        case .nextKeyboard:
            return
        }
        updateAutoShift()
    }

    func keyboardViewNextKeyboard(_: KeyboardView, from: UIView, with event: UIEvent) {
        handleInputModeList(from: from, with: event)
    }
}
