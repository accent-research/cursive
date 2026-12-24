import Foundation

/// Standard Mandarin Hanyu Pinyin syllable table and DP segmentation (`docs/roadmap.md`).
public extension PinyinComposer {
    static let validSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen",
        "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci",
        "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding",
        "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan",
        "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan",
        "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "jv", "jvan", "jve", "jvn",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan",
        "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin",
        "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lvan", "lve", "lvn",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming",
        "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin",
        "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nvan", "nve", "nvn",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po",
        "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "qv", "qvan", "qve", "qvn",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei",
        "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si",
        "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou",
        "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "xv", "xvan", "xve", "xvn",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "yv", "yvan", "yve", "yvn",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe",
        "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun",
        "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
    ]

    static let syllablePrefixes: Set<String> = {
        var prefixes = Set<String>()
        for syllable in validSyllables {
            var end = syllable.startIndex
            while end < syllable.endIndex {
                end = syllable.index(after: end)
                prefixes.insert(String(syllable[..<end]))
            }
        }
        return prefixes
    }()

    static let syllablesByFirstLetter: [Character: [String]] = {
        var table: [Character: [String]] = [:]
        for syllable in validSyllables.sorted() {
            if let first = syllable.first {
                table[first, default: []].append(syllable)
            }
        }
        return table
    }()

    /// Lowercases input, maps `ü` → `v`, and keeps only `a–z` and `'`.
    static func normalizePinyin(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.utf8.count)
        for char in raw.lowercased() {
            if char == "ü" {
                out.append("v")
            } else if (char >= "a" && char <= "z") || char == "'" {
                out.append(char)
            }
        }
        return out
    }

    /// Segments a raw Pinyin string into syllables, honoring explicit `'` separators and
    /// allowing a trailing partial syllable prefix or abbreviated-initial letters (`zg`, `nh`).
    static func segment(_ raw: String) -> [String] {
        let normalized = normalizePinyin(raw)
        guard !normalized.isEmpty else { return [] }
        var result: [String] = []
        for chunk in normalized.split(separator: "'") {
            result.append(contentsOf: segmentChunk(Array(chunk)))
        }
        return result
    }

    /// Joins segmented syllables with `'` separators for pre-edit display.
    static func formattedPreedit(_ raw: String) -> String {
        segment(raw).joined(separator: "'")
    }

    private static func segmentChunk(_ chars: [Character]) -> [String] {
        let count = chars.count
        guard count > 0 else { return [] }
        let inf = Float.greatestFiniteMagnitude / 4
        var dpCost = [Float](repeating: inf, count: count + 1)
        var prevIndex = [Int](repeating: 0, count: count + 1)
        dpCost[0] = 0

        for start in 0 ..< count where dpCost[start] < inf {
            let maxEnd = min(count, start + 6)
            for end in (start + 1) ... maxEnd {
                let piece = String(chars[start ..< end])
                let stepCost: Float
                if validSyllables.contains(piece) {
                    stepCost = 10 - Float(piece.count) * 0.1
                } else if end == count, syllablePrefixes.contains(piece) {
                    stepCost = 15
                } else if piece.count == 1 {
                    stepCost = 25
                } else {
                    continue
                }
                let candidateCost = dpCost[start] + stepCost
                if candidateCost < dpCost[end] {
                    dpCost[end] = candidateCost
                    prevIndex[end] = start
                }
            }
        }
        var pieces: [String] = []
        var cursor = count
        while cursor > 0 {
            let start = prevIndex[cursor]
            pieces.append(String(chars[start ..< cursor]))
            cursor = start
        }
        pieces.reverse()
        return pieces
    }
}
