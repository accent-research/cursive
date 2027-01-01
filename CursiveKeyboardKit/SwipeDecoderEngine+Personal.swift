import Foundation

/// Learned-word boosts and demotions in swipe ranking, and the encoder call, split from
/// `SwipeDecoderEngine.swift`.
extension SwipeDecoderEngine {
    static let personalUnigramPool = 12
    static let personalPairPool = 8
    static let personalSessionPool = 8

    /// Learned-word boosts and demotion penalties. When the context model supplies background
    /// unigram priors, in-dictionary words get their calibrated prior-ratio tilt in
    /// `addContextTerms` instead of an unconditional `ln(1 + uses)` boost (which otherwise
    /// lifts "the" everywhere); out-of-dictionary and personal-dictionary words still receive
    /// the search-stage boost.
    func applyPersonalAdjustments(to candidates: inout [CTCBeamSearch.Candidate]) {
        let probe = candidates.first?.spelling ?? lexicon.spelling(atEntry: 0) ?? "the"
        let usesMarginalUnigrams = (contextModel?.unigramLogProbabilities(of: [probe]).first ?? nil) != nil
        for index in candidates.indices {
            let spelling = candidates[index].spelling
            let isExtraWord = personalWords.contains(spelling)
                || (!LearnedWords.isKnown(spelling, in: lexicon)
                    && !LearnedWords.isKnown(spelling.lowercased(), in: lexicon))
            let uses = (!usesMarginalUnigrams || isExtraWord) ? boostUses(of: spelling) : 0
            if uses > 0 {
                candidates[index].score += Self.learnedBoost * log1p(Double(uses))
            }
            if let penalty = queueDemotionPenalties[spelling] {
                candidates[index].score -= penalty
            }
        }
    }

    static func blendPersonalContext(
        model: any ContextModel,
        unigrams: UserUnigramTable,
        phrases: PhraseTable,
        session: SessionCache = .empty,
        candidates: [String],
        after context: [String]
    ) -> [Float] {
        guard !candidates.isEmpty else { return [] }
        let base = model.logProbabilities(of: candidates, after: context)
        guard !unigrams.isEmpty || !phrases.isEmpty || !session.isEmpty else { return base }
        let priors = model.unigramLogProbabilities(of: candidates)
        let withUnigrams = unigrams.blend(base, of: candidates, unigramLogProbabilities: priors)
        let withPhrases = phrases.blend(withUnigrams, of: candidates, after: context) { index in
            priors[index] == nil && !unigrams.contains(candidates[index]) && !session.contains(candidates[index])
        }
        return session.blend(
            withPhrases, of: candidates, after: context, unigramLogProbabilities: priors,
            knownInUnigrams: { unigrams.contains($0) }
        )
    }

    /// Uses that boost a candidate: its learned/session count (while learning is in use), and at
    /// least the new-word threshold for a personal-dictionary word.
    func boostUses(of spelling: String) -> Int {
        let learned = max(queueLearnedCounts[spelling] ?? 0, queueSessionCache.count(of: spelling))
        return personalWords.contains(spelling) ? max(learned, LearnedWords.newWordThreshold) : learned
    }

    struct KeyInputs {
        var centres: [Float]
        var mask: [Bool]
        var letterClass: [Int?]
    }

    typealias EncoderOutput = CursiveKeyboardKit.EncoderOutput

    /// The model itself. Call with `encoderLock` held.
    func runEncoder(_ features: [Float], _ inputs: KeyInputs) -> EncoderOutput? {
        encoder.run(features: features, centres: inputs.centres, used: inputs.mask)
    }

    /// Adds the template term to each candidate's score.
    func addTemplateTerms(
        to candidates: inout [CTCBeamSearch.Candidate], path: SwipePath, emissions: Emissions
    ) {
        guard usesTemplate, !path.isTwoThumbs,
              let geometry = SwipeTemplate.Geometry(
                  features: emissions.features, centres: emissions.letterCentres, script: lexicon.script
              )
        else { return }
        for index in candidates.indices {
            candidates[index].score += (candidates[index].key.isEmpty
                ? geometry.term(for: candidates[index].spelling)
                : geometry.term(forKey: candidates[index].key)) ?? 0
        }
    }

    /// Adds the context model's term (blended with the user's unigram and pair tables) to each
    /// candidate's score, returning raw (unclamped) context log-probabilities for reranking.
    @discardableResult
    func addContextTerms(to candidates: inout [CTCBeamSearch.Candidate], context: [String]) -> [Float]? {
        guard let contextModel, !candidates.isEmpty else { return nil }
        let spellings = candidates.map(\.spelling)
        let scores = Self.blendPersonalContext(
            model: contextModel, unigrams: queueUnigramTable, phrases: queuePhraseTable,
            session: queueSessionCache, candidates: spellings, after: context
        )
        for index in candidates.indices {
            candidates[index].score += search.parameters.alpha * ContextScore.swipeScore(Double(scores[index]))
        }
        return scores
    }

