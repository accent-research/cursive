import UIKit

/// The practice game's hint on the real keys (user, 2026-11-25): the word's letters tinted, and
/// on Easy the key it starts on solid (`PracticeHint`, written by the app).
extension KeyboardView {
    func applyPracticeHint() {
        let keys = Set(practiceHint?.keys.lowercased() ?? "")
        let start = practiceHint?.start?.lowercased()
        for view in keyViews.joined() {
            guard case let .character(char) = view.spec.action else {
                view.practiceMark = .none
                continue
            }
            let letter = char.lowercased()
            view.practiceMark = letter == start ? .start
                : letter.count == 1 && keys.contains(Character(letter)) ? .word : .none
        }
    }

    /// The marks shown, by letter (tests).
    var practiceMarks: [String: KeyCapView.PracticeMark] {
        var marks: [String: KeyCapView.PracticeMark] = [:]
        for view in keyViews.joined() {
            if case let .character(char) = view.spec.action, view.practiceMark != .none {
                marks[char.lowercased()] = view.practiceMark
            }
        }
        return marks
    }
}
