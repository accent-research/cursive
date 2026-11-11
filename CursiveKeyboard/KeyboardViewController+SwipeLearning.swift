import CursiveKeyboardKit
import UIKit

/// "Adapt to my swiping" (`docs/design-notes.md` → Next steps 11): confirmed swipes are
/// stored (`SwipeSampleStore`) and the decoder's ranking weights retuned from them
/// (`SwipeTuner`). What's kept and how it's deleted is in `docs/privacy.md`.
///
/// A swipe is confirmed like a learned word: the word kept after it (the top choice, or the
/// alternative picked) is finished, and then the next word is finished with it unchanged.
extension KeyboardViewController {
    /// A swipe waiting to be confirmed, and its word as `FinishedWord` will see it.
    struct PendingSwipeSample {
        var sample: SwipeSample
        var word: String
    }

    /// Confirmed swipes between retunings.
    static let swipesPerRetune = 25

    /// "Adapt to my swiping" on in the app, and learning in use ("Learn my words" on, not
    /// private mode or a sensitive field).
    var isSwipeLearningActive: Bool {
        keyboardView.settings.swipeTuningEnabled && isLearningActive
    }

    /// Loads the stored tuning and count once per keyboard process, and removes the old
    /// swipe log's leftovers.
    func setUpSwipeLearning() {
        guard !Self.swipeLearningLoaded else { return }
        Self.swipeLearningLoaded = true
        swipeSamples.removeLegacySwipeLog()
        let count = swipeSamples.lineCount()
        let tuning = swipeSamples.tuning()
        Self.swipeSampleCount = count
        Self.swipeTuning = tuning
        Self.swipesSinceTuning = tuning.map { $0.sampleCount == count ? 0 : Self.swipesPerRetune } ?? count
    }

    /// The decoder records samples and uses the tuning only while swipe learning is active.
    func updateSwipeLearning() {
        guard let futoDecoder else { return }
        let active = isSwipeLearningActive
        if futoDecoder.recordsSamples != active {
            futoDecoder.recordsSamples = active
        }
        let weights = active ? Self.swipeTuning : nil
        if futoDecoder.personalWeights != weights {
            futoDecoder.personalWeights = weights
        }
        if !active {
            latestSwipeSample = nil
            swipeSampleAwaitingConfirmation = nil
        }
    }

    /// Holds the swipe just inserted until it's confirmed.
    func captureSwipeSample(_ suggestions: SwipeSuggestions) {
        latestSwipeSample = nil
        guard isSwipeLearningActive, var sample = futoDecoder?.lastSample,
              let spelling = suggestions.candidates.first,
              let index = sample.candidates.firstIndex(where: { $0.spelling == spelling }),
              let word = FinishedWord(textBeforeCursor: suggestions.current)?.word
        else { return }
        sample.label = index
        latestSwipeSample = PendingSwipeSample(sample: sample, word: word)
    }

    /// The user swapped a swiped word (`old`, as shown) for the alternative `new` (decoder
    /// spelling `spelling`): that's the word to learn from, if it's kept.
    func relabelSwipeSample(from old: String, to new: String, spelling: String?) {
        guard let oldWord = FinishedWord(textBeforeCursor: old)?.word else { return }
        func relabel(_ pending: PendingSwipeSample?) -> PendingSwipeSample? {
            guard var pending, pending.word == oldWord else { return pending }
            guard let spelling, let index = pending.sample.candidates.firstIndex(where: { $0.spelling == spelling }),
                  let newWord = FinishedWord(textBeforeCursor: new)?.word
            else { return nil }
            pending.sample.label = index
            pending.word = newWord
            return pending
        }
        latestSwipeSample = relabel(latestSwipeSample)
        swipeSampleAwaitingConfirmation = relabel(swipeSampleAwaitingConfirmation)
    }

    /// A word was just finished (before `learnFinishedWord`'s own checks): confirms the
    /// swipe before it if that's still in place, and starts waiting on the swiped word if
    /// this is it.
    func noteFinishedWordForSwipeLearning(text: String) {
        guard let finished = FinishedWord(textBeforeCursor: text) else { return }
        if let awaiting = swipeSampleAwaitingConfirmation {
            swipeSampleAwaitingConfirmation = nil
            if FinishedWord.lastWords(in: text, count: 2) == [awaiting.word, finished.word] {
                storeSwipeSample(awaiting.sample)
            }
        }
        if let latest = latestSwipeSample {
            latestSwipeSample = nil
            if finished.word == latest.word {
                swipeSampleAwaitingConfirmation = latest
            }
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
        latestSwipeSample = nil
        swipeSampleAwaitingConfirmation = nil
    }

    /// The field was emptied by the app (usually a message sent): keeps waiting swipes, as
    /// learning keeps the pending word.
    func noteFieldEmptiedForSwipeLearning() {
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
        Task.detached(priority: .utility) {
            let result = SwipeTuner.tune(store.samples())
            await MainActor.run { [weak self] in
                Self.isTuningSwipes = false
                // Deleted meanwhile: drop the result.
                guard Self.swipeDataGeneration == generation else { return }
                store.saveTuning(result)
                Self.swipeTuning = result
                Self.swipesSinceTuning = 0
                self?.updatePersonalization()
                self?.showFieldReadout()
            }
        }
    }

    /// Deletes the stored swipes and the tuning.
    func deleteSwipeData() {
        swipeSamples.deleteAll()
        Self.swipeDataGeneration += 1
        Self.swipeSampleCount = 0
        Self.swipeTuning = nil
        Self.swipesSinceTuning = 0
        latestSwipeSample = nil
        swipeSampleAwaitingConfirmation = nil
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
        guard let tuning = Self.swipeTuning, tuning.encoderOnly != nil || tuning.withContext != nil else {
            return "Ranking is tuned to your swipes once \(SwipeTuner.minimumSamples) are kept (\(count) so far)."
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
}
