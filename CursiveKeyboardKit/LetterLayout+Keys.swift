import Foundation
import Synchronization

/// Normalized 2D coordinates in key-pitch units (1.0 horizontally = one key pitch, 1.0 vertically = one row pitch).
public nonisolated struct TapPoint: Equatable, Sendable {
    public var x: Float
    public var y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }
}

/// Ephemeral touch locations for the single word currently being tapped, paired with the 26 letter
/// key centres (`a`–`z`) in the same key-pitch frame. Exists only in RAM for the current word.
public nonisolated struct TapContext: Equatable, Sendable {
    public var points: [TapPoint]
    public var keyCentres: [TapPoint]
    /// Session-learned calibration offsets applied to `keyCentres` (roadmap §4 Priority 2),
    /// nil when no calibration is available.
    public var calibratedCentres: [TapPoint]?

    public init(points: [TapPoint], keyCentres: [TapPoint], calibratedCentres: [TapPoint]? = nil) {
        self.points = points
        self.keyCentres = keyCentres
        self.calibratedCentres = calibratedCentres
    }

    /// The centres spatial scoring should use: calibrated when present, physical otherwise.
    public var effectiveCentres: [TapPoint] { calibratedCentres ?? keyCentres }
}

/// The letters layer's keys for each `LetterLayout`, and what typing needs from its geometry.
extension LetterLayout {
    public var script: ScriptAlphabet {
        switch self {
        case .jcuken, .jcukenFull, .kazakhCyrillic, .ukrainianJcuken, .belarusianJcuken,
             .bulgarianPhonetic, .bulgarianBDS, .serbianCyrillic, .macedonianCyrillic, .mongolianCyrillic:
            .cyrillic
        case .greek:
            .greek
        case .armenian:
            .armenian
        case .georgian, .georgianFull:
            .georgian
        case .hebrew:
            .hebrew
        case .arabic, .persian, .urdu:
            .arabic
        case .korean2Beolsik:
            .hangul
        case .thaiKedmanee:
            .thai
        default:
            .latin
        }
    }

    /// True when the layout displays a Shift key (hidden only for truly unicameral layouts
    /// without shifted letter variants: Hebrew, Arabic-script, and 33-key Georgian).
    public var hasShiftKey: Bool {
        script != .hebrew && script != .arabic && self != .georgianFull && self != .zhuyin && self != .japaneseKana
    }

    /// QWERTY-shaped and non-Latin rows as typed (punctuation in them is ordinary keys).
    /// Mobile forms: Dvorak keeps ' , . on its top row; Colemak and Workman put ' where the
    /// desktop layouts have ;.
    public var rowStrings: [String] {
        switch self {
        case .qwerty: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .qwertySpanish: ["qwertyuiop", "asdfghjklñ", "zxcvbnm"]
        case .qwertyTurkish: ["qwertyuıopğü", "asdfghjklşi", "zxcvbnmöç"]
        case .turkishF: ["fgğıodrnhpqw", "uieaütkmlyş", "jövcçzsbx"]
        case .qwertyNordicAao: ["qwertyuiopå", "asdfghjklöä", "zxcvbnm"]
        case .qwertyNorwegian: ["qwertyuiopå", "asdfghjkløæ", "zxcvbnm"]
        case .qwertyDanish: ["qwertyuiopå", "asdfghjklæø", "zxcvbnm"]
        case .qwertz: ["qwertzuiop", "asdfghjkl", "yxcvbnm"]
        case .qwertzUmlaut: ["qwertzuiopü", "asdfghjklöä", "yxcvbnm"]
        case .azerty: ["azertyuiop", "qsdfghjklm", "wxcvbn'"]
        case .bepo: ["bépoèvdljzw", "auiectsrnmç", "êàyxkqghf"]
        case .neo2: ["xvlcwkhgfqß", "uiaeosnrtdy", "üöäpzbmj"]
        case .dvorak: ["',.pyfgcrl", "aoeuidhtns", "qjkxbmwvz"]
        case .dvorakGerman: ["äöüpyfgcrl", "aoeuidhtns", "qjkxbmwvz"]
        case .dvorakSpanish: ["',.pyfgchl", "aoeuidrtnsñ", "qjkxbmwvz"]
        case .nativo: ["ç,.hxwltcp", "ieaoumdsrn", "yjbkqvgfz"]
        case .colemak: ["qwfpgjluy'", "arstdhneio", "zxcvbkm"]
        case .colemakDH: ["qwfpbjluy'", "arstgmneio", "zxcdvkh"]
        case .workman: ["qdrwbjfup'", "ashtgyneoi", "zxmcvkl"]
        // FUTO's grid (`swipe-5/layouts/*.json`): 4, 6, 6, 6, 4 keys.
        case .kasroz: ["gdnm", "kasroz", "hetiuf", "yclpbq", "wvxj"]
        case .clearflow: ["qwcj", "yohevu", "xrtalb", "fsindz", "pmgk"]
        default: Self.extendedRowStrings(for: self)
        }
    }

