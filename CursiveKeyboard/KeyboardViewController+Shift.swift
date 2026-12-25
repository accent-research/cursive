import CursiveKeyboardKit
import UIKit

extension KeyboardViewController {
    // MARK: - Text logic

    func updateAutoShift() {
        // The readout (when shown) says what this decision saw (user report, 2026-11-19).
        defer { showFieldReadout() }
        guard keyboardView.shiftState != .locked else { return }
        keyboardView.shiftState = shouldAutoCapitalize() ? .once : .off
    }

    func shouldAutoCapitalize() -> Bool {
        guard activeLanguage.script.hasCase, !activeLanguage.usesComposition else { return false }
        let proxy = textDocumentProxy
        switch proxy.autocapitalizationType ?? .sentences {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            if isAfterPendingPunctuationSpace { return true }
            guard let before = proxy.documentContextBeforeInput, let last = before.last else { return true }
            return last.isWhitespace
        case .sentences:
            let afterPending = isAfterPendingPunctuationSpace
            let rawBefore = afterPending
                ? (pendingPunctuationSpace?.context ?? proxy.documentContextBeforeInput)
                : proxy.documentContextBeforeInput
            guard let before = rawBefore else { return true }
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return true
            }
            if before.last == "\n" {
                return true
            }
            // ". ", '." ', '.) ', or the same endings with a deferred post-punctuation space.
            guard before.last?.isWhitespace == true || afterPending else { return false }
            return PunctuationSpacing.capitalizesNextWord(after: trimmed)
        @unknown default:
            return false
        }
    }

    func handleShiftTap() {
        let now = Date()
        let isDoubleTap = lastShiftTap.map { now.timeIntervalSince($0) < 0.3 } ?? false
        lastShiftTap = now
        switch keyboardView.shiftState {
        case .off:
            keyboardView.shiftState = .once
        case .once:
            keyboardView.shiftState = (keyboardView.settings.stickyShift || isDoubleTap) ? .locked : .off
        case .locked:
            keyboardView.shiftState = .off
        }
    }

    func switchKeyboardLayer(to layer: KeyboardLayer, in view: KeyboardView) {
        if layer == .numbers, view.currentLayer == .letters, view.settings.stickyNumbers {
            isOneShotNumbers = true
        } else if layer == .symbols || layer == .numbers,
                  view.currentLayer == .numbers || view.currentLayer == .symbols
        {
            // Preserve one-shot state across `123 <-> #+=` so `123 -> #+= -> symbol` returns.
        } else {
            isOneShotNumbers = false
        }
        view.setLayer(layer)
    }

    func consumeOneShotNumbersIfNeeded(in view: KeyboardView) {
        guard isOneShotNumbers else { return }
        isOneShotNumbers = false
        if view.currentLayer == .numbers || view.currentLayer == .symbols {
            view.setLayer(.letters)
        }
    }

    func keyboardViewLockNumbers(_ view: KeyboardView) {
        isOneShotNumbers = false
        view.setLayer(.numbers)
    }

    func keyboardViewNextKeyboard(_: KeyboardView, from: UIView, with event: UIEvent) {
        handleInputModeList(from: from, with: event)
    }

    func keyboardViewAdvanceToNextInputMode(_: KeyboardView) {
        advanceToNextInputMode()
    }

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        isComposingHangul = false
        clearPinyinComposition()
        clearJapaneseComposition()
        clearHindiComposition()
        clearSuggestions()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }
}
