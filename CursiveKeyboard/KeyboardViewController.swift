import CursiveKeyboardKit
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let theme = KeyboardTheme.darkYellow
    private lazy var keyboardView = KeyboardView(theme: theme)
    /// Top bar: empty placeholder for the suggestions bar.
    private let topBar = UIView()
    private var lastShiftTap: Date?
    /// What the proxy reported, and what we expect after our deletes, during word delete.
    private var wordDeleteContext: (reported: String, expected: String)?
    private var heightConstraint: NSLayoutConstraint?

    override func loadView() {
        // A custom root view so the system key click can play (see `KeyboardInputView`).
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let inputView else { return }
        inputView.backgroundColor = theme.background

        topBar.translatesAutoresizingMaskIntoConstraints = false

        keyboardView.delegate = self
        keyboardView.popupHeadroom = KeyboardView.topBarHeight
        keyboardView.translatesAutoresizingMaskIntoConstraints = false

        inputView.addSubview(topBar)
        inputView.addSubview(keyboardView)

        let height = inputView.heightAnchor
            .constraint(equalToConstant: KeyboardView.preferredHeight(isLandscape: false))
        height.priority = .defaultHigh
        heightConstraint = height
        NSLayoutConstraint.activate([
            height,
            topBar.topAnchor.constraint(equalTo: inputView.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: keyboardView.popupHeadroom),
            keyboardView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: inputView.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: inputView.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: inputView.bottomAnchor),
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Read-only: the keyboard can't write to the App Group with Full Access off.
        keyboardView.settings = KeyboardSettings.load()
    }

    override func viewWillLayoutSubviews() {
        keyboardView.showGlobe = needsInputModeSwitchKey
        let isLandscape = traitCollection.verticalSizeClass == .compact
        let height = KeyboardView.preferredHeight(isLandscape: isLandscape)
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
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
        wordDeleteContext = nil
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

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func keyboardViewDeleteWord(_: KeyboardView) {
        let proxy = textDocumentProxy
        let reported = proxy.documentContextBeforeInput ?? ""
        // At high word rates the proxy's context can lag behind our own deletes. If it still
        // shows text we've already deleted, work from our own record instead, or we'd measure
        // the wrong word.
        var before = reported
        if let last = wordDeleteContext {
            let isLagging = reported == last.reported
                || (reported.count > last.expected.count && reported.hasPrefix(last.expected))
            if isLagging {
                before = last.expected
            }
        }
        let count = BackspaceRepeat.wordDeleteLength(before: before)
        for _ in 0 ..< count {
            proxy.deleteBackward()
        }
        wordDeleteContext = (reported, String(before.dropLast(count)))
        updateAutoShift()
    }
}