    private static func extendedRowStrings(for layout: LetterLayout) -> [String] {
        switch layout {
        case .jcuken: ["йцукенгшщзх", "фывапролджэ", "ячсмитьбю"]
        case .jcukenFull: ["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбюё"]
        case .kazakhCyrillic: ["әіңғүұқөһ", "йцукенгшщзх", "фывапролджэ", "ячсмитьбю"]
        case .ukrainianJcuken: ["йцукенгшщзхї", "фівапролджє", "ячсмитьбю"]
        case .belarusianJcuken: ["йцукенгшўзх'", "фывапролджэ", "ячсмітьбю"]
        case .bulgarianPhonetic: ["явертъуиопш", "асдфгхйклчщ", "зьцжбнмю"]
        case .bulgarianBDS: ["уеишщксдзц", "ьяаожгтнвмч", "юйъфхпрлб"]
        case .serbianCyrillic: ["љњертзуиопш", "асдфгхјклчћ", "џцвбнмђж"]
        case .macedonianCyrillic: ["љњертѕуиопш", "асдфгхјклчќ", "џцвбнмѓжз"]
        case .mongolianCyrillic: ["фцужэнгшүзк", "йыбөахролдп", "ячёсмитьвю"]
        case .greek: ["ςερτυθιοπ", "ασδφγηξκλ", "ζχψωβνμ"]
        case .armenian: ["էթփձջևռչճժ", "քոերտըւիօպ", "ասդֆգհյկլխ", "զղցվբնմշծ"]
        case .georgian: ["ქწერტყუიოპ", "ასდფგჰჯკლ", "ზხცვბნმ"]
        case .georgianFull: ["ჭღთშჟძჩ", "ქწერტყუიოპ", "ასდფგჰჯკლ", "ზხცვბნმ"]
        case .hebrew: ["קראטוןםפ", "שדגכעיחלךף", "זסבהנמצתץ"]
        case .arabic: ["ضصثقفغعهخحجد", "شسيبلاتنمكط", "ئءؤرذىةوزظ"]
        case .persian: ["ضصثقفغعهخحجچ", "شسیبلاتنمکگ", "ظطزرذدپوژء"]
        case .urdu: ["قوعرتےءیہپ", "اسدفگحجکلٹ", "زشچطبنمڈڑھ", "ذصضظثخغژں"]
        case .korean2Beolsik: ["ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔ", "ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", "ㅋㅌㅊㅍㅠㅜㅡ"]
        case .zhuyin: ["ㄅㄉˇˋㄓˊ˙ㄚㄞㄢㄦ", "ㄆㄊㄍㄐㄔㄗㄧㄛㄟㄣ", "ㄇㄋㄎㄑㄕㄘㄨㄜㄠㄤ", "ㄈㄌㄏㄒㄖㄙㄩㄝㄡㄥ"]
        case .japaneseKana: ["あかさ", "たなは", "まやら", "゛わ、"]
        case .devanagariInScript: ["अआइईउऊएऐओऔ", "ौैाीूबहगदजड", "ोे्िुपरकतचट", "ंमनवलसयश"]
        case .thaiKedmanee: ["ภถุึคตจขช", "ๆไำพะัีรนยบล", "ฟหกดเ้่าสวง", "ผปแอิืทมใฝ"]
        case .qwertyEstonian: ["qwertyuiopüõ", "asdfghjklöä", "zxcvbnm"]
        case .icelandic: ["qwertyuiopð", "asdfghjklæ", "zxcvbnmþ"]
        case .azerbaijani: ["qwertyuiopöğ", "asdfghjklıəç", "zxcvbnmşü"]
        case .uzbekLatin: ["qwertyuiopʻ", "asdfghjkl", "zxcvbnm"]
        default: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        }
    }

