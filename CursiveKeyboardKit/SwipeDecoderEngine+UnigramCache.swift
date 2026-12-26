import Foundation
import os

/// Cached context-independent personal unigram prediction supplement and incremental learned-count
/// sync for well-soaked stores (`docs/roadmap.md` §6.6).
extension SwipeDecoderEngine {
    struct VersionedUnigramTable: Sendable {
        var version: UInt64
        var table: UserUnigramTable
    }

    struct UnigramPredictionCache: Sendable {
        var tableVersion: UInt64
        var modelID: ObjectIdentifier
        var limit: Int
        var words: [String]
    }

    func snapshotUnigramTable() -> VersionedUnigramTable {
        unigramTableLock.withLock { $0 }
    }

    func cachedUnigramPredictions(
        snapshot: VersionedUnigramTable,
        model: any ContextModel,
        limit: Int
    ) -> [String] {
        guard !snapshot.table.isEmpty, limit > 0 else { return [] }
        let modelID = ObjectIdentifier(model as AnyObject)
        if let cached = unigramPredictionCacheLock.withLock({ $0 }),
           cached.tableVersion == snapshot.version,
           cached.modelID == modelID,
           cached.limit == limit
        {
            return cached.words
        }
        let words = snapshot.table.predictions(
            unigramLogProbabilities: { model.unigramLogProbabilities(of: $0) },
            limit: limit
        )
        unigramPredictionCacheLock.withLock { current in
            current = UnigramPredictionCache(
                tableVersion: snapshot.version,
                modelID: modelID,
                limit: limit,
                words: words
            )
        }
        return words
    }

    /// Synchronizes `queueLearnedCounts` and `queueUnigramTable` on `queue`, updating incrementally
    /// when at most 8 words changed instead of rescanning the entire 5,000-word store.
    func syncQueueLearnedCounts(_ counts: [String: Int]) {
        guard counts != queueLearnedCounts else { return }
        var changed: [String] = []
        for (word, value) in counts where queueLearnedCounts[word] != value {
            changed.append(word)
        }
        for word in queueLearnedCounts.keys where counts[word] == nil {
            changed.append(word)
        }
        queueLearnedCounts = counts
        if changed.count <= 8 {
            var table = queueUnigramTable
            for word in changed {
                table.update(
                    spelling: word,
                    learnedCount: counts[word] ?? 0,
                    isPersonal: personalWords.contains(word),
                    lexicon: lexicon
                )
            }
            queueUnigramTable = table
            unigramTable = table
        } else {
            let table = UserUnigramTable(learnedCounts: counts, personalWords: personalWords, lexicon: lexicon)
            queueUnigramTable = table
            unigramTable = table
        }
    }
}
