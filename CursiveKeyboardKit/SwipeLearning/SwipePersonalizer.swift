import Foundation

/// Replaying a kept swipe's ranking with new emissions: each offered word's CTC score is
/// recomputed (`CTCScoring`) and combined with the rest of its stored score, as the decoder
/// would rank it. Used to train the output adapter and to check steps 2–3 on held-out swipes.
public nonisolated enum SwipeReplay {
    public struct Candidate: Sendable {
        public var spelling: String
        /// L^γ: the CTC score is divided by this.
        public var divisor: Double
        /// β·L + λ·frequency + α·context + the untuned remainder.
        public var fixed: Double
    }

    public struct Example: Sendable {
        public var emissions: [Float]
        public var steps: Int
        public var candidates: [Candidate]
        public var label: Int

        public func score(_ candidate: Int, ctc: Double) -> Double {
            ctc / candidates[candidate].divisor + candidates[candidate].fixed
        }

        /// Whether the kept word ranks first.
        public func isCorrect() -> Bool {
            var best: (index: Int, score: Double)?
            for index in candidates.indices {
                guard let ctc = CTCScoring.logProbability(
                    of: candidates[index].spelling, emissions: emissions, steps: steps
                ), ctc.isFinite else { continue }
                let score = score(index, ctc: Double(ctc))
                if best.map({ score > $0.score }) ?? true {
                    best = (index, score)
                }
            }
            return best?.index == label
        }
    }

    /// Candidates considered: the kept word plus the decoder's best others (distinct spellings).
    static let maxCandidates = 8

    /// The sample replayed with `emissions` (steps × 27) and the ranking weights in use.
    public static func example(_ sample: SwipeSample, emissions: [Float], weights: SwipeWeights) -> Example? {
        guard let labelSpelling = sample.labelSpelling else { return nil }
        var seen = Set<String>()
        var candidates: [Candidate] = []
        var label = -1
        for (index, candidate) in sample.candidates.enumerated() where seen.insert(candidate.spelling).inserted {
            guard candidates.count < maxCandidates || candidate.spelling == labelSpelling else { continue }
            let length = Double(candidate.keyLength)
            var fixed = weights.beta * length + weights.lambda * Double(candidate.frequency) + candidate.adjustment
            if sample.usedContext, let context = candidate.contextLogProb {
                fixed += weights.alpha * context
            }
            if index == sample.label || candidate.spelling == labelSpelling, label < 0 {
                label = candidates.count
            }
            candidates.append(Candidate(
                spelling: candidate.spelling, divisor: pow(max(length, 1), weights.gamma), fixed: fixed
            ))
        }
        guard label >= 0, candidates.count > 1 else { return nil }
        return Example(emissions: emissions, steps: sample.steps, candidates: candidates, label: label)
    }
}