    /// The QWERTY key in the same place as `character` on this layout (for symbol holds),
    /// nil if QWERTY has none there. Itself on QWERTY and on the grid, which keeps symbols by
    /// letter; also itself for anything not on the letter rows.
    func qwertyCounterpart(of character: String) -> String? {
        guard self != .qwerty, !isGrid, let char = character.first, character.count == 1 else { return character }
        let rows = rowStrings.map(Array.init)
        let qwerty = LetterLayout.qwerty.rowStrings.map(Array.init)
        for (rowIndex, row) in rows.enumerated() {
            if let index = row.firstIndex(of: char) {
                let qwertyRow = rows.count == 4 ? rowIndex - 1 : rowIndex
                guard qwerty.indices.contains(qwertyRow), qwerty[qwertyRow].indices.contains(index) else {
                    return nil
                }
                return String(qwerty[qwertyRow][index])
            }
        }
        return character
    }

    /// The letters just above the space bar, which a thumb aiming for it hits instead
    /// (`Autocorrection.spaceSlip`).
    public var spaceBarNeighbours: Set<Character> {
        switch self {
        case .qwerty, .qwertySpanish, .qwertyTurkish, .qwertyNordicAao, .qwertyNorwegian, .qwertyDanish,
             .qwertz, .qwertzUmlaut, .qwertyEstonian, .icelandic, .azerbaijani, .uzbekLatin:
            Set("xcvbnm")
        case .turkishF: Set("vcçzsb")
        case .azerty: Set("xcvbn")
        case .bepo: Set("yxkqgh")
        case .neo2: Set("äpzbm")
        case .dvorak, .dvorakGerman, .dvorakSpanish: Set("jkxbmw")
        case .nativo: Set("jbkqvg")
        case .colemak: Set("xcvbkm")
        case .colemakDH: Set("xcdvkh")
        case .workman: Set("xmcvkl")
        case .kasroz: Set("wvxj")
        case .clearflow: Set("pmgk")
        default:
            Self.defaultSpaceBarNeighbours(for: rowStrings.last ?? "")
        }
    }

    private static func defaultSpaceBarNeighbours(for bottomRow: String) -> Set<Character> {
        let chars = Array(bottomRow)
        guard chars.count > 2 else { return Set(chars) }
        return Set(chars.dropFirst().dropLast(chars.count >= 9 ? 1 : 0))
    }

    /// Pitch-normalized 2D centres for the layout's script matching `KeyboardLayout.upperRows` and
    /// `KeyboardView.layoutSubviews` (7-key bottom rows sit between 1.4-unit shift and backspace,
    /// so `z`–`m` align directly beneath `s`–`k` at `x = 1.5 ... 7.5`).
    public var keyCentres: [TapPoint] {
        let rows = rowStrings.map(Array.init)
        let alpha = script
        let sentinel = alpha == .latin ? TapPoint(x: 0, y: 0) : TapPoint(x: .nan, y: .nan)
        var centres = [TapPoint](repeating: sentinel, count: alpha.alphabetSize)
        if isGrid {
            for (rowIndex, row) in rows.enumerated() {
                let startX: Float = row.count == 4 ? 1 : 0
                for (i, char) in row.enumerated() {
                    if let idx = alpha.primaryKeyIndex(for: String(char)) {
                        centres[Int(idx)] = TapPoint(x: startX + Float(i), y: Float(rowIndex))
                    }
                }
            }
            return centres
        }
        let lastCount = rows.last?.count ?? 7
        let maxUpper = rows.dropLast().map(\.count).max() ?? 10
        let maxColumns = Float(max(10, maxUpper, lastCount >= 9 ? lastCount + 2 : 10))
        for (rowIndex, row) in rows.enumerated() {
            let startX = (maxColumns - Float(row.count)) * 0.5
            for (i, char) in row.enumerated() {
                if let idx = alpha.primaryKeyIndex(for: String(char)) {
                    centres[Int(idx)] = TapPoint(x: startX + Float(i), y: Float(rowIndex))
                }
            }
        }
        return centres
    }

