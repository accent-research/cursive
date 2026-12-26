import Foundation

extension ScriptAlphabet {
    struct ScriptTable: Sendable {
        let primaryScalars: [UnicodeScalar]
        let primaryIndex: [UnicodeScalar: UInt8]
        let foldMap: [UnicodeScalar: [UInt8]]
    }

    private static let latinTable = makeTable("abcdefghijklmnopqrstuvwxyz")
    private static let cyrillicTable = makeTable(
        "абвгдежзийклмнопрстуфхцчшщъыьэюяјљњћђџѕєїґ",
        folds: [
            "ё": "е", "і": "и", "ў": "у", "ѓ": "г", "ќ": "к",
            "ә": "а", "ғ": "г", "қ": "к", "ң": "н", "ө": "о",
            "ұ": "у", "ү": "у", "һ": "х", "ҳ": "х", "ҷ": "ч",
            "ӣ": "и", "ӯ": "у",
        ]
    )
    private static let greekTable = makeTable(
        "αβγδεζηθικλμνξοπρστυφχψω",
        folds: [
            "ς": "σ", "ά": "α", "έ": "ε", "ή": "η", "ί": "ι",
            "ϊ": "ι", "ΐ": "ι", "ό": "ο", "ύ": "υ", "ϋ": "υ",
            "ΰ": "υ", "ώ": "ω",
        ]
    )
    private static let armenianTable = makeTable(
        "աբգդեզէըթժիլխծկհձղճմյնշոչպջռսվտրցւփքօֆ",
        folds: ["և": "եվ"]
    )
    private static let georgianTable = makeTable("აბგდევზთიკლმნოპჟრსტუფქღყშჩცძწჭხჯჰ")
    private static let hebrewTable = makeTable("אבגדהוזחטיכלמנסעפצקרשתךםןףץ")
    private static let arabicTable = makeTable(
        "ابتثجحخدذرزسشصضطظعغفقكلمنهويءةىؤئپچژگ",
        folds: [
            "أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا",
            "ک": "ك", "ی": "ي", "ے": "ي",
            "ۀ": "ه", "ہ": "ه", "ھ": "ه",
            "ٹ": "ت", "ڈ": "د", "ڑ": "ر", "ں": "ن",
        ]
    )
    private static let hangulTable = makeTable(
        "ㅂㅈㄷㄱㅅㅁㄴㅇㄹㅎㅋㅌㅊㅍㅛㅕㅑㅐㅔㅗㅓㅏㅣㅠㅜㅡ",
        folds: [
            "ㅃ": "ㅂ", "ㅉ": "ㅈ", "ㄸ": "ㄷ", "ㄲ": "ㄱ", "ㅆ": "ㅅ",
            "ㅒ": "ㅐ", "ㅖ": "ㅔ",
            "ㅘ": "ㅗㅏ", "ㅙ": "ㅗㅐ", "ㅚ": "ㅗㅣ",
            "ㅝ": "ㅜㅓ", "ㅞ": "ㅜㅔ", "ㅟ": "ㅜㅣ", "ㅢ": "ㅡㅣ",
            "ㄳ": "ㄱㅅ", "ㄵ": "ㄴㅈ", "ㄶ": "ㄴㅎ", "ㄺ": "ㄹㄱ",
            "ㄻ": "ㄹㅁ", "ㄼ": "ㄹㅂ", "ㄽ": "ㄹㅅ", "ㄾ": "ㄹㅌ",
            "ㄿ": "ㄹㅍ", "ㅀ": "ㄹㅎ", "ㅄ": "ㅂㅅ",
        ]
    )

    private static let thaiTable = makeTable("กขฃคฅฆงจฉชซฌญฎฏฐฑฒณดตถทธนบปผฝพฟภมยรฤลฦวศษสหฬอฮะัาำิีึืุูเแโใไๅ")

    static let hangulLeadKeys: [[UInt8]] = makeHangulKeys([
        "ㄱ", "ㄱ", "ㄴ", "ㄷ", "ㄷ", "ㄹ", "ㅁ", "ㅂ", "ㅂ", "ㅅ",
        "ㅅ", "ㅇ", "ㅈ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ])
    static let hangulVowelKeys: [[UInt8]] = makeHangulKeys([
        "ㅏ", "ㅐ", "ㅑ", "ㅐ", "ㅓ", "ㅔ", "ㅕ", "ㅔ", "ㅗ", "ㅗㅏ",
        "ㅗㅐ", "ㅗㅣ", "ㅛ", "ㅜ", "ㅜㅓ", "ㅜㅔ", "ㅜㅣ", "ㅠ", "ㅡ", "ㅡㅣ", "ㅣ",
    ])
    static let hangulTailKeys: [[UInt8]] = makeHangulKeys([
        "", "ㄱ", "ㄱ", "ㄱㅅ", "ㄴ", "ㄴㅈ", "ㄴㅎ", "ㄷ", "ㄹ", "ㄹㄱ",
        "ㄹㅁ", "ㄹㅂ", "ㄹㅅ", "ㄹㅌ", "ㄹㅍ", "ㄹㅎ", "ㅁ", "ㅂ", "ㅂㅅ", "ㅅ",
        "ㅅ", "ㅇ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ])

    static func tables(for script: ScriptAlphabet) -> ScriptTable {
        switch script {
        case .latin: latinTable
        case .cyrillic: cyrillicTable
        case .greek: greekTable
        case .armenian: armenianTable
        case .georgian: georgianTable
        case .hebrew: hebrewTable
        case .arabic: arabicTable
        case .hangul: hangulTable
        case .thai: thaiTable
        }
    }

    static func decomposeHangulSyllable(_ value: UInt32) -> [UInt8]? {
        let index = Int(value - 0xAC00)
        let lead = index / 588
        let vowel = (index % 588) / 28
        let tail = index % 28
        guard lead < hangulLeadKeys.count, vowel < hangulVowelKeys.count, tail < hangulTailKeys.count else {
            return nil
        }
        return hangulLeadKeys[lead] + hangulVowelKeys[vowel] + hangulTailKeys[tail]
    }

    private static func makeTable(_ primary: String, folds: [UnicodeScalar: String] = [:]) -> ScriptTable {
        let scalars = Array(primary.unicodeScalars)
        var index: [UnicodeScalar: UInt8] = [:]
        index.reserveCapacity(scalars.count)
        for (offset, scalar) in scalars.enumerated() {
            index[scalar] = UInt8(offset)
        }
        var foldMap: [UnicodeScalar: [UInt8]] = [:]
        foldMap.reserveCapacity(folds.count)
        for (source, target) in folds {
            let mapped = target.unicodeScalars.compactMap { index[$0] }
            if mapped.count == target.unicodeScalars.count, !mapped.isEmpty {
                foldMap[source] = mapped
            }
        }
        return ScriptTable(primaryScalars: scalars, primaryIndex: index, foldMap: foldMap)
    }

    private static func makeHangulKeys(_ sequences: [String]) -> [[UInt8]] {
        let index = hangulTable.primaryIndex
        return sequences.map { seq in
            seq.unicodeScalars.compactMap { index[$0] }
        }
    }
}