    /// A finished swipe's timing and its scores without the context term, for pair decoding.
    func record(_ candidates: [CTCBeamSearch.Candidate], bases: [Double], timing: Timing) {
        lastTiming = timing
        var swipeScores: [String: Double] = [:]
        for (candidate, base) in zip(candidates, bases) where swipeScores[candidate.spelling] == nil {
            swipeScores[candidate.spelling] = base
        }
        lastSwipeScores = swipeScores
    }
}

public extension SwipeDecoderEngine {
    /// Replaces the personal dictionary's words and rebuilds its lexicon (a few thousand
    /// words at most: milliseconds). Call when the app has changed the list.
    func setPersonalWords(_ words: [String]) {
        queue.sync { rebuildPersonalLexicon(words) }
    }

    internal func rebuildPersonalLexicon(_ words: [String]) {
        personalWords = Set(words)
        let table = UserUnigramTable(learnedCounts: queueLearnedCounts, personalWords: personalWords, lexicon: lexicon)
        queueUnigramTable = table
        unigramTable = table
        // Words the main lexicon already has are boosted there (`boostUses`); searching them
        // twice filled candidate slots with duplicates (device data, 2026-11-11).
        let missing = words.filter { !LearnedWords.isKnown($0, in: lexicon) }
        personalLexicon = missing.isEmpty ? nil : (try? LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) },
            fixedFrequency: Self.personalWordFrequency,
            script: lexicon.script
        ))
        .flatMap { Lexicon(data: $0) }
        buildSessionLexicon()
    }

    /// Replaces the memory-mapped dictionary pack lexicons asynchronously.
    func setDictionaryPackLexicons(_ lexicons: [Lexicon]) {
        packLexicons = lexicons
        queue.async { [self] in shallowFusionState.packRevision &+= 1 }
    }

    /// Replaces the in-memory `UILexicon` contact lexicon asynchronously, indexing only words not
    /// already in the main or personal lexicon so common English words keep their normal weights.
    func setSupplementaryWords(_ words: [String]) {
        queue.async { [self] in rebuildSupplementaryLexicon(words) }
    }

    internal func rebuildSupplementaryLexicon(_ words: [String]) {
        shallowFusionState.supplementaryWords = Set(words)
        shallowFusionState.supplementaryRevision &+= 1
        var seen = Set<String>()
        let missing = words.filter { word in
            guard !personalWords.contains(word),
                  !LearnedWords.isKnown(word, in: lexicon),
                  !LearnedWords.isKnown(word.lowercased(), in: lexicon)
            else { return false }
            return seen.insert(word).inserted
        }
        supplementaryLexicon = missing.isEmpty ? nil : (try? LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) },
            fixedFrequency: Self.personalWordFrequency,
            script: lexicon.script
        ))
        .flatMap { Lexicon(data: $0) }
        buildSessionLexicon()
    }

    /// Rebuilds the small lexicon of learned new words off the main thread. Copies only O(1) COW
    /// dictionaries/sets on the main thread; trie lookups and unigram updates run on `queue`.
    func refreshLearnedWords() {
        let hasStore = storedLearnedWords != nil
        let counts = storedLearnedWords?.counts ?? [:]
        let added = storedLearnedWords?.added ?? []
        let storePersonal = storedLearnedWords?.personalWords ?? []
        queue.async { [self] in
            syncQueueLearnedCounts(counts)
            let words = hasStore
                ? LearnedWords.newWords(from: counts, added: added, personalWords: storePersonal, notIn: lexicon)
                : []
            buildLearnedLexicon(words)
            buildSessionLexicon()
        }
    }

    internal func refreshSessionLexicon(_ cache: SessionCache) {
        queue.async { [self] in
            let spellingsChanged = cache.spellings != queueSessionCache.spellings
            queueSessionCache = cache
            if spellingsChanged {
                buildSessionLexicon()
            }
        }
    }

    internal func buildSessionLexicon() {
        guard queueSessionCache.totalWords > 0 else {
            if !sessionLexiconSpellings.isEmpty || sessionLexicon != nil {
                sessionLexiconSpellings = []
                sessionLexicon = nil
            }
            return
        }
        let swipeable = Set(queueLearnedCounts.compactMap { $0.value >= LearnedWords.newWordThreshold ? $0.key : nil })
        let userLexicons = [personalLexicon, supplementaryLexicon, learnedLexicon].compactMap(\.self)
        let spellings = queueSessionCache.newWords(
            notIn: lexicon, personalWords: personalWords, alreadySwipeable: swipeable
        ).filter { spelling in
            guard !userLexicons.isEmpty, let key = LexiconFormat.key(for: spelling, script: lexicon.script)
            else { return true }
            return TypingSuggestions.correctionCandidates(for: key, lexicons: userLexicons).isEmpty
        }
        guard spellings != sessionLexiconSpellings else { return }
        sessionLexiconSpellings = spellings
        let words = spellings.map { LexiconBuilder.Word(spelling: $0, count: 1) }
        sessionLexicon = words.isEmpty ? nil : (try? LexiconBuilder.build(
            words, fixedFrequency: Self.learnedWordFrequency, script: lexicon.script
        ))
        .flatMap { Lexicon(data: $0) }
    }

    /// Incrementally updates one word's learned count on `queue` without copying the whole counts
    /// dictionary or rescanning `UserUnigramTable`.
    func updateLearnedCount(for spelling: String, to count: Int) {
        queue.async { [self] in
            if count > 0 {
                queueLearnedCounts[spelling] = count
            } else {
                queueLearnedCounts.removeValue(forKey: spelling)
            }
            var table = queueUnigramTable
            table.update(
                spelling: spelling,
                learnedCount: count,
                isPersonal: personalWords.contains(spelling),
                lexicon: lexicon
            )
            queueUnigramTable = table
            unigramTable = table
        }
    }

    /// Main thread, after bulk count changes: updates the decoder's boosts and unigram table
    /// incrementally when only a few words changed, skipping no-ops.
    func refreshLearnedCounts() {
        let counts = storedLearnedWords?.counts ?? [:]
        queue.async { [self] in
            syncQueueLearnedCounts(counts)
        }
    }

    /// Personalized log P(candidate | context) for tap-typing completions and suggestions, safe to
    /// call from `barWork.queue`.
    func personalizedLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        guard let model = contextModel else { return nil }
        return Self.blendPersonalContext(
            model: model, unigrams: unigramTable, phrases: phraseTable, session: sessionCache,
            candidates: candidates, after: context
        )
    }

    /// Next-word predictions after `context`: reranks the union of the context model's candidates,
    /// the user's active pairs, the user's non-function words, and the current field's session cache.
    func personalizedPredictions(after context: [String], demoted: Set<String>, limit: Int) -> [String] {
        guard limit > 0, !context.isEmpty, let model = contextModel else { return [] }
        let unigramSnapshot = snapshotUnigramTable()
        let unigrams = unigramSnapshot.table
        let phrases = phraseTable
        let session = sessionCache
        let fromSession = session.predictions(
            after: context,
            unigramLogProbabilities: { model.unigramLogProbabilities(of: $0) },
            limit: Self.personalSessionPool
        )
        let fromPairs = phrases.predictions(after: context, limit: Self.personalPairPool)
        let fromUnigrams = cachedUnigramPredictions(
            snapshot: unigramSnapshot, model: model, limit: Self.personalUnigramPool
        )
        let fromModel = model.predictions(after: context, limit: max(limit * 4, Self.searchLimit) + demoted.count)
        var seen = Set<String>()
        // Put user spellings ahead in deduplication so a learned casing ("iPhone", "John") wins
        // when the same word also appears in lowercase in the model's pool, then rerank all by
        // score. Fold already-learned Title-Case variants of high-frequency lowercase-only words
        // ("It" → "it") unless explicitly in the personal dictionary.
        let userPool = (fromSession + fromPairs + fromUnigrams).map { word in
            !unigrams.isPersonal(word) && LearnedWords.isCommonLowercaseOnly(word, in: lexicon)
                ? word.lowercased() : word
        }
        let pool = (userPool + fromModel).filter { word in
            !demoted.contains(word) && !demoted.contains(word.lowercased())
                && seen.insert(UserUnigramTable.key(for: word)).inserted
        }
        guard !pool.isEmpty else { return [] }
        let scores = Self.blendPersonalContext(
            model: model, unigrams: unigrams, phrases: phrases, session: session, candidates: pool, after: context
        )
        let ranked = pool.indices.sorted { lhs, rhs in
            scores[lhs] != scores[rhs] ? scores[lhs] > scores[rhs] : lhs < rhs
        }
        return Array(ranked.prefix(limit).map { pool[$0] })
    }

    /// Waits for what was handed to the decoder's queue (tests).
    func flush() {
        queue.sync {}
    }

    internal func buildLearnedLexicon(_ spellings: [String]) {
        let words = spellings.map { LexiconBuilder.Word(spelling: $0, count: 1) }
        learnedLexicon = words.isEmpty ? nil : (try? LexiconBuilder.build(
            words,
            fixedFrequency: Self.learnedWordFrequency,
            script: lexicon.script
        ))
        .flatMap { Lexicon(data: $0) }
    }
}
