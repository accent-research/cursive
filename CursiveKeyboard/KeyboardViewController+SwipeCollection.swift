import CursiveKeyboardKit
import UIKit

/// TEMPORARY: swipe collection for the 0.3 test builds (user, 2026-11-18; remove in 0.3.1, and
/// add `SwipeCollection.folderName` and its defaults to `removeSwipeLearningData`). Debug
/// builds only, off until switched on in the keyboard's panel. Stores each swipe (path, keys,
/// the two words before it, candidates with score parts, timing, memory, heat) and what
/// happened to its word, for pair decoding, the template term and performance work. Never in
/// private mode, sensitive fields, fields that hide their text or turn autocorrection off.
/// See `SwipeCollection` and `docs/privacy.md`.
extension KeyboardViewController {
    /// Replaced by tests with one in a temporary folder.
    static var swipeCollection = SwipeCollection()
    /// Collected swipes already marked kept (a word is confirmed once).
    static var collectedKept: Set<Int> = []

    /// Offered at all: development builds only.
    static var offersSwipeCollection: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    var isSwipeCollectionOn: Bool {
        Self.offersSwipeCollection && Self.swipeCollection.isEnabled
    }

    /// Swipes are collected in this field now.
    var collectsSwipesHere: Bool {
        isSwipeCollectionOn && !isPrivateModeOn && !isSensitiveField && !isFieldBlind
            && textDocumentProxy.autocorrectionType != .no && !Self.swipeCollection.isFull
    }

    /// The panel's collection rows (nil: not offered).
    var swipeCollectionPanelState: KeyboardPanelView.SwipeCollectionState? {
        guard Self.offersSwipeCollection else { return nil }
        return .init(
            isOn: isSwipeCollectionOn, count: Self.swipeCollection.swipeCount, isFull: Self.swipeCollection.isFull
        )
    }

    func setSwipeCollection(_ isOn: Bool) {
        Self.swipeCollection.isEnabled = isOn
    }

    func deleteCollectedSwipes() {
        Self.swipeCollection.delete()
        Self.collectedKept = []
    }

    /// A new swipe's id, if it will be stored (set it on the suggestions before they're used).
    func collectedSwipeID() -> Int? {
        collectsSwipesHere && decoderEngine?.lastDetail != nil ? Self.swipeCollection.nextID() : nil
    }

