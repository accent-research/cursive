import Foundation

/// Two words typed as one (`Autocorrection+NoisyChannel.swift` scores them): joined up, or with a
/// letter by the space bar in place of the space (user, 2026-11-13 and 2026-11-14).
extension Autocorrection {
    /// The letters on the row above the space bar, which a thumb aiming for it hits.
    static var spaceBarNeighbours: Set<Character> {
        TypingLayout.current.spaceBarNeighbours
    }
}

extension Autocorrection {
    /// One way to read a word as two: joined up, or with a letter by the space bar for the
    /// space (`isSlip`); `frequency` is the less common side's.
    struct SlipSplit {
        var left: String
        var right: String
        var frequency: Float
        var isSlip: Bool
    }

    /// Every way to read `letters` as two words: joined up, or with a letter by the space bar
    /// standing for the space. `frequency` is nil for a word that can't be one of the two.
    static func splits(of letters: [Character], frequency: (String) -> Float?) -> [SlipSplit] {
        var splits: [SlipSplit] = []
        for index in 1 ..< letters.count {
            // Joined up: the two words with nothing between them.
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
            // A slip: the letter at `index` stood for the space.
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
