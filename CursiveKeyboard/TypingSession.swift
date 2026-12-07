import CursiveKeyboardKit
import UIKit

/// The text around the cursor, read from the text field once per event cycle and cached, so
/// one key press doesn't make a dozen separate XPC `textDocumentProxy` reads (roadmap §2.2).
/// Invalidated whenever the keyboard mutates the field, and when `textDidChange`,
/// `selectionDidChange` or `endSession` fires.
struct FieldSnapshot: Equatable {
    /// The cached `(before, after, selected)` for the current event cycle, or nil once
    /// invalidated.
    private var cached: (before: String, after: String, selected: String)?

    /// The text before and after the cursor and the selected text: the cached values while
    /// they're valid, otherwise read from `proxy` once, cached, and returned.
    mutating func context(from proxy: UITextDocumentProxy) -> (before: String, after: String, selected: String) {
        if let cached {
            return cached
        }
        let context = (
            before: proxy.documentContextBeforeInput ?? "",
            after: proxy.documentContextAfterInput ?? "",
            selected: proxy.selectedText ?? ""
        )
        cached = context
        return context
    }

    /// Clears the cached strings: call whenever the keyboard mutates `textDocumentProxy`, or
    /// when `textDidChange` / `selectionDidChange` / `endSession` fires.
    mutating func invalidate() {
        cached = nil
    }
}

/// Throttles the App Group settings file's `stat()` checks to at most one per
/// `minimumInterval` (roadmap §2.2), so `refreshSettingsIfChanged` doesn't hit the disk on
/// every keystroke.
struct SettingsStatThrottle {
    /// When the settings file was last checked (`systemUptime`), or `-.infinity` before the
    /// first check.
    var lastCheckTime: TimeInterval = -.infinity
    static let minimumInterval: TimeInterval = 0.5

    /// True when the settings file should be checked now, recording the check: forced, or at
    /// least `minimumInterval` since the last one.
    mutating func shouldCheck(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        force: Bool = false
    ) -> Bool {
        guard force || now - lastCheckTime >= Self.minimumInterval else { return false }
        lastCheckTime = now
        return true
    }

    /// Forgets the last check, so the next `shouldCheck` passes (`viewWillAppear`).
    mutating func reset() {
        lastCheckTime = -.infinity
    }
}

// MARK: - The controller's side of the snapshot

extension KeyboardViewController {
    /// The text before the cursor, from the cached `FieldSnapshot` (one XPC read per event
    /// cycle, not one per reader).
    var cachedTextBefore: String { fieldSnapshot.context(from: textDocumentProxy).before }

    /// The text after the cursor, from the cached `FieldSnapshot`.
    var cachedTextAfter: String { fieldSnapshot.context(from: textDocumentProxy).after }

    /// The selected text, from the cached `FieldSnapshot`.
    var cachedSelectedText: String { fieldSnapshot.context(from: textDocumentProxy).selected }

    /// The field is about to change: the cached snapshot goes with it.
    override func textWillChange(_ textInput: UITextInput?) {
        fieldSnapshot.invalidate()
    }

    override func textDidChange(_: UITextInput?) {
        fieldSnapshot.invalidate()
        contextDidChange()
    }

    /// The user moving the cursor arrives here (not in `textDidChange`).
    override func selectionDidChange(_: UITextInput?) {
        fieldSnapshot.invalidate()
        isDeletingWords = false
        contextDidChange()
    }
}