    /// Pitch-normalized 2D centres for `a`–`z`: phone layout by default, or the iPad's full-width
    /// layout when `padFullWidth` is true (`1.25`-unit Tab, `1.55`-unit Caps Lock, `2.0`-unit Left Shift).
    public func keyCentres(padFullWidth: Bool) -> [TapPoint] {
        if padFullWidth, !isGrid {
            return KeyboardLayout.padKeyCentres(for: self)
        }
        return keyCentres
    }

    /// Physical neighbours (`|dx| <= 1.01, |dy| <= 1.01` in `keyCentres`) beyond `neighbourTable`.
    var diagonalNeighbours: [[UInt8]] {
        diagonalNeighbours(padFullWidth: false)
    }

    func diagonalNeighbours(padFullWidth: Bool) -> [[UInt8]] {
        let standard = neighbourTable(padFullWidth: padFullWidth)
        let centres = keyCentres(padFullWidth: padFullWidth)
        let count = script.alphabetSize
        var extra = [[UInt8]](repeating: [], count: count)
        guard !isGrid else { return extra }
        for lhs in 0 ..< count where !centres[lhs].x.isNaN {
            let known = Set(standard[lhs])
            var row: [UInt8] = []
            for rhs in 0 ..< count where rhs != lhs && !known.contains(UInt8(rhs)) && !centres[rhs].x.isNaN {
                if abs(centres[lhs].y - centres[rhs].y) <= 1.01, abs(centres[lhs].x - centres[rhs].x) <= 1.01 {
                    row.append(UInt8(rhs))
                }
            }
            extra[lhs] = row
        }
        return extra
    }

    /// Each letter's neighbouring keys: those touching it.
    /// Phone QWERTY-shaped rows use the historical half-stagger table; full-width iPad rows use
    /// physical overlap from `padKeyCentres` (accounting for Tab, Caps Lock, and Shift staggers).
    func neighbourTable(padFullWidth: Bool) -> [[UInt8]] {
        guard padFullWidth, !isGrid else { return neighbourTable }
        let centres = keyCentres(padFullWidth: true)
        let count = script.alphabetSize
        var table = [[UInt8]](repeating: [], count: count)
        for lhs in 0 ..< count where !centres[lhs].x.isNaN {
            var near: [UInt8] = []
            for rhs in 0 ..< count where rhs != lhs && !centres[rhs].x.isNaN {
                let dx = abs(centres[lhs].x - centres[rhs].x)
                let dy = abs(centres[lhs].y - centres[rhs].y)
                if (dy < 0.5 && dx <= 1.05) || (dy >= 0.5 && dy <= 1.05 && dx < 1.0) {
                    near.append(UInt8(rhs))
                }
            }
            table[lhs] = near
        }
        return table
    }

