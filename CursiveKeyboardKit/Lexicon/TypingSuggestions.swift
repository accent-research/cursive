import Foundation

/// Suggestions for the word being typed with taps: likely completions of what's typed so far,
/// and likely corrections of it (one edit, or two slips onto neighbouring keys, as in
/// `LearnedWords.isNearMiss`). Ranked by dictionary frequency (0–255 log scale) less a
/// penalty per correction. `Autocorrection` decides when the best one replaces a finished word.
public nonisolated enum TypingSuggestions {
    /// Penalties on the 0–255 frequency scale (about 10 points per doubling of frequency).
    static let punctuationPenalty = 0 // "dont" → "don't": same letters
    static let neighbourSlipPenalty = 25 // a neighbouring key, per slip
    /// Any other single edit (a letter added, missing, or a distant key). Costlier than a
    /// slip: on a touchscreen, hitting the key next door is by far the commonest typo, so
    /// "cadrt" is "cadet" before it's "cart" (2026-11-10, device test).
    static let editPenalty = 50
    /// Two slips onto neighbouring keys: much rarer than one, so more than twice the cost
    /// ("cadrt" isn't "carry").
    static let twoSlipPenalty = 70
    /// A correction of a word that's already in the dictionary must beat it clearly.
    static let knownWordPenalty = 40
    static let maxCorrectedLength = 14
    /// Candidate pool per lexicon and noisy-channel conversion when scoring with a context model
    /// (two independent slips pay roughly twice one slip's log-likelihood, so "cadrt" stays
    /// "cadet" ahead of "cart" and "carry" unless context strongly demands otherwise).
    static let contextualCompletionPool = 64
    static let contextualTypoPrior: Float = -1.2
    static let contextualNatsPerPoint: Float = 0.13

    /// Up to `limit` suggestions for `typed` (best first), cased like `typed`, excluding
    /// `typed` itself. When `contextScores` is supplied and returns log-probabilities for the
    /// candidate pool, completions and typo corrections are ranked in context (`docs/decisions.md`,
    /// 2026-11-28: +9.6 points of keystroke savings on `EnronPersonalizationValidation`).
    public static func suggestions(
        for typed: String,
        lexicons: [Lexicon],
        limit: Int = 2,
        contextScores: (([String]) -> [Float]?)? = nil,
        language: KeyboardLanguage = .enUS
    ) -> [String] {
        guard limit > 0, let key = LexiconFormat.key(for: typed), !lexicons.isEmpty else { return [] }
        let isKnown = lexicons.contains { lexicon in
            lexicon.lookup(typed).contains { $0.spelling == typed || $0.spelling == typed.lowercased() }
        }
        if let elided = elisionSuggestions(
            for: typed, isKnown: isKnown, lexicons: lexicons, limit: limit, language: language
        ) {
            return elided
        }
        if let contextScores,
           let contextual = contextualSuggestions(
               for: typed, key: key, lexicons: lexicons, limit: limit, contextScores: contextScores
           )
        {
            return contextual
        }
        var scores: [String: Int] = [:]
        func offer(_ spelling: String, _ score: Int) {
            guard spelling != typed else { return }
            scores[spelling] = max(scores[spelling] ?? .min, score)
        }
        for lexicon in lexicons {
            for (spelling, frequency) in completions(of: key, in: lexicon, limit: limit + 2) {
                offer(spelling, frequency)
            }
        }
        let extra = isKnown ? knownWordPenalty : 0
        let allowsCapitalised = typed.first?.isUppercase == true
        if let proper = Autocorrection.capitalizedProperNoun(typed, in: lexicons, isEnglish: language.isEnglish) {
            offer(proper, properNounFrequency(for: proper, in: lexicons))
        }
        for (spelling, score) in correctionScores(for: key, lexicons: lexicons) {
            if allowsCapitalised || spelling == spelling.lowercased() {
                offer(spelling, score - extra)
            }
        }
        for (spelling, candidate) in sloppyPrefixCandidates(for: key, lexicons: lexicons, limit: limit + 4) {
            if allowsCapitalised || spelling == spelling.lowercased()
                || (key.count >= 5 && Autocorrection.isProperNoun(spelling, in: lexicons))
            {
                offer(spelling, candidate.frequency - (candidate.penalty + extra))
            }
        }
        let ranked = scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var seen: Set<String> = [typed]
        return ranked.map { cased($0, like: typed) }.filter { seen.insert($0).inserted }.prefix(limit).map(\.self)
    }

    private static func elisionSuggestions(
        for typed: String,
        isKnown: Bool,
        lexicons: [Lexicon],
        limit: Int,
        language: KeyboardLanguage
    ) -> [String]? {
        guard language.usesApostropheElisions, !isKnown, let split = language.splitElision(typed) else {
            return nil
        }
        let stemSuggestions = suggestions(
            for: split.stem, lexicons: lexicons, limit: limit, contextScores: nil, language: language
        ).map { split.prefix + $0 }
        return stemSuggestions.isEmpty ? nil : Array(stemSuggestions.prefix(limit))
    }

    /// Dictionary spellings one correction from `key`, each scored by its frequency less the
    /// correction's penalty (best score per spelling, over all `lexicons`). Includes spellings
    /// with `key`'s own letters, e.g. "don't" for "dont".
    /// With `slipsOnly`, just same-length corrections: one neighbouring-key slip or a swap.
    /// With `addsSlipToEdit`, also a letter added or dropped plus a slip.
    static func correctionScores(
        for key: [UInt8], lexicons: [Lexicon], slipsOnly: Bool = false, addsSlipToEdit: Bool = false
    ) -> [String: Int] {
        guard key.count <= maxCorrectedLength else { return [:] }
        let allowSlipAfterEdit = !slipsOnly && addsSlipToEdit && key.count >= slipAfterEditMinimumLength
        let neighbours = LearnedWords.neighbours
        var scores: [String: Int] = [:]
        for lexicon in lexicons {
            var foundNodes: [Lexicon.NodeID: Int] = [:]
            TrieEditWalker.walk(
                key: key, in: lexicon, neighbours: neighbours,
                slipsOnly: slipsOnly, allowSlipAfterEdit: allowSlipAfterEdit
            ) { node, penalty in
                foundNodes[node] = min(foundNodes[node] ?? .max, penalty)
                return false
            }
            for (node, penalty) in foundNodes {
                for entry in lexicon.entries(of: node) {
                    scores[entry.spelling] = max(scores[entry.spelling] ?? .min, Int(entry.frequency) - penalty)
                }
            }
        }
        return scores
    }

    /// Dictionary spellings one correction from `key`, with their frequency (best over
    /// `lexicons`) and the cheapest correction's penalty: for the noisy-channel autocorrect,
    /// which scores the two apart (2026-11-24). Same candidates as `correctionScores`.
    static func correctionCandidates(
        for key: [UInt8], lexicons: [Lexicon], slipsOnly: Bool = false, addsSlipToEdit: Bool = false
    ) -> [String: (frequency: Int, penalty: Int)] {
        guard key.count <= maxCorrectedLength else { return [:] }
        let allowSlipAfterEdit = !slipsOnly && addsSlipToEdit && key.count >= slipAfterEditMinimumLength
        let neighbours = LearnedWords.neighbours
        var found: [String: (frequency: Int, penalty: Int)] = [:]
        for lexicon in lexicons {
            var foundNodes: [Lexicon.NodeID: Int] = [:]
            TrieEditWalker.walk(
                key: key, in: lexicon, neighbours: neighbours,
                slipsOnly: slipsOnly, allowSlipAfterEdit: allowSlipAfterEdit
            ) { node, penalty in
                foundNodes[node] = min(foundNodes[node] ?? .max, penalty)
                return false
            }
            for (node, penalty) in foundNodes {
                for entry in lexicon.entries(of: node) {
                    let old = found[entry.spelling]
                    found[entry.spelling] = (
                        max(old?.frequency ?? 0, Int(entry.frequency)), min(old?.penalty ?? .max, penalty)
                    )
                }
            }
        }
        return found
    }

    /// The most frequent words starting with `key`, longer than it (best-first search, using
    /// each node's best frequency below to skip whole branches).
    static func completions(of key: [UInt8], in lexicon: Lexicon, limit: Int) -> [(String, Int)] {
        guard let start = lexicon.node(forKey: key) else { return [] }
        return completions(below: start, in: lexicon, limit: limit)
    }

    /// The most frequent words strictly below `start` (best-first search using subtree upper bounds).
    static func completions(below start: Lexicon.NodeID, in lexicon: Lexicon, limit: Int) -> [(String, Int)] {
        var best: [(String, Int)] = []
        func worst() -> Int {
            best.count < limit ? -1 : best[best.count - 1].1
        }
        func visit(_ node: Lexicon.NodeID, depth: Int) {
            guard Int(lexicon.bestFrequency(below: node)) > worst() else { return }
            if depth > 0 {
                for entry in lexicon.entries(of: node) where Int(entry.frequency) > worst() {
                    let position = best.firstIndex { $0.1 < Int(entry.frequency) } ?? best.count
                    best.insert((entry.spelling, Int(entry.frequency)), at: position)
                    if best.count > limit {
                        best.removeLast()
                    }
                }
            }
            // Prune branches below `worst()` before sorting so common prefixes skip most allocations.
            let floor = worst()
            var eligible: [Lexicon.NodeID] = []
            for child in lexicon.children(of: node) where Int(lexicon.bestFrequency(below: child)) > floor {
                eligible.append(child)
            }
            if eligible.isEmpty { return }
            if eligible.count == 1 {
                visit(eligible[0], depth: depth + 1)
                return
            }
            eligible.sort {
                lexicon.bestFrequency(below: $0) > lexicon.bestFrequency(below: $1)
            }
            for child in eligible {
                visit(child, depth: depth + 1)
            }
        }
        visit(start, depth: 0)
        return best
    }

    /// Words this long get edit+slip corrections when finished.
    static let slipAfterEditMinimumLength = 6

    /// Applies the typed word's capitalisation: "Hel" → "Hello", "HEL" → "HELLO".
    static func cased(_ word: String, like typed: String) -> String {
        if typed.count > 1, typed == typed.uppercased(), typed != typed.lowercased() {
            return word.uppercased()
        }
        if typed.first?.isUppercase == true {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }
}
