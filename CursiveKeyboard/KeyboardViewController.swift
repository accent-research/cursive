import CursiveKeyboardKit
import UIKit

final class KeyboardViewController: UIInputViewController {
    let theme = KeyboardTheme.darkYellow
    lazy var keyboardView = KeyboardView(theme: theme)
    /// Top bar: the suggestions bar, plus the swipe-logging toggle.
    let topBar = UIView()
    lazy var suggestionBar = SuggestionBarView(theme: theme)
    /// The bar's state after a swipe; nil once the user moves on.
    var suggestions: SwipeSuggestions?
    let swipeLogButton = UIButton(type: .system)
    private let swipeLog = SwipeLog()
    /// The swipe decoder (see `FUTOSwipeDecoder`) and a debug readout of its cost, shown in
    /// place of the suggestions bar when turned on (long-press the record button).
    var futoDecoder: FUTOSwipeDecoder?
    let spikeLabel = UILabel()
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
        setUpSwipeLogButton()
        setUpSuggestionBar()
        setUpDecoder()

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
        // The user moved the cursor or the app changed the text: the bar no longer applies.
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if let suggestions, !suggestions.isStillCurrent(textBeforeCursor: before) {
            clearSuggestions()
        }
    }

    // MARK: - Swipe logging

    /// Swipe logging is a keyboard-only setting (the keyboard can't write to the App Group),
    /// toggled from the top bar until the in-keyboard settings panel exists. Off by default.
    private func setUpSwipeLogButton() {
        swipeLogButton.translatesAutoresizingMaskIntoConstraints = false
        swipeLogButton.accessibilityIdentifier = "swipeLogToggle"
        swipeLogButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            swipeLog.isEnabled.toggle()
            updateSwipeLogButton()
        }, for: .touchUpInside)
        topBar.addSubview(swipeLogButton)
        NSLayoutConstraint.activate([
            swipeLogButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -6),
            swipeLogButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            swipeLogButton.widthAnchor.constraint(equalToConstant: 40),
            swipeLogButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        // Long press: show or hide the decoder's debug readout instead of the suggestions.
        swipeLogButton.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(toggleDecoderReadout(_:))
        ))
        updateSwipeLogButton()
    }

    @objc private func toggleDecoderReadout(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let show = spikeLabel.isHidden
        UserDefaults.standard.set(show, forKey: Self.readoutKey)
        spikeLabel.isHidden = !show
        suggestionBar.isHidden = show
    }

    private func updateSwipeLogButton() {
        let isOn = swipeLog.isEnabled
        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        swipeLogButton.setImage(
            UIImage(systemName: isOn ? "record.circle.fill" : "record.circle", withConfiguration: config),
            for: .normal
        )
        swipeLogButton.tintColor = isOn ? theme.swipeTrail : theme.barText.withAlphaComponent(0.35)
        swipeLogButton.accessibilityLabel = "Log my swipes"
        swipeLogButton.accessibilityHint = "Long-press to show the decoder's timing readout."
        swipeLogButton.accessibilityValue = isOn ? "On" : "Off"
    }

    /// Fields where nothing may be learned or logged (private mode in `docs/requirements.md`).
    private var isSensitiveField: Bool {
        let proxy = textDocumentProxy
        if proxy.isSecureTextEntry == true {
            return true
        }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .numbersAndPunctuation, .decimalPad,
             .namePhonePad, .asciiCapableNumberPad, .webSearch:
            return true
        default:
            break
        }
        let sensitiveTypes: Set<UITextContentType> = [
            .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .username, .password,
            .newPassword, .emailAddress,
        ]
        return proxy.textContentType.map { sensitiveTypes.contains($0) } ?? false
    }

    // MARK: - Text logic

    func updateAutoShift() {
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
        switch action {
        case .character, .backspace, .space, .returnKey: clearSuggestions()
        case .shift, .switchLayer, .nextKeyboard: break
        }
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

    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
        wordDeleteContext = nil
        if swipeLog.isEnabled, !isSensitiveField {
            swipeLog.append(SwipeLog.Entry(date: Date(), path: path, candidates: candidates))
        }
        updateSpikeLabel(word: candidates.first)
        let casing: SwipeSuggestions.Casing = switch view.shiftState {
        case .off: .asIs
        case .once: .capitalized
        case .locked: .upper
        }
        guard let new = SwipeSuggestions(candidates: candidates, casing: casing), !new.current.isEmpty else {
            clearSuggestions()
            return
        }
        let word = new.current
        let proxy = textDocumentProxy
        // Swiped words are separated automatically, like other swipe keyboards.
        if let previous = proxy.documentContextBeforeInput?.last, previous.isLetter || previous.isNumber {
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        showSuggestions(new)
        if view.shiftState == .once {
            view.shiftState = .off
        }
        updateAutoShift()
    }

    func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
        SwipeContext.words(before: textDocumentProxy.documentContextBeforeInput ?? "")
    }

    func keyboardViewNextKeyboard(_: KeyboardView, from: UIView, with event: UIEvent) {
        handleInputModeList(from: from, with: event)
    }

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        clearSuggestions()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func keyboardViewDeleteWord(_: KeyboardView) {
        clearSuggestions()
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