    /// Each letter's neighbouring keys: those touching it.
    /// QWERTY-shaped rows are taken as offset by about half a key, so a key touches keys i and
    /// i+1 in the row above and i-1 and i below (QWERTY's table since 2026-11-10, unchanged).
    /// The grid's rows are aligned columns, so all eight keys around one count, diagonals too.
    var neighbourTable: [[UInt8]] {
        let rows = rowStrings.map { Array($0) }
        let alpha = script
        func letter(_ char: Character) -> UInt8? {
            alpha.primaryKeyIndex(for: String(char))
        }
        var table = [[UInt8]](repeating: [], count: alpha.alphabetSize)
        if isGrid {
            return gridNeighbours(rows: rows, letter: letter)
        }
        for (rowIndex, row) in rows.enumerated() {
            for (i, char) in row.enumerated() {
                guard let here = letter(char) else { continue }
                var near: [UInt8] = []
                func add(_ row: Int, _ index: Int) {
                    if rows[row].indices.contains(index), let them = letter(rows[row][index]) {
                        near.append(them)
                    }
                }
                add(rowIndex, i - 1)
                add(rowIndex, i + 1)
                if rowIndex > 0 {
                    add(rowIndex - 1, i)
                    add(rowIndex - 1, i + 1)
                }
                if rowIndex < rows.count - 1 {
                    add(rowIndex + 1, i - 1)
                    add(rowIndex + 1, i)
                }
                table[Int(here)] = near
            }
        }
        return table
    }

    private func gridNeighbours(rows: [[Character]], letter: (Character) -> UInt8?) -> [[UInt8]] {
        var table = [[UInt8]](repeating: [], count: script.alphabetSize)
        func column(_ row: Int, _ index: Int) -> Int {
            index + (rows[row].count == 4 ? 1 : 0)
        }
        for (rowIndex, row) in rows.enumerated() {
            for (i, char) in row.enumerated() {
                guard let here = letter(char) else { continue }
                var near: [UInt8] = []
                for (otherRow, row2) in rows.enumerated() where abs(otherRow - rowIndex) <= 1 {
                    for (otherIndex, other) in row2.enumerated() where other != char {
                        if abs(column(otherRow, otherIndex) - column(rowIndex, i)) <= 1, let them = letter(other) {
                            near.append(them)
                        }
                    }
                }
                table[Int(here)] = near.sorted()
            }
        }
        return table
    }
}

/// The layout in use for typing corrections (neighbouring keys, the keys above the space bar).
/// The keyboard sets it from the settings; everything else reads it.
public nonisolated enum TypingLayout {
    private struct Snapshot: Sendable {
        var layout: LetterLayout
        var isPadFullWidth: Bool
        var customKeyCentres: [TapPoint]?
        var neighbours: [[UInt8]]
        var diagonalNeighbours: [[UInt8]]
        var keyCentres: [TapPoint]

        init(_ layout: LetterLayout, isPadFullWidth: Bool = false, customKeyCentres: [TapPoint]? = nil) {
            self.layout = layout
            self.isPadFullWidth = isPadFullWidth
            self.customKeyCentres = customKeyCentres
            neighbours = layout.neighbourTable(padFullWidth: isPadFullWidth)
            diagonalNeighbours = layout.diagonalNeighbours(padFullWidth: isPadFullWidth)
            keyCentres = customKeyCentres ?? layout.keyCentres(padFullWidth: isPadFullWidth)
        }
    }

    private static let state = Mutex<Snapshot>(Snapshot(.qwerty))

    public static var current: LetterLayout {
        state.withLock { $0.layout }
    }

    public static var isPadFullWidth: Bool {
        state.withLock { $0.isPadFullWidth }
    }

    public static func set(
        _ layout: LetterLayout,
        isPadFullWidth: Bool = false,
        keyCentres: [TapPoint]? = nil
    ) {
        let resolvedCentres = keyCentres?.count == layout.script.alphabetSize ? keyCentres : nil
        state.withLock { value in
            guard value.layout != layout
                || value.isPadFullWidth != isPadFullWidth
                || value.customKeyCentres != resolvedCentres
            else { return }
            value = Snapshot(layout, isPadFullWidth: isPadFullWidth, customKeyCentres: resolvedCentres)
        }
    }

    static var neighbours: [[UInt8]] {
        state.withLock { $0.neighbours }
    }

    static var diagonalNeighbours: [[UInt8]] {
        state.withLock { $0.diagonalNeighbours }
    }

    public static var keyCentres: [TapPoint] {
        state.withLock { $0.keyCentres }
    }
}
