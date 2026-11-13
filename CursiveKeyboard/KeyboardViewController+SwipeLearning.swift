import CursiveKeyboardKit
import UIKit

/// "Adapt to my swiping" (`docs/design-notes.md` → Next steps 11): confirmed swipes are
/// stored (`SwipeSampleStore`) and the decoder's ranking weights retuned from them
/// (`SwipeTuner`). What's kept and how it's deleted is in `docs/privacy.md`.
///
/// A swipe is confirmed like a learned word: the word kept after it (the top choice, or the
/// alternative picked) is finished, and then the next word is finished with it unchanged.
/// A swiped word deleted outright and replaced (typed or swiped again) is labelled with the
/// replacement, if the decoder offered it, and the deleted word counts as turned down.
extension KeyboardViewController {
    /// A swipe waiting to be confirmed, and its word as `FinishedWord` will see it.
    struct PendingSwipeSample {
        var sample: SwipeSample
        var word: String
        /// The end of the text before the swiped word (trailing spaces dropped), to tell
        /// when it has been deleted and what replaces it.
        var prefix: String
        /// Already confirmed (and its word learned) before it was deleted.
        var wasConfirmed = false
    }

    /// Confirmed swipes held back this many before they're written, so deleting back to an
    /// earlier swiped word and replacing it still relabels it (user, 2026-11-11: mistakes
    /// are often noticed a few words later).
    static let correctionWindow = 6

    /// Replaced swipes kept per position (repeated attempts at the same word).
    static let maxReplacedSwipes = 5

    static func text(_ text: String, endsAt prefix: String) -> Bool {
        SwipeSample.text(text, endsAt: prefix)
    }

    static func prefix(of text: String) -> String {
        SwipeSample.position(before: text)
    }

    /// Swipe-learning state shared by every controller in the process (like the decoder).
    /// The layout whose swipes and tuning are loaded (nil: none yet).
    static var swipeLearningLayout: LetterLayout?
    static var swipeSampleCount: Int?
    static var swipeTuning: SwipeTuner.Result?
    /// Step 2: touch calibration.
    static var swipeAdaptation: SwipePersonalizer.Outcome?
    static var swipesSinceTuning = 0
    static var isTuningSwipes = false
    /// Bumped when the swipe data is deleted, so a tuning that was running is dropped.
    static var swipeDataGeneration = 0

    /// Confirmed swipes between retunings.
    static let swipesPerRetune = 25

    /// "Adapt to my swiping" on in the app, and learning in use ("Learn my words" on, not
    /// private mode or a sensitive field). Each letter layout learns on its own
    /// (`SwipeSampleStore`; 2026-11-13).
    var isSwipeLearningActive: Bool {
        keyboardView.settings.swipeTuningEnabled && isLearningActive
            && Self.swipeLearningLayout == keyboardView.letterLayout
    }

    /// Bumped when the swipe models change (2: Cursive's own encoder and n-gram context model,
    /// replacing FUTO's, 2026-11-13). Swipes recorded and results saved before the keyboard
    /// first ran with the current models aren't used: they hold another encoder's scores. They
    /// stay stored until pruned or deleted like any others.
    static let swipeModelGeneration = 2
    static let swipeModelGenerationKey = "swipeModelGeneration"
    static let swipeModelSinceKey = "swipeModelSince"

    /// When this keyboard first ran with the current swipe models.
    static func swipeModelSince(_ defaults: UserDefaults = .standard) -> Date {
        if defaults.integer(forKey: swipeModelGenerationKey) < swipeModelGeneration {
            defaults.set(swipeModelGeneration, forKey: swipeModelGenerationKey)
            defaults.set(Date().timeIntervalSince1970, forKey: swipeModelSinceKey)
        }
        return Date(timeIntervalSince1970: defaults.double(forKey: swipeModelSinceKey))
    }

    /// Loads the stored tuning and count for `layout`: once per keyboard process, and again
    /// when the layout changes (each layout learns on its own). Removes the old swipe log's
    /// leftovers.
    func setUpSwipeLearning(for layout: LetterLayout = .qwerty) {
        if swipeSamples.layout != layout {
            swipeSamples = swipeSamples.forLayout(layout)
        }
        guard Self.swipeLearningLayout != layout else { return }
        if Self.swipeLearningLayout != nil {
            // Swipes still waiting from the other layout are dropped, and its tuning stops.
            Self.swipeDataGeneration += 1
            latestSwipeSample = nil
            swipeSampleAwaitingConfirmation = nil
            replacedSwipeSamples = []
            confirmedSwipeSamples = []
        }
        Self.swipeLearningLayout = layout
        swipeSamples.removeLegacySwipeLog()
        let since = Self.swipeModelSince()
        let count = swipeSamples.lineCount()
        // Tuning and calibration from before the current models are redone.
        let tuning = swipeSamples.tuning().flatMap { $0.date >= since ? $0 : nil }
        Self.swipeSampleCount = count
        Self.swipeTuning = tuning
        // Results from an older method are dropped and redone at the next kept swipe.
        let adaptation = swipeSamples.adaptation()
        let current = adaptation?.formatVersion == SwipePersonalizer.formatVersion && tuning != nil
        Self.swipeAdaptation = current ? adaptation : nil
        Self.swipesSinceTuning = tuning
            .map { $0.sampleCount == count && (current || adaptation == nil) ? 0 : Self.swipesPerRetune }
            ?? count
    }