    /// Stores a swipe just inserted. `previous`: the bar's state before it (the word before,
    /// if the cursor was right after it); `context`: the sentence's words before the swipe.
    func collectSwipe(_ swiped: SwipeSuggestions, passedOver: Bool, read: SwipeRead, previous: SwipeSuggestions?) {
        let path = read.path, shown = read.shown, context = read.context
        guard let id = swiped.sampleID, let detail = decoderEngine?.lastDetail,
              let capture = keyboardView.lastSwipeCapture
        else { return }
        let collection = Self.swipeCollection
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = "\(version) (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let casing = switch swiped.casing {
        case .asIs: "asIs"
        case .capitalized: "capitalized"
        case .upper: "upper"
        }
        let timing = detail.timing
        let record = SwipeCollection.Swipe(
            id: id, t: collection.elapsed(), build: build,
            layout: keyboardView.letterLayout.rawValue, split: capture.split, twoThumbs: capture.twoThumbs,
            width: capture.width, height: capture.height,
            keys: capture.keys.filter { $0.label.count == 1 && ("a" ... "z").contains($0.label) }
                .map(SwipeCollection.Key.init),
            points: path.points.map { [$0.x, $0.y, $0.time].map { ($0 * 100_000).rounded() / 100_000 } },
            context: Array(context.suffix(SwipeCollection.contextWords)), sentenceStart: context.isEmpty,
            previous: previous?.sampleID, casing: casing, candidates: detail.candidates, alpha: detail.alpha,
            shown: shown, inserted: swiped.current, passedOver: passedOver,
            timing: SwipeCollection.Timing(
                preprocess: timing.preprocess, inference: timing.inference, search: timing.search,
                context: timing.context,
                liftToText: (ProcessInfo.processInfo.systemUptime - capture.liftTime) * 1000,
                previews: detail.previews.count, previewTotal: detail.previews.totalMs,
                previewMax: detail.previews.maxMs, touchSamples: capture.touchSamples,
                deliveryMaxGap: capture.maxDeliveryGap, deliveryLongGaps: capture.longDeliveryGaps,
                stages: Self.liftStages(capture, textIn: swipeTextInTime, marks: swipeMarks)
            ),
            device: .now()
        )
        collection.append(record)
    }

    /// Where the time from lift to text goes, in ms (item 19, 2026-11-19): `wait` the path
    /// prepared and the decode queued (and any running preview giving way), `decode` the
    /// decode itself, `toMain` its result reaching the main thread, `insert` the keyboard's work
    /// up to the word going in, `after` the bar and predictions once it's in. Nil when the
    /// swipe was decoded on the main thread.
    /// `marks` split `insert` further (`insert.settings`, `.prepare`, `.reswipe`, `.pairs`,
    /// `.space`, `.insertText`: each from the checkpoint before it).
    static func liftStages(
        _ capture: KeyboardView.SwipeCapture, textIn: TimeInterval, marks: [(name: String, time: TimeInterval)] = []
    ) -> [String: Double]? {
        guard capture.decodeStart > 0, capture.onMain > 0, textIn >= capture.onMain else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let millis = { (seconds: TimeInterval) in (seconds * 1_000_000).rounded() / 1000 }
        var stages = [
            "wait": millis(capture.decodeStart - capture.liftTime),
            "decode": millis(capture.decodeEnd - capture.decodeStart),
            "toMain": millis(capture.onMain - capture.decodeEnd),
            "insert": millis(textIn - capture.onMain),
            "after": millis(now - textIn),
        ]
        var last = capture.onMain
        for mark in marks where mark.time >= last {
            stages["insert." + mark.name] = millis(mark.time - last)
            last = mark.time
        }
        return stages
    }

    /// A checkpoint in a swipe's way to the text (development builds' swipe log only).
    func markSwipe(_ name: String) {
        guard Self.offersSwipeCollection else { return }
        swipeMarks.append((name, ProcessInfo.processInfo.systemUptime))
    }

    /// What happened to a collected swipe's word.
    func collectOutcome(
        _ kind: SwipeCollection.OutcomeKind, of swipe: SwipeSuggestions?, word: String? = nil, offered: Bool? = nil
    ) {
        guard let id = swipe?.sampleID, isSwipeCollectionOn else { return }
        let collection = Self.swipeCollection
        collection.append(.init(id: id, t: collection.elapsed(), kind: kind, word: word, offered: offered))
    }

    /// The pending word was just confirmed (learned): if it's a collected swipe's word, it was kept.
    func collectKept(_ word: String) {
        guard isSwipeCollectionOn,
              let record = swipedWords.last(where: { $0.swipe.current == word && $0.swipe.sampleID != nil }),
              let id = record.swipe.sampleID, Self.collectedKept.insert(id).inserted
        else { return }
        collectOutcome(.kept, of: record.swipe, word: word)
    }
}

extension KeyboardViewController {
    /// Odd touches go in the collection too, under the same rules as swipes (never in
    /// private mode or sensitive fields): timings, distances and gesture names only.
    func keyboardView(_: KeyboardView, diagnostic: TouchDiagnostic) {
        guard collectsSwipesHere else { return }
        let collection = Self.swipeCollection
        let t = collection.elapsed()
        switch diagnostic {
        case let .cancelled(duration, distance, swiping, recognizers):
            collection.append(SwipeCollection.TouchEvent(
                t: t, kind: "cancelled", duration: duration, distance: distance, swiping: swiping,
                recognizers: recognizers
            ))
        case let .stale(age):
            collection.append(SwipeCollection.TouchEvent(t: t, kind: "stale", duration: age))
        }
    }
}

/// A finished swipe as the keyboard read it, for the swipe collection: its path, the words it
/// offered, and the sentence's words before it.
struct SwipeRead {
    let path: SwipePath
    let shown: [String]
    let context: [String]
}
