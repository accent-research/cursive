import CursiveKeyboardKit
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let theme = KeyboardTheme.darkYellow
    private lazy var keyboardView = KeyboardView(theme: theme)
    /// Top bar: placeholder for the suggestions bar, plus the swipe-logging toggle.
    private let topBar = UIView()
    private let swipeLogButton = UIButton(type: .system)
    private let swipeLog = SwipeLog()
    /// The swipe decoder (see `FUTOSwipeDecoder`) and a debug readout of its cost, shown in
    /// the top bar until the suggestions bar replaces it.
    private var futoDecoder: FUTOSwipeDecoder?
    private let spikeLabel = UILabel()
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
    }

    // MARK: - Swipe decoder

    private func setUpDecoder() {
        spikeLabel.translatesAutoresizingMaskIntoConstraints = false
        spikeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spikeLabel.textColor = theme.barText
        spikeLabel.adjustsFontSizeToFitWidth = true
        spikeLabel.minimumScaleFactor = 0.6
        spikeLabel.accessibilityIdentifier = "futoSpikeLabel"
        topBar.addSubview(spikeLabel)
        NSLayoutConstraint.activate([
            spikeLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            spikeLabel.trailingAnchor.constraint(equalTo: swipeLogButton.leadingAnchor, constant: -4),
            spikeLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
        ])

        let before = MemoryFootprint.megabytes()
        let start = ProcessInfo.processInfo.systemUptime
        let bundle = Bundle.main
        let lexicon = bundle.url(forResource: "en-US", withExtension: "lexicon").flatMap { Lexicon(contentsOf: $0) }
        let contextModel: ContextLanguageModel? = {
            guard let model = bundle.path(forResource: "chosen_planarian_context_lm", ofType: "pte"),
                  let vocabulary = bundle.path(forResource: "chosen_planarian_vocab", ofType: "txt")
            else { return nil }
            return ContextLanguageModel(modelPath: model, vocabularyPath: vocabulary)
        }()
        if let encoder = bundle.path(forResource: "honorable_sturgeon_fp32", ofType: "pte"), let lexicon {
            futoDecoder = FUTOSwipeDecoder(encoderPath: encoder, lexicon: lexicon, contextModel: contextModel)
        }
        let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let after = MemoryFootprint.megabytes()
        if let futoDecoder {
            keyboardView.swipeDecoder = futoDecoder
            spikeLabel.text = String(
                format: "load %.0f ms%@ · %.1f→%.1f MB · avail %.0f MB",
                loadMs, contextModel == nil ? " (no LM)" : "", before, after, MemoryFootprint.availableMegabytes()
            )
        } else {
            spikeLabel.text = lexicon == nil ? "No lexicon (stub decoder)" : "FUTO encoder not loaded (stub decoder)"
        }
    }

    private func updateSpikeLabel(word: String?) {
        guard let timing = futoDecoder?.lastTiming else { return }
        spikeLabel.text = String(
            format: "%@ · %.1f ms (nn %.1f, search %.1f, lm %.1f) · %.1f MB · avail %.0f",
            word ?? "–", timing.total, timing.inference, timing.search, timing.context,
            MemoryFootprint.megabytes(), MemoryFootprint.availableMegabytes()
        )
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
        updateSwipeLogButton()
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

    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
        wordDeleteContext = nil
        if swipeLog.isEnabled, !isSensitiveField {
            swipeLog.append(SwipeLog.Entry(date: Date(), path: path, candidates: candidates))
        }
        updateSpikeLabel(word: candidates.first)
        guard var word = candidates.first, !word.isEmpty else { return }
        switch view.shiftState {
        case .off: break
        case .once: word = word.prefix(1).uppercased() + word.dropFirst()
        case .locked: word = word.uppercased()
        }
        let proxy = textDocumentProxy
        // Swiped words are separated automatically, like other swipe keyboards.
        if let previous = proxy.documentContextBeforeInput?.last, previous.isLetter || previous.isNumber {
            proxy.insertText(" ")
        }
        proxy.insertText(word)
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