    /// The decoder records samples and uses the tuning only while swipe learning is active.
    func updateSwipeLearning() {
        guard let decoderEngine else { return }
        updateComputeUnits(decoderEngine)
        let active = isSwipeLearningActive
        if decoderEngine.recordsSamples != active {
            decoderEngine.recordsSamples = active
        }
        let weights = active ? Self.swipeTuning : nil
        if decoderEngine.personalWeights != weights {
            decoderEngine.personalWeights = weights
        }
        let calibration = active ? Self.swipeAdaptation?.calibration : nil
        if decoderEngine.touchCalibration != calibration {
            decoderEngine.touchCalibration = calibration
        }
        if !active {
            latestSwipeSample = nil
            swipeSampleAwaitingConfirmation = nil
            replacedSwipeSamples = []
            confirmedSwipeSamples = []
        }
    }

    /// Holds the swipe just inserted until it's confirmed.
    func captureSwipeSample(_ suggestions: SwipeSuggestions) {
        latestSwipeSample = nil
        guard isSwipeLearningActive, var sample = lastDecoderSample,
              let spelling = suggestions.candidates.first,
              let index = sample.candidates.firstIndex(where: { $0.spelling == spelling }),
              let word = FinishedWord(textBeforeCursor: suggestions.current)?.word
        else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(suggestions.current) else { return }
        sample.label = index
        latestSwipeSample = PendingSwipeSample(
            sample: sample, word: word, prefix: Self.prefix(of: String(before.dropLast(suggestions.current.count)))
        )
    }

    /// The user swapped a swiped word (`old`, as shown) for the alternative `new` (decoder
    /// spelling `spelling`): that's the word to learn from, if it's kept.
    func relabelSwipeSample(from old: String, to new: String, spelling: String?, position: String) {
        guard let oldWord = FinishedWord(textBeforeCursor: old)?.word else { return }
        func relabel(_ pending: PendingSwipeSample?) -> PendingSwipeSample? {
            guard var pending, pending.word == oldWord, pending.prefix == position else { return pending }
            guard let spelling, let index = pending.sample.candidates.firstIndex(where: { $0.spelling == spelling }),
                  let newWord = FinishedWord(textBeforeCursor: new)?.word
            else { return nil }
            pending.sample.label = index
            pending.word = newWord
            return pending
        }
        latestSwipeSample = relabel(latestSwipeSample)
        swipeSampleAwaitingConfirmation = relabel(swipeSampleAwaitingConfirmation)
        confirmedSwipeSamples = confirmedSwipeSamples.compactMap(relabel)
    }

    /// A word was just finished (before `learnFinishedWord`'s own checks): confirms the
    /// swipe before it if that's still in place, and starts waiting on the swiped word if
    /// this is it.
    func noteFinishedWordForSwipeLearning(text: String) {
        guard let finished = FinishedWord(textBeforeCursor: text) else { return }
        labelReplacedSwipes(text: text, finished: finished)
        if let awaiting = swipeSampleAwaitingConfirmation {
            swipeSampleAwaitingConfirmation = nil
            if FinishedWord.lastWords(in: text, count: 2) == [awaiting.word, finished.word] {
                holdConfirmed(awaiting)
            }
        }
        if let latest = latestSwipeSample {
            latestSwipeSample = nil
            if finished.word == latest.word {
                swipeSampleAwaitingConfirmation = latest
            }
        }
    }

    /// Keeps a confirmed swipe back for `correctionWindow` more, writing the oldest.
    private func holdConfirmed(_ pending: PendingSwipeSample) {
        var confirmed = pending
        confirmed.wasConfirmed = true
        confirmedSwipeSamples.append(confirmed)
        while confirmedSwipeSamples.count > Self.correctionWindow {
            storeSwipeSample(confirmedSwipeSamples.removeFirst().sample)
        }
    }

    /// Writes every confirmed swipe held back.
    private func flushConfirmedSwipes() {
        for pending in confirmedSwipeSamples {
            storeSwipeSample(pending.sample)
        }
        confirmedSwipeSamples = []
    }