/// Steps 2 and 3 of "Adapt to my swiping": fits touch calibration and the output adapter to
/// the kept swipes, and keeps each only if it gets more held-out swipes right. Held-out
/// swipes are of words the training never saw (about a fifth of the words), so a fit that
/// only works for the words it learned from is caught (device data, 2026-11-11: an adapter
/// trained mostly on a repeated test sentence turned "far" into "fat"). The adapter must
/// also leave clean swipes of common words alone (`noHarmWords`). Re-runs the encoder
/// (`encode`) on stored paths, so it takes about a second; call it off the main thread.
public nonisolated enum SwipePersonalizer {
    public static let minimumSamples = 100
    /// Step 3 isn't even trained before this much data (user, 2026-11-11: leave it off until
    /// there's enough; on 320 swipes of 72 words it only overfit). Training it is most of the
    /// background run's cost, so it's skipped until then.
    public static let adapterMinimumSamples = 500
    public static let adapterMinimumWords = 150
    /// Held-out swipes (and distinct words among them) needed before anything is kept.
    static let minimumHeldOut = 20
    static let minimumHeldOutWords = 5
    /// Bumped when the method changes: results saved by an older one are dropped.
    public static let formatVersion = 2
    /// The most a clean swipe of a common word may lose (log probability) to the adapter.
    static let maxCleanSwipeLoss: Float = 2
    /// Common words whose clean (key-centre) swipes the adapter must not make worse. Our own
    /// list of everyday English words; letters spread across the keyboard.
    static let noHarmWords = [
        "the", "of", "and", "to", "in", "is", "you", "that", "it", "he", "was", "for", "on", "are", "as", "with",
        "his", "they", "at", "be", "this", "have", "from", "or", "one", "had", "by", "word", "but", "not", "what",
        "all", "were", "we", "when", "your", "can", "said", "there", "use", "each", "which", "she", "do", "how",
        "their", "if", "will", "up", "other", "about", "out", "many", "then", "them", "these", "so", "some", "her",
        "would", "make", "like", "him", "into", "time", "has", "look", "two", "more", "write", "go", "see", "number",
        "no", "way", "could", "people", "my", "than", "first", "water", "been", "call", "who", "now", "find", "long",
        "down", "day", "did", "get", "come", "made", "may", "part", "far", "fat", "over", "new", "sound", "take",
        "only", "little", "work", "know", "place", "year", "live", "me", "back", "give", "most", "very", "after",
        "thing", "our", "just", "name", "good", "sentence", "man", "think", "say", "great", "where", "help", "through",
        "much", "before", "line", "right", "too", "mean", "old", "any", "same", "tell", "boy", "follow", "came",
        "want", "show", "also", "around", "form", "three", "small", "set", "put", "end", "does", "another", "well",
        "large", "must", "big", "even", "such", "because", "turn", "here", "why", "ask", "went", "men", "read",
        "need", "land", "different", "home", "us", "move", "try", "kind", "hand", "picture", "again", "change", "off",
        "play", "spell", "air", "away", "animal", "house", "point", "page", "letter", "mother", "answer", "found",
        "study", "still", "learn", "should", "world", "high", "every", "near", "add", "food", "between", "own",
        "below", "country", "plant", "last", "school", "father", "keep", "tree", "never", "start", "city", "earth",
        "eye", "light", "thought", "head", "under", "story", "saw", "left", "few", "while", "along", "might", "close",
        "something", "seem", "next", "hard", "open", "example", "begin", "life", "always", "those", "both", "paper",
        "together", "got", "group", "often", "run", "important", "until", "children", "side", "feet", "car", "mile",
        "night", "walk", "white", "sea", "began", "grow", "took", "river", "four", "carry", "state", "once", "book",
        "hear", "stop", "without", "second", "later", "miss", "idea", "enough", "eat", "face", "watch", "really",
        "almost", "let", "above", "girl", "sometimes", "mountain", "cut", "young", "talk", "soon", "list", "song",
        "being", "leave", "family", "quick", "brown", "fox", "jumps", "lazy", "dog", "zoo", "quiz", "jazz", "box",
    ]

    public struct Outcome: Codable, Equatable, Sendable {
        public var date: Date
        public var sampleCount: Int
        public var trainingCount: Int
        public var heldOutCount: Int
        /// Kept only if it helped; the counts say what was tried either way.
        public var calibration: TouchCalibration?
        public var adapter: OutputAdapter?
        /// Held-out swipes ranked right: as the encoder reads them, with the fitted
        /// calibration, and with the adapter on top of the calibration kept (or none).
        public var heldOutCorrectPlain: Int
        public var heldOutCorrectCalibrated: Int
        public var heldOutCorrectAdapted: Int
        /// The fitted calibration's largest offset in keys, and mean offset (x, y) in keys.
        public var calibrationLargestOffset: Double
        public var calibrationMeanOffset: [Double]
        /// The fitted adapter's distance from identity.
        public var adapterChange: Float
        /// Distinct words among the held-out swipes.
        public var heldOutWords: Int?
        /// The most the fitted adapter lowered a clean swipe of a common word, and which word.
        public var cleanSwipeLoss: Float?
        public var cleanSwipeWorstWord: String?
        /// `SwipePersonalizer.formatVersion` when saved (nil: the first version).
        public var formatVersion: Int?
        /// Whether step 3 was trained (it waits for `adapterMinimumSamples` swipes of
        /// `adapterMinimumWords` distinct words), and the distinct kept words then.
        public var adapterTrained: Bool?
        public var distinctWords: Int?
    }

    /// Held out: every swipe of about a fifth of the words (by a fixed hash of the word, so a
    /// word stays on its side as swipes are added).
    static func split(_ samples: [SwipeSample]) -> (training: [SwipeSample], heldOut: [SwipeSample]) {
        var training: [SwipeSample] = []
        var heldOut: [SwipeSample] = []
        for sample in samples {
            if isHeldOut(sample.labelSpelling ?? "") {
                heldOut.append(sample)
            } else {
                training.append(sample)
            }
        }
        return (training, heldOut)
    }

    /// FNV-1a of the lowercased word, so the split is the same in every process.
    static func isHeldOut(_ word: String) -> Bool {
        var hash: UInt32 = 2_166_136_261
        for byte in word.lowercased().utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return hash % UInt32(SwipeTuner.heldOutStride) == 0
    }

    /// - Parameters:
    ///   - tuning: step 1's result, for the ranking weights the decoder uses.
    ///   - keyCentres: a–z centres in the encoder's letter frame.
    ///   - encode: the encoder on 64 x then 64 y points, giving steps × 27 emissions.
    public static func run(
        _ samples: [SwipeSample], tuning: SwipeTuner.Result?, keyCentres: [SIMD2<Double>?],
        date: Date = Date(), encode: ([Float]) -> [Float]?
    ) -> Outcome? {
        let usable = samples.filter { $0.labelSpelling != nil }.sorted { $0.date < $1.date }
        guard usable.count >= minimumSamples else { return nil }
        let (training, heldOut) = split(usable)
        let heldOutWords = Set(heldOut.compactMap { $0.labelSpelling?.lowercased() })
        let distinctWords = Set(usable.compactMap { $0.labelSpelling?.lowercased() }).count
        let trainsAdapter = usable.count >= adapterMinimumSamples && distinctWords >= adapterMinimumWords
        let enoughHeldOut = heldOut.count >= minimumHeldOut && heldOutWords.count >= minimumHeldOutWords
        let points = { (sample: SwipeSample) in SwipeSample.unpack(sample.points) }

        // Step 2: fit on the training swipes, check on the held-out ones.
        let calibration = TouchCalibration.fit(
            training.compactMap { sample in sample.labelSpelling.map { (points(sample), $0) } },
            keyCentres: keyCentres
        )
        let plain = heldOut.map { encode(points($0)) }
        let calibrated = heldOut.map { encode(calibration.apply(to: points($0), keyCentres: keyCentres)) }
        let plainCorrect = correct(heldOut, emissions: plain, tuning: tuning)
        let calibratedCorrect = correct(heldOut, emissions: calibrated, tuning: tuning)
        let keptCalibration = enoughHeldOut && calibratedCorrect > plainCorrect ? calibration : nil
        let heldOutEmissions = keptCalibration == nil ? plain : calibrated
        let baseCorrect = max(plainCorrect, calibratedCorrect)

        // Step 3, once there's enough data.
        let fit = trainsAdapter
            ? fitAdapter(
                training: training, heldOut: heldOut, heldOutEmissions: heldOutEmissions,
                calibration: keptCalibration, tuning: tuning, keyCentres: keyCentres, encode: encode
            )
            : AdapterFit(adapter: .identity, correct: baseCorrect, cleanLoss: 0, cleanWorstWord: nil)
        let adapter = fit.adapter
        let adaptedCorrect = fit.correct
        let keepAdapter = trainsAdapter && enoughHeldOut && adaptedCorrect > baseCorrect
            && fit.cleanLoss <= maxCleanSwipeLoss

        let mean = calibration.meanOffset
        return Outcome(
            date: date, sampleCount: samples.count, trainingCount: training.count, heldOutCount: heldOut.count,
            calibration: keptCalibration, adapter: keepAdapter ? adapter : nil,
            heldOutCorrectPlain: plainCorrect, heldOutCorrectCalibrated: calibratedCorrect,
            heldOutCorrectAdapted: adaptedCorrect, calibrationLargestOffset: calibration.largestOffset,
            calibrationMeanOffset: [mean.x, mean.y], adapterChange: adapter.distanceFromIdentity,
            heldOutWords: heldOutWords.count, cleanSwipeLoss: fit.cleanLoss, cleanSwipeWorstWord: fit.cleanWorstWord,
            formatVersion: formatVersion, adapterTrained: trainsAdapter, distinctWords: distinctWords
        )
    }

    /// The ranking weights in use for a sample's kind.
    static func weights(_ sample: SwipeSample, tuning: SwipeTuner.Result?) -> SwipeWeights {
        tuning?.weights(usingContext: sample.usedContext) ?? (sample.usedContext ? .withContextModel : .encoderOnly)
    }

    /// Samples whose kept word ranks first with these emissions (and adapter).
    static func correct(
        _ samples: [SwipeSample], emissions: [[Float]?], tuning: SwipeTuner.Result?, adapter: OutputAdapter? = nil
    ) -> Int {
        zip(samples, emissions).count { sample, emissions in
            guard let emissions else { return false }
            let adapted = adapter?.apply(to: emissions, steps: sample.steps) ?? emissions
            return SwipeReplay.example(sample, emissions: adapted, weights: weights(sample, tuning: tuning))?
                .isCorrect() ?? false
        }
    }

    struct AdapterFit {
        var adapter: OutputAdapter
        var correct: Int
        var cleanLoss: Float
        var cleanWorstWord: String?
    }

    /// Step 3: trains on the training swipes as the kept calibration reads them, then checks
    /// the held-out ones and clean swipes of common words.
    // swiftlint:disable:next function_parameter_count
    static func fitAdapter(
        training: [SwipeSample], heldOut: [SwipeSample], heldOutEmissions: [[Float]?],
        calibration: TouchCalibration?, tuning: SwipeTuner.Result?, keyCentres: [SIMD2<Double>?],
        encode: ([Float]) -> [Float]?
    ) -> AdapterFit {
        let examples = training.compactMap { sample -> SwipeReplay.Example? in
            let points = SwipeSample.unpack(sample.points)
            guard let emissions = encode(calibration?.apply(to: points, keyCentres: keyCentres) ?? points) else {
                return nil
            }
            return SwipeReplay.example(sample, emissions: emissions, weights: weights(sample, tuning: tuning))
        }
        let adapter = OutputAdapter.train(examples)
        let clean = cleanSwipeLoss(of: adapter, keyCentres: keyCentres, encode: encode)
        return AdapterFit(
            adapter: adapter, correct: correct(heldOut, emissions: heldOutEmissions, tuning: tuning, adapter: adapter),
            cleanLoss: clean.loss, cleanWorstWord: clean.word
        )
    }

    /// The most the adapter lowers a clean swipe's log probability for its own word, over
    /// `noHarmWords`, and which word.
    static func cleanSwipeLoss(
        of adapter: OutputAdapter, keyCentres: [SIMD2<Double>?], encode: ([Float]) -> [Float]?
    ) -> (loss: Float, word: String?) {
        var worst: (loss: Float, word: String?) = (0, nil)
        for word in noHarmWords {
            guard let path = idealPath(word, keyCentres: keyCentres), let emissions = encode(path),
                  let before = CTCScoring.logProbability(of: word, emissions: emissions, steps: emissions.count / 27),
                  let after = CTCScoring.logProbability(
                      of: word, emissions: adapter.apply(to: emissions, steps: emissions.count / 27),
                      steps: emissions.count / 27
                  )
            else { continue }
            if before - after > worst.loss {
                worst = (before - after, word)
            }
        }
        return worst
    }

    /// 64 points (x then y) along straight lines through the word's key centres.
    static func idealPath(_ word: String, keyCentres: [SIMD2<Double>?]) -> [Float]? {
        guard let key = LexiconFormat.key(for: word) else { return nil }
        let centres = key.compactMap { keyCentres[Int($0)] }
        guard centres.count == key.count, !centres.isEmpty else { return nil }
        var xValues: [Float] = []
        var yValues: [Float] = []
        for index in 0 ..< 64 {
            let position = Double(index) / 63 * Double(centres.count - 1)
            let lower = min(Int(position), centres.count - 1)
            let upper = min(lower + 1, centres.count - 1)
            let point = centres[lower] + (centres[upper] - centres[lower]) * (position - Double(lower))
            xValues.append(Float(point.x))
            yValues.append(Float(point.y))
        }
        return xValues + yValues
    }
}
