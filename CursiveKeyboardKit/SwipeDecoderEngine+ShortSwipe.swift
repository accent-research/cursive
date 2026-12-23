import Foundation
import os

/// Lift-time short-swipe disambiguation for `0.55–1.0` key-unit strokes (`docs/roadmap.md` Priority 5.3b).
extension SwipeDecoderEngine {
    public func resolveShortSwipe(
        _ path: SwipePath, keys: [SwipeKey], startLetter: String, endLetter: String, context: [String]
    ) -> [String]? {
        guard let startByte = asciiByte(startLetter),
              let endByte = asciiByte(endLetter),
              startByte != endByte
        else { return nil }

        decodeCount.withLock { $0 += 1 }
        return queue.sync {
            guard hasEligibleShortWord(start: startByte, end: endByte) else {
                return nil
            }
            let candidates = run(path, keys: keys, context: context, recording: true)
            guard let top = candidates.first,
                  isEligibleShortDecode(top, start: startByte, end: endByte)
            else {
                lastSwipeScores = [:]
                return nil
            }
            return candidates
        }
    }

    private func asciiByte(_ letter: String) -> UInt8? {
        guard letter.count == 1, let byte = letter.lowercased().utf8.first,
              byte >= 97, byte <= 122
        else { return nil }
        return byte - 97
    }

    private func hasEligibleShortWord(start: UInt8, end: UInt8) -> Bool {
        let reference = [lexicon] + packLexicons
        if reference.contains(where: { hasEligibleReferenceEntry(in: $0, start: start, end: end) }) {
            return true
        }
        let user = [personalLexicon, supplementaryLexicon, learnedLexicon, sessionLexicon].compactMap(\.self)
        return user.contains { hasAnyShortEntry(in: $0, start: start, end: end) }
    }

    private func hasEligibleReferenceEntry(in lexicon: Lexicon, start: UInt8, end: UInt8) -> Bool {
        guard let first = lexicon.child(of: Lexicon.root, letter: start) else { return false }
        if let direct = lexicon.child(of: first, letter: end),
           lexicon.entries(of: direct).contains(where: {
               isAcceptableReferenceEntry($0, length: 2)
           })
        {
            return true
        }
        for middle in lexicon.children(of: first) {
            if let third = lexicon.child(of: middle, letter: end),
               lexicon.entries(of: third).contains(where: {
                   isAcceptableReferenceEntry($0, length: 3)
               })
            {
                return true
            }
        }
        return false
    }

    private func hasAnyShortEntry(in lexicon: Lexicon, start: UInt8, end: UInt8) -> Bool {
        guard let first = lexicon.child(of: Lexicon.root, letter: start) else { return false }
        if let direct = lexicon.child(of: first, letter: end),
           lexicon.entryCount(of: direct) > 0
        {
            return true
        }
        for middle in lexicon.children(of: first) {
            if let third = lexicon.child(of: middle, letter: end),
               lexicon.entryCount(of: third) > 0
            {
                return true
            }
        }
        return false
    }

    private func isAcceptableReferenceEntry(_ entry: Lexicon.Entry, length: Int) -> Bool {
        let lower = entry.spelling.lowercased()
        let isAllUpper = entry.spelling == entry.spelling.uppercased() && entry.spelling != lower
        if isAllUpper && lower != "ok" {
            return false
        }
        let minFreq = length == 2 ? SoftShortSwipe.minTwoLetterFrequency : SoftShortSwipe.minThreeLetterFrequency
        return entry.frequency >= minFreq
    }

    private func isEligibleShortDecode(_ spelling: String, start: UInt8, end: UInt8) -> Bool {
        guard let key = LexiconFormat.key(for: spelling, script: lexicon.script),
              key.count == 2 || key.count == 3,
              key.first == start,
              key.last == end
        else { return false }

        let user = [personalLexicon, supplementaryLexicon, learnedLexicon, sessionLexicon].compactMap(\.self)
        if user.contains(where: { $0.node(forKey: key) != nil }) {
            return true
        }
        let reference = [lexicon] + packLexicons
        return reference.contains { ref in
            guard let node = ref.node(forKey: key) else { return false }
            return ref.entries(of: node).contains { entry in
                entry.spelling.caseInsensitiveCompare(spelling) == .orderedSame
                    && isAcceptableReferenceEntry(entry, length: key.count)
            }
        }
    }
}