    /// A backspace (or held word delete) left `textBefore`: a swipe whose word is now
    /// entirely gone is set aside for whatever word goes in its place. Deleting back past
    /// several words sets aside the earliest one reached; the later ones went with it and
    /// count for nothing.
    func noteDeletionForSwipeLearning(textBefore: String) {
        // A swiped word reached: what's typed in its place corrects it.
        defer { beginSwipeCorrectionAfterDeletion(textBefore: textBefore) }
        // Fixing a recalled word mid-text: `finishSwipeCorrection` relabels its swipe, and
        // the swipes after it stay.
        guard swipeCorrection?.fromRecall != true else { return }
        if let index = confirmedSwipeSamples.firstIndex(where: { Self.text(textBefore, endsAt: $0.prefix) }) {
            replacedSwipeSamples = [confirmedSwipeSamples[index]]
            confirmedSwipeSamples.removeSubrange(index...)
            latestSwipeSample = nil
            swipeSampleAwaitingConfirmation = nil
            return
        }
        func setAside(_ pending: PendingSwipeSample?) -> Bool {
            guard let pending, Self.text(textBefore, endsAt: pending.prefix) else { return false }
            if replacedSwipeSamples.first?.prefix != pending.prefix {
                replacedSwipeSamples = []
            }
            replacedSwipeSamples = Array((replacedSwipeSamples + [pending]).suffix(Self.maxReplacedSwipes))
            return true
        }
        if setAside(latestSwipeSample) {
            latestSwipeSample = nil
        }
        if setAside(swipeSampleAwaitingConfirmation) {
            swipeSampleAwaitingConfirmation = nil
            // The newer swipe after it went too.
            latestSwipeSample = nil
        }
    }

    /// The word just finished went where deleted swipes were: if the decoder offered it for
    /// them, they're labelled with it and kept. (What's learned and turned down is
    /// `finishSwipeCorrection`'s job, with "Adapt to my swiping" on or off.)
    private func labelReplacedSwipes(text: String, finished: FinishedWord) {
        guard let position = replacedSwipeSamples.first?.prefix else { return }
        let replaced = replacedSwipeSamples
        replacedSwipeSamples = []
        let rawLength = text.reversed().prefix(while: FinishedWord.isWordCharacter).count
        guard Self.text(String(text.dropLast(rawLength)), endsAt: position) else { return }
        for var pending in replaced {
            let candidates = pending.sample.candidates
            // Only a word the decoder offered for that swipe counts: anything else is a rewrite,
            // not a correction (deleting a sentence to say something else rejects nothing).
            guard let index = candidates.firstIndex(where: { $0.spelling == finished.word })
                ?? candidates.firstIndex(where: { $0.spelling.lowercased() == finished.word.lowercased() })
            else { continue }
            pending.sample.label = index
            storeSwipeSample(pending.sample)
        }
    }

    /// The keyboard is closing: keeps swipes still in place at the end of the text.
    func commitSwipeSamples(ifInPlaceIn text: String) {
        let words = FinishedWord.lastWords(in: text, count: 2)
        if let awaiting = swipeSampleAwaitingConfirmation, words.last == awaiting.word || words.first == awaiting.word {
            storeSwipeSample(awaiting.sample)
        }
        if let latest = latestSwipeSample, words.last == latest.word {
            storeSwipeSample(latest.sample)
        }
        flushConfirmedSwipes()
        latestSwipeSample = nil
        swipeSampleAwaitingConfirmation = nil
        replacedSwipeSamples = []
    }

    /// The field was emptied by the app (usually a message sent): keeps waiting swipes, as
    /// learning keeps the pending word.
    func noteFieldEmptiedForSwipeLearning() {
        flushConfirmedSwipes()
        for pending in [swipeSampleAwaitingConfirmation, latestSwipeSample].compactMap(\.self) {
            storeSwipeSample(pending.sample)
        }
        latestSwipeSample = nil
        swipeSampleAwaitingConfirmation = nil
    }

    private func storeSwipeSample(_ sample: SwipeSample) {
        guard isSwipeLearningActive else { return }
        Self.swipeSampleCount = swipeSamples.append(sample, count: Self.swipeSampleCount)
        Self.swipesSinceTuning += 1
        retuneSwipesIfDue()
    }

