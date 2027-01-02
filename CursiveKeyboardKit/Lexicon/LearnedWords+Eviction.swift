import Foundation

/// Trial tracking, protected-OOV classification, and recency-aware eviction for `LearnedWords`.
///
/// Ordinary in-dictionary word counts (used for `UserUnigramTable` tilting) share `counts` with
/// newly encountered out-of-dictionary words (`count == 1`, waiting to reach `newWordThreshold`).
/// Keeping up to `protectedOOVCapacity` out-of-dictionary keys protected prevents a mature store
/// full of everyday dictionary words from evicting fresh names or jargon on every prune cycle.
/// Tracking uses in-memory sequence numbers only — nothing extra is written to disk.
extension LearnedWords {
    func recordWithLexicon(_ word: String, weight: Int, lexicon: Lexicon, now: Date) {
        let knownInBase = Self.isKnown(word, in: lexicon) || Self.isKnown(word.lowercased(), in: lexicon)
        if count(of: word) < Self.newWordThreshold, !isKnownWord(word, lexicon: lexicon),
           Self.isNearMiss(word, lexicon: lexicon)
        {
            if counts.removeValue(forKey: word) != nil {
                lastTouchedSeq.removeValue(forKey: word)
                oovKeys.remove(word)
                knownInLexiconKeys.remove(word)
                isDirty = true
            }
            recordTrial(word, weight: weight, now: now)
            return
        }
        classifyWord(word, isKnownInBase: knownInBase)
        add(word, weight: weight)
    }

    func recordTrial(_ word: String, weight: Int, now: Date) {
        var trial = trials[word] ?? Trial(start: now, uses: 0)
        if now.timeIntervalSince(trial.start) > Self.nearMissWindow || now < trial.start {
            trial = Trial(start: now, uses: 0)
        }
        trial.uses += weight
        isDirty = true
        if trial.uses >= max(requiredTrialUses, Self.newWordThreshold) {
            trials[word] = nil
            add(word, weight: trial.uses)
            return
        }
        trials[word] = trial
        if trials.count > Self.maxTrials {
            expireTrials(now: now)
            let excess = trials.count - Self.maxTrials
            for victim in trials.sorted(by: { $0.value.start < $1.value.start }).prefix(excess) {
                trials[victim.key] = nil
            }
        }
    }

    /// Drops trials whose window has passed (so no time is kept for more than a day).
    func expireTrials(now: Date) {
        let before = trials.count
        trials = trials.filter { now.timeIntervalSince($0.value.start) <= Self.nearMissWindow }
        if trials.count != before {
            isDirty = true
        }
    }

    func classifyWord(_ word: String, isKnownInBase: Bool) {
        if isKnownInBase {
            knownInLexiconKeys.insert(word)
            oovKeys.remove(word)
        } else {
            oovKeys.insert(word)
            knownInLexiconKeys.remove(word)
        }
    }

    func pruneCounts(preserving word: String) {
        let excess = counts.count - Self.capacity
        guard excess > 0 else { return }

        let activeOOV = oovKeys.filter { counts[$0] != nil }
        let protectedOOV: Set<String>
        if activeOOV.count <= Self.protectedOOVCapacity {
            protectedOOV = activeOOV
        } else {
            let rankedOOV = activeOOV.sorted { lhs, rhs in
                let lCount = counts[lhs] ?? 0
                let rCount = counts[rhs] ?? 0
                if lCount != rCount { return lCount > rCount }
                let lSeq = lastTouchedSeq[lhs] ?? 0
                let rSeq = lastTouchedSeq[rhs] ?? 0
                if lSeq != rSeq { return lSeq > rSeq }
                return lhs < rhs
            }
            protectedOOV = Set(rankedOOV.prefix(Self.protectedOOVCapacity))
        }

        let victims = counts.keys.filter { $0 != word && !added.contains($0) }
            .sorted { lhs, rhs in
                let lProt = protectedOOV.contains(lhs)
                let rProt = protectedOOV.contains(rhs)
                if lProt != rProt { return !lProt }
                let lCount = counts[lhs] ?? 0
                let rCount = counts[rhs] ?? 0
                if lCount != rCount { return lCount < rCount }
                let lSeq = lastTouchedSeq[lhs] ?? 0
                let rSeq = lastTouchedSeq[rhs] ?? 0
                if lSeq != rSeq { return lSeq < rSeq }
                return lhs < rhs
            }
            .prefix(excess)

        for victim in victims {
            counts[victim] = nil
            lastTouchedSeq[victim] = nil
            oovKeys.remove(victim)
            knownInLexiconKeys.remove(victim)
        }
    }
}
