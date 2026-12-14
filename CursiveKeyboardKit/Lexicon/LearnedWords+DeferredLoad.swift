import Foundation

public nonisolated extension LearnedWords {
    /// Folds a background-loaded snapshot underneath any in-memory entries already recorded.
    func mergeLoadedSnapshot(_ loaded: DiskSnapshot, now: Date = Date()) {
        finishLoadingSnapshot(loaded, now: now, flushPendingSave: true)
    }

    /// Marks the store loaded from disk, merging `loaded` underneath any pre-load in-memory writes
    /// once per process lifecycle, then flushes any deferred background save.
    func finishLoadingSnapshot(_ loaded: DiskSnapshot?, now: Date = Date()) {
        finishLoadingSnapshot(loaded, now: now, flushPendingSave: true)
    }

    internal func finishLoadingSnapshot(
        _ loaded: DiskSnapshot?,
        now: Date = Date(),
        flushPendingSave: Bool = true
    ) {
        guard !hasLoadedFromDisk else { return }
        let wasDirty = isDirty
        if let loaded {
            mergeSnapshotPayload(loaded.snapshot)
        }
        forgottenBeforeLoad.removeAll()
        hasLoadedFromDisk = true
        isDirty = wasDirty
        expireTrials(now: now)
        expireRejections(now: now)
        let shouldFlush = flushPendingSave && pendingSaveAfterLoad
        pendingSaveAfterLoad = false
        if shouldFlush {
            save(now: now, inBackground: true)
        }
    }

    private func mergeSnapshotPayload(_ snapshot: Snapshot) {
        mergeSnapshotCounts(snapshot.counts)
        mergeSnapshotTrials(snapshot.trials ?? [:])
        let diskAdded = Set((snapshot.added ?? []).filter {
            Self.isLearnable($0) && snapshot.counts[$0] != nil && !forgottenBeforeLoad.contains($0)
        })
        added.formUnion(diskAdded)
        demoted.formUnion((snapshot.demoted ?? []).filter {
            Self.isLearnable($0) && !forgottenBeforeLoad.contains($0)
        })
        mergeSnapshotRejections(snapshot.rejections ?? [:])
        mergeSnapshotKeptCasings(snapshot.keptCasings ?? [:])
        if personalWordsSeen == nil, let seen = snapshot.personalWordsSeen {
            personalWordsSeen = Set(seen)
        }
    }

    private func mergeSnapshotCounts(_ diskCounts: [String: Int]) {
        for (word, uses) in diskCounts where Self.isLearnable(word) && uses > 0 {
            if !forgottenBeforeLoad.contains(word) {
                counts[word, default: 0] += uses
            }
        }
    }

    private func mergeSnapshotKeptCasings(_ diskCasings: [String: Int]) {
        for (word, uses) in diskCasings where Self.isLearnable(word) && uses > 0 {
            if !forgottenBeforeLoad.contains(word) {
                keptCasings[word, default: 0] += uses
            }
        }
    }

    private func mergeSnapshotTrials(_ diskTrials: [String: Trial]) {
        for (word, trial) in diskTrials where Self.isLearnable(word) && trial.uses > 0 {
            guard !forgottenBeforeLoad.contains(word) else { continue }
            if let existing = trials[word] {
                trials[word] = Trial(start: max(existing.start, trial.start), uses: existing.uses + trial.uses)
            } else if counts[word] == nil {
                trials[word] = trial
            }
        }
    }

    private func mergeSnapshotRejections(_ diskRejections: [String: Rejection]) {
        for (word, rejection) in diskRejections where Self.isLearnable(word) && rejection.score > 0 {
            guard !forgottenBeforeLoad.contains(word) else { continue }
            if let existing = rejections[word] {
                rejections[word] = Rejection(
                    score: max(existing.score, rejection.score),
                    date: max(existing.date, rejection.date)
                )
            } else {
                rejections[word] = rejection
            }
        }
    }
}
