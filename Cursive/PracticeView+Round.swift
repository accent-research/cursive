import CursiveKeyboardKit
import SwiftUI

/// A practice round's logic: checking each try, the clock, the keyboard's hint, starting a round.
/// Moved out of `PracticeView.swift` for SwiftLint's size limits (2026-11-28).
extension PracticeView {
    /// A full match, a space, or a word that lands at once (a swipe, a picked suggestion) and
    /// isn't the start of the target ends the try; letters tapped one by one wait.
    func check(old: String, new: String) {
        guard let session, let target = session.target, !new.isEmpty else { return }
        if LayoutPractice.isTappedLetter(old: old, new: new) {
            text = old // swiping only
            return
        }
        if session.isWaitingAfterTimeout {
            // A late word (or a space) only moves on; letters tapped one by one wait for more.
            if new.last?.isWhitespace == true || new.count - old.count >= 2
                || LayoutPractice.normalised(new) == LayoutPractice.normalised(session.shown ?? "") {
                moveOn(new)
            }
            return
        }
        let typed = LayoutPractice.normalised(new)
        if LayoutPractice.sameShape(new, target) {
            // Right, doubled letters aside ("of" for "off": the same swipe).
            submit(new)
        } else if isSentences {
            if typed.split(separator: " ").count > target.split(separator: " ").count {
                submit(new)
            }
        } else if new.last?.isWhitespace == true
            || (new.count - old.count >= 2 && !LayoutPractice.normalised(target).hasPrefix(typed))
        {
            // A word that landed at once and can't become the target (a start of it may still
            // be arriving).
            submit(new)
        }
    }

    func submit(_ typed: String) {
        guard var current = session, !current.isFinished else { return }
        let right = current.submit(typed)
        session = current
        last = LastWord(typed: LayoutPractice.normalised(typed), right: right, timedOut: false)
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(right ? .success : .error)
        finishIfDone()
    }

    /// The late word after a timeout landed: on to the next word, unjudged.
    func moveOn(_ typed: String) {
        guard var current = session else { return }
        current.submit(typed)
        session = current
        last = nil
        text = ""
    }

    func timeOut() {
        guard var current = session, !current.isFinished else { return }
        current.timeOut()
        session = current
        last = LastWord(typed: "", right: false, timedOut: true)
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        finishIfDone()
    }

    func finishIfDone() {
        guard let session, session.isFinished else { return }
        // The keyboard goes down for the results (user, 2026-11-25); a new round brings it back.
        isFocused = false
        change = records.note(session, layout: layout)
        records.save()
    }

    /// What the keyboard's hint depends on: changes only when a word lands or the round changes.
    var hintSignature: String {
        guard let session, !session.isFinished, let shown = session.shown else { return "" }
        return "\(round)|\(session.tier)|\(LayoutPractice.nextWord(of: shown, after: text))"
    }

    func publishHint() {
        guard let session, !session.isFinished, let shown = session.shown else {
            PracticeHint.write(nil)
            return
        }
        let hint = LayoutPractice.hint(for: LayoutPractice.nextWord(of: shown, after: text), difficulty: session.tier)
        PracticeHint.write(hint.keys.isEmpty ? nil : PracticeHint(
            keys: String(hint.keys.sorted()), start: hint.start.map(String.init)
        ))
    }

    func start(_ level: PracticeLevel) {
        // The keyboard reads its layout as it opens: if it had to change, reopen it so the first
        // word already has it.
        if lending.borrow(&settings, for: layout) {
            isFocused = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                isFocused = true
            }
        } else {
            isFocused = true
        }
        self.level = level
        difficulty = min(difficulty, records.difficulties(layout, level.kind).upperBound)
        session = PracticeSession(level: level, stars: difficulty)
        round = UUID()
        last = nil
        change = .nothing
        text = ""
    }
}
