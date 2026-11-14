import Foundation

/// Where a word sits in the text: the end of the text before it, spaces dropped, so the
/// keyboard can tell when a swiped word has been deleted and what replaced it.
public nonisolated enum WordPosition {
    public static func before(_ text: String) -> String {
        String(text.replacing(/\s+$/, with: "").suffix(24))
    }

    /// `text` (spaces at the end ignored) ends right where `position` does.
    public static func text(_ text: String, endsAt position: String) -> Bool {
        let trimmed = text.replacing(/\s+$/, with: "")
        guard !position.isEmpty else { return trimmed.isEmpty }
        return trimmed.hasSuffix(position)
    }
}