    /// Retunes in the background every `swipesPerRetune` confirmed swipes, once there are
    /// enough to tune.
    func retuneSwipesIfDue() {
        guard !Self.isTuningSwipes, let count = Self.swipeSampleCount, count >= SwipeTuner.minimumSamples,
              Self.swipesSinceTuning >= Self.swipesPerRetune || Self.swipeTuning == nil
        else { return }
        Self.isTuningSwipes = true
        let store = swipeSamples
        let generation = Self.swipeDataGeneration
        let decoder = decoderEngine
        let centres = decoder?.letterCentres
        let since = Self.swipeModelSince()
        Task.detached(priority: .utility) {
            // Only swipes read by the current models: older ones carry another encoder's scores.
            let samples = store.samples().filter { $0.date >= since }
            let result = SwipeTuner.tune(samples)
            // Steps 2–3 re-run the encoder (about a second for a few hundred swipes); it shares
            // the decoder's lock, so a swipe meanwhile waits for one encoder run at most.
            let adaptation = decoder.flatMap { decoder in
                centres.flatMap { centres in
                    SwipePersonalizer.run(samples, tuning: result, keyCentres: centres, encode: decoder.reencode)
                }
            }
            await MainActor.run { [weak self] in
                Self.isTuningSwipes = false
                // Deleted meanwhile: drop the result.
                guard Self.swipeDataGeneration == generation else { return }
                store.saveTuning(result)
                Self.swipeTuning = result
                if let adaptation {
                    store.saveAdaptation(adaptation)
                    Self.swipeAdaptation = adaptation
                }
                Self.swipesSinceTuning = 0
                self?.updatePersonalization()
                self?.showFieldReadout()
            }
        }
    }

    /// Deletes the stored swipes and the tuning: this layout's, or every layout's.
    func deleteSwipeData(allLayouts: Bool = false) {
        if allLayouts {
            swipeSamples.deleteAllLayouts()
        } else {
            swipeSamples.deleteAll()
        }
        Self.swipeDataGeneration += 1
        Self.swipeSampleCount = 0
        Self.swipeTuning = nil
        Self.swipeAdaptation = nil
        Self.swipesSinceTuning = 0
        latestSwipeSample = nil
        swipeSampleAwaitingConfirmation = nil
        replacedSwipeSamples = []
        confirmedSwipeSamples = []
        updatePersonalization()
    }

    /// A sentence or two for the panel on what tuning has done.
    var swipeTuningSummary: String {
        let count = Self.swipeSampleCount ?? 0
        guard keyboardView.settings.swipeTuningEnabled, keyboardView.settings.learningEnabled else {
            return "Off. Turn on Adapt to my swiping in the Cursive app to tune swipe ranking to you."
        }
        if isPrivateModeOn {
            return "Paused in private mode: the standard ranking is used and nothing is kept."
        }
        return [rankingSummary(count: count), adaptationSummary(count: count)].joined(separator: " ")
    }

    /// Step 1, in a sentence or two.
    private func rankingSummary(count: Int) -> String {
        guard let tuning = Self.swipeTuning, tuning.encoderOnly != nil || tuning.withContext != nil else {
            let kinds = Self.swipeTuning.flatMap { tuning in
                tuning.withContextCount.map { "\($0) mid-sentence, \(tuning.encoderOnlyCount ?? 0) at sentence starts" }
            }
            return "Ranking is tuned once \(SwipeTuner.minimumSamples) swipes of a kind are kept (mid-sentence or "
                + "sentence start; \(count) kept so far" + (kinds.map { ": \($0) at the last check" } ?? "") + ")."
        }
        func describe(_ outcome: SwipeTuner.Outcome?, _ name: String) -> String? {
            guard let outcome else { return nil }
            let tested = "\(outcome.heldOutCount) test swipes"
            return outcome.weights == nil
                ? "\(name): tuning didn't help yet, so the standard ranking stays "
                + "(\(outcome.heldOutCorrectBefore) of \(tested) right)."
                : "\(name): tuned, \(outcome.heldOutCorrectAfter) of \(tested) right "
                + "(\(outcome.heldOutCorrectBefore) before)."
        }
        return [
            describe(tuning.withContext, "Mid-sentence"), describe(tuning.encoderOnly, "Sentence starts"),
        ].compactMap(\.self).joined(separator: " ")
    }

    /// Steps 2–3, in a sentence.
    private func adaptationSummary(count: Int) -> String {
        guard let outcome = Self.swipeAdaptation else {
            return count >= SwipePersonalizer.minimumSamples
                ? "Touch calibration is checked at the next tuning."
                : "Touch calibration starts at \(SwipePersonalizer.minimumSamples) kept swipes."
        }
        return outcome.calibration == nil
            ? "Touch calibration didn't help yet (\(outcome.heldOutCorrectPlain) of \(outcome.heldOutCount) "
            + "test swipes right without it, \(outcome.heldOutCorrectCalibrated) with)."
            : "Using touch calibration: \(outcome.heldOutCorrectCalibrated) of \(outcome.heldOutCount) test swipes "
            + "right, \(outcome.heldOutCorrectPlain) without."
    }
}
