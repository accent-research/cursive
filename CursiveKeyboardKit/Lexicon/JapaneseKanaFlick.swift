import CoreGraphics
import Foundation

/// Standard iOS 12-key Japanese Kana flick, multi-tap cycle, and `゛゜小` toggle tables.
public nonisolated enum JapaneseKanaFlick {
    public enum Direction: Equatable, Sendable {
        case center
        case left
        // swiftlint:disable:next identifier_name
        case up
        case right
        case down
    }

    /// `[center, left, up, right, down]` character mapping for each 12-key Kana base key.
    public static let flickTable: [String: [String]] = [
        "あ": ["あ", "い", "う", "え", "お"],
        "か": ["か", "き", "く", "け", "こ"],
        "さ": ["さ", "し", "す", "せ", "そ"],
        "た": ["た", "ち", "つ", "て", "と"],
        "な": ["な", "に", "ぬ", "ね", "の"],
        "は": ["は", "ひ", "ふ", "へ", "ほ"],
        "ま": ["ま", "み", "む", "め", "も"],
        "や": ["や", "（", "ゆ", "）", "よ"],
        "ら": ["ら", "り", "る", "れ", "ろ"],
        "わ": ["わ", "を", "ん", "ー", "〜"],
        "、": ["、", "。", "？", "！", "・"],
    ]

    private static let dakutenCycle: [Character: Character] = [
        "あ": "ぁ", "ぁ": "あ",
        "い": "ぃ", "ぃ": "い",
        "う": "ぅ", "ぅ": "ゔ", "ゔ": "う",
        "え": "ぇ", "ぇ": "え",
        "お": "ぉ", "ぉ": "お",
        "か": "が", "が": "か",
        "き": "ぎ", "ぎ": "き",
        "く": "ぐ", "ぐ": "く",
        "け": "げ", "げ": "け",
        "こ": "ご", "ご": "こ",
        "さ": "ざ", "ざ": "さ",
        "し": "じ", "じ": "し",
        "す": "ず", "ず": "す",
        "せ": "ぜ", "ぜ": "せ",
        "そ": "ぞ", "ぞ": "そ",
        "た": "だ", "だ": "た",
        "ち": "ぢ", "ぢ": "ち",
        "つ": "っ", "っ": "づ", "づ": "つ",
        "て": "で", "で": "て",
        "と": "ど", "ど": "と",
        "は": "ば", "ば": "ぱ", "ぱ": "は",
        "ひ": "び", "び": "ぴ", "ぴ": "ひ",
        "ふ": "ぶ", "ぶ": "ぷ", "ぷ": "ふ",
        "へ": "べ", "べ": "ぺ", "ぺ": "へ",
        "ほ": "ぼ", "ぼ": "ぽ", "ぽ": "ほ",
        "や": "ゃ", "ゃ": "や",
        "ゆ": "ゅ", "ゅ": "ゆ",
        "よ": "ょ", "ょ": "よ",
        "わ": "ゎ", "ゎ": "わ",
    ]

    public static func direction(dx: CGFloat, dy: CGFloat, threshold: CGFloat = 18) -> Direction {
        let distance = hypot(dx, dy)
        guard distance >= threshold else { return .center }
        if abs(dx) >= abs(dy) {
            return dx < 0 ? .left : .right
        }
        return dy < 0 ? .up : .down
    }

    public static func character(for base: String, direction: Direction) -> String {
        guard let row = flickTable[base], row.count == 5 else { return base }
        switch direction {
        case .center: return row[0]
        case .left: return row[1]
        case .up: return row[2]
        case .right: return row[3]
        case .down: return row[4]
        }
    }

    /// Long-press / VoiceOver variant characters (`[left, up, right, down]`) for a Kana key.
    public static func variants(for base: String) -> [String]? {
        guard let row = flickTable[base], row.count > 1 else { return nil }
        return Array(row.dropFirst())
    }

    /// Cycles to the next character in the same 12-key row when multi-tapping `baseKey`.
    public static func cycleTap(current: Character, baseKey: String) -> Character? {
        guard let row = flickTable[baseKey], !row.isEmpty else { return nil }
        let currentStr = String(current)
        guard let idx = row.firstIndex(of: currentStr) else { return nil }
        return row[(idx + 1) % row.count].first
    }

    /// Cycles dakuten (`゛`), handakuten (`゜`), and small-kana (`小`) forms of `char`.
    public static func toggleDakutenSmall(_ char: Character) -> Character? {
        dakutenCycle[char]
    }
}
