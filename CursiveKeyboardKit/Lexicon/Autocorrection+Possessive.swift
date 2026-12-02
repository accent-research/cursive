import Foundation

/// A real word never becomes its possessive (user report 2026-12-01: "bars" was autocorrected
/// to "bar's"). Split from `Autocorrection+NoisyChannel.swift` for SwiftLint's file length.
extension Autocorrection {
    /// Words whose "'s" is a contraction ("it's", "let's", "that's"), not a possessive.
    static let contractionHostsOfS: Set<String> = [
        "it", "he", "she", "that", "what", "who", "where", "there", "here", "how", "let", "when", "why",
    ]

    /// `reading` is `typed` with an apostrophe before its final "s", and not a contraction.
    static func isPossessiveOfPlural(_ reading: String, typed: String) -> Bool {
        let plain = reading.lowercased().replacingOccurrences(of: "’", with: "'")
        guard plain.hasSuffix("'s"), plain.replacingOccurrences(of: "'", with: "") == typed else { return false }
        return !contractionHostsOfS.contains(String(plain.dropLast(2)))
    }
}
