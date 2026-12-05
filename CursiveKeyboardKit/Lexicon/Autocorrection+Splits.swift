import Foundation

/// Two words typed as one (`Autocorrection+NoisyChannel.swift` scores them): joined up, with a
/// letter by the space bar in place of the space (user, 2026-11-13 and 2026-11-14), or a space-bar
/// slip combined with one neighbouring-key slip into very common words (`sloppySpaceSlipCost`).
extension Autocorrection {
    /// The letters on the row above the space bar, which a thumb aiming for it hits.
    static var spaceBarNeighbours: Set<Character> {
        TypingLayout.current.spaceBarNeighbours
    }

    static let sloppySplitMinimumFrequency: Float = 195
    static let sloppySplitTwoLetterMinimumFrequency: Float = 215
}

extension Autocorrection {
    /// One way to read a word as two: joined up, or with a letter by the space bar for the
    /// space (`isSlip`); `hasLetterSlip` marks an additional neighbouring-key slip on one side.
    struct SlipSplit {
        var left: String
        var right: String
        var frequency: Float
        var isSlip: Bool
        var hasLetterSlip = false
    }

    /// Every way to read `letters` as two words: joined up, or with a letter by the space bar
    /// standing for the space. `frequency` is nil for a word that can't be one of the two.
    static func splits(of letters: [Character], frequency: (String) -> Float?) -> [SlipSplit] {
        var splits: [SlipSplit] = []
        for index in 1 ..< letters.count {
            let left = String(letters[..<index])
            if index <= letters.count - 2, let leftCount = frequency(left),
               let rightCount = frequency(String(letters[index...]))
            {
                splits.append(SlipSplit(
                    left: left,
                    right: String(letters[index...]),
                    frequency: min(leftCount, rightCount),
                    isSlip: false
                ))
            }
            if index < letters.count - 1, spaceBarNeighbours.contains(letters[index]),
               let leftCount = frequency(left), let rightCount = frequency(String(letters[(index + 1)...]))
            {
                splits.append(SlipSplit(
                    left: left, right: String(letters[(index + 1)...]),
                    frequency: min(leftCount, rightCount), isSlip: true
                ))
            }
        }
        return splits
    }

    /// Space-bar slip (`xcvbnm`) plus one neighbouring-key slip in either the left or right word,
    /// restricted to very common words ("withbthr" → "with the", "fkbyiu" → "do you").
    static func sloppySpaceSplits(
        of letters: [Character],
        frequency: (String) -> Float?
    ) -> [SlipSplit] {
        guard letters.count >= 5 else { return [] }
        let neighbours = TypingLayout.neighbours
        func highFrequency(_ word: String) -> Float? {
            guard let freq = frequency(word) else { return nil }
            let minimum = word.count == 2 ? sloppySplitTwoLetterMinimumFrequency : sloppySplitMinimumFrequency
            return freq >= minimum ? freq : nil
        }
        var bestByPair: [String: SlipSplit] = [:]
        func offer(_ left: String, _ right: String, _ freq: Float) {
            let key = left + " " + right
            if let old = bestByPair[key], old.frequency >= freq { return }
            bestByPair[key] = SlipSplit(left: left, right: right, frequency: freq, isSlip: true, hasLetterSlip: true)
        }
        func variants(of chars: [Character]) -> [String] {
            guard chars.count >= 2 else { return [] }
            var list: [String] = []
            for pos in chars.indices {
                guard let ascii = chars[pos].asciiValue, ascii >= 97, ascii <= 122 else { continue }
                for near in neighbours[Int(ascii - 97)] {
                    var copy = chars
                    copy[pos] = Character(UnicodeScalar(near + 97))
                    list.append(String(copy))
                }
            }
            return list
        }
        for index in 1 ..< (letters.count - 1) where spaceBarNeighbours.contains(letters[index]) {
            let leftChars = Array(letters[..<index]), rightChars = Array(letters[(index + 1)...])
            let leftExact = String(leftChars), rightExact = String(rightChars)
            if let leftFreq = highFrequency(leftExact) {
                for candidate in variants(of: rightChars) {
                    if let rightFreq = highFrequency(candidate) {
                        offer(leftExact, candidate, min(leftFreq, rightFreq))
                    }
                }
            }
            if let rightFreq = highFrequency(rightExact) {
                for candidate in variants(of: leftChars) {
                    if let leftFreq = highFrequency(candidate) {
                        offer(candidate, rightExact, min(leftFreq, rightFreq))
                    }
                }
            }
        }
        return Array(bestByPair.values)
    }

    /// Two-word readings: joined up, a letter by the space bar for the space, or (in context when
    /// no strong single-slip word exists) a space-bar slip plus one neighbouring-key slip.
    static func splitReadings(
        _ lower: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        allowSloppySplit: Bool = false,
        model: ChannelModel = .standard
    ) -> [Reading] {
        guard lower.count >= 4, lower.allSatisfy(\.isLetter) else { return [] }
        func frequency(_ word: String) -> Float? {
            if word.count == 1 {
                guard word == "a" || word == "i" else { return nil }
            }
            guard !isDemoted(word) else { return nil }
            if isUserWord(word) {
                return 255
            }
            let found = lexicons.flatMap { $0.lookup(word) }
                .filter { $0.spelling.lowercased() == word && !isAcronym($0.spelling, typed: word) }
            guard let best = found.map({ Float($0.frequency) }).max() else { return nil }
            return word.count == 2 && best < shortMinimumScore ? nil : best
        }
        let chars = Array(lower)
        var exact = splits(of: chars, frequency: frequency).filter { split in
            min(frequency(split.left) ?? 0, frequency(split.right) ?? 0) >= splitMinimumFrequency
                || isUserWord(split.left) || isUserWord(split.right)
        }
        var seenPairs = Set(exact.map { $0.left + " " + $0.right })
        if allowSloppySplit {
            for slip in sloppySpaceSplits(of: chars, frequency: frequency)
                where seenPairs.insert(slip.left + " " + slip.right).inserted
            {
                exact.append(slip)
            }
        }
        return exact.map { split in
            let channel: Float = if split.hasLetterSlip {
                model.sloppySpaceSlipCost
            } else {
                split.isSlip ? model.spaceSlipCost : model.joinCost
            }
            return Reading(
                text: split.left + " " + split.right, words: [split.left, split.right],
                channel: channel,
                frequencies: [frequency(split.left) ?? 0, frequency(split.right) ?? 0]
            )
        }
    }

    /// The context model has no hyphenated words: "built-in" scores as "built" then "in".
    static func splitHyphenated(_ readings: inout [Reading]) {
        for index in readings.indices where readings[index].words.count == 1 && readings[index].text.contains("-") {
            let parts = readings[index].text.lowercased().split(separator: "-").map(String.init)
            if parts.count == 2 {
                readings[index].words = parts
                readings[index].frequencies.append(0)
            }
        }
    }
}
