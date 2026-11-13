import Foundation
import Synchronization

/// The letters layer's keys for each `LetterLayout`, and what typing needs from its geometry.
extension LetterLayout {
    /// QWERTY-shaped layouts: the three rows as typed (punctuation in them is ordinary keys).
    /// Mobile forms: Dvorak keeps ' , . on its top row; Colemak and Workman put ' where the
    /// desktop layouts have ;.
    var rowStrings: [String] {
        switch self {
        case .qwerty: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .dvorak: ["',.pyfgcrl", "aoeuidhtns", "qjkxbmwvz"]
        case .colemak: ["qwfpgjluy'", "arstdhneio", "zxcvbkm"]
        case .colemakDH: ["qwfpbjluy'", "arstgmneio", "zxcdvkh"]
        case .workman: ["qdrwbjfup'", "ashtgyneoi", "zxmcvkl"]
        // FUTO's grid (`swipe-5/layouts/*.json`): 4, 6, 6, 6, 4 keys.
        case .kasroz: ["gdnm", "kasroz", "hetiuf", "yclpbq", "wvxj"]
        case .clearflow: ["qwcj", "yohevu", "xrtalb", "fsindz", "pmgk"]
        }
    }

    /// The QWERTY key in the same place as `character` on this layout (for symbol holds),
    /// nil if QWERTY has none there. Itself on QWERTY and on the grid, which keeps symbols by
    /// letter; also itself for anything not on the letter rows.
    func qwertyCounterpart(of character: String) -> String? {
        guard self != .qwerty, !isGrid, let char = character.first, character.count == 1 else { return character }
        let rows = rowStrings.map(Array.init)
        let qwerty = LetterLayout.qwerty.rowStrings.map(Array.init)
        for (r, row) in rows.enumerated() {
            if let index = row.firstIndex(of: char) {
                return qwerty[r].indices.contains(index) ? String(qwerty[r][index]) : nil
            }
        }
        return character
    }

    /// The letters just above the space bar, which a thumb aiming for it hits instead
    /// (`Autocorrection.spaceSlip`).
    public var spaceBarNeighbours: Set<Character> {
        switch self {
        case .qwerty: Set("xcvbnm")
        case .dvorak: Set("jkxbmw")
        case .colemak: Set("xcvbkm")
        case .colemakDH: Set("xcdvkh")
        case .workman: Set("xmcvkl")
        case .kasroz: Set("wvxj")
        case .clearflow: Set("pmgk")
        }
    }

    /// Each letter's neighbouring keys (letters as 0–25): those touching it.
    /// QWERTY-shaped rows are taken as offset by about half a key, so a key touches keys i and
    /// i+1 in the row above and i-1 and i below (QWERTY's table since 2026-11-10, unchanged).
    /// The grid's rows are aligned columns, so all eight keys around one count, diagonals too.
    var neighbourTable: [[UInt8]] {
        let rows = rowStrings.map { Array($0) }
        func letter(_ char: Character) -> UInt8? {
            char.isASCII && char.isLetter ? UInt8(char.asciiValue! - 97) : nil
        }
        var table = [[UInt8]](repeating: [], count: 26)
        if isGrid {
            // Columns: the 4-key rows sit one column in.
            func column(_ row: Int, _ index: Int) -> Int {
                index + (rows[row].count == 4 ? 1 : 0)
            }
            for (r, row) in rows.enumerated() {
                for (i, char) in row.enumerated() {
                    guard let me = letter(char) else { continue }
                    var near: [UInt8] = []
                    for (r2, row2) in rows.enumerated() where abs(r2 - r) <= 1 {
                        for (i2, other) in row2.enumerated() where other != char {
                            if abs(column(r2, i2) - column(r, i)) <= 1, let them = letter(other) {
                                near.append(them)
                            }
                        }
                    }
                    table[Int(me)] = near.sorted()
                }
            }
            return table
        }
        for (r, row) in rows.enumerated() {
            for (i, char) in row.enumerated() {
                guard let me = letter(char) else { continue }
                var near: [UInt8] = []
                func add(_ row: Int, _ index: Int) {
                    if rows[row].indices.contains(index), let them = letter(rows[row][index]) {
                        near.append(them)
                    }
                }
                add(r, i - 1)
                add(r, i + 1)
                if r > 0 {
                    add(r - 1, i)
                    add(r - 1, i + 1)
                }
                if r < rows.count - 1 {
                    add(r + 1, i - 1)
                    add(r + 1, i)
                }
                table[Int(me)] = near
            }
        }
        return table
    }
}

/// The layout in use for typing corrections (neighbouring keys, the keys above the space bar).
/// The keyboard sets it from the settings; everything else reads it.
public nonisolated enum TypingLayout {
    private static let state = Mutex<(layout: LetterLayout, neighbours: [[UInt8]])>(
        (.qwerty, LetterLayout.qwerty.neighbourTable)
    )

    public static var current: LetterLayout {
        state.withLock { $0.layout }
    }

    public static func set(_ layout: LetterLayout) {
        state.withLock { value in
            guard value.layout != layout else { return }
            value = (layout, layout.neighbourTable)
        }
    }

    static var neighbours: [[UInt8]] {
        state.withLock { $0.neighbours }
    }
}
