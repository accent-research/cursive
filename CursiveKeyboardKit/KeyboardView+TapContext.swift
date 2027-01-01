import UIKit

/// Ephemeral per-word touch coordinate capture for spatial `Autocorrection` (`2026-11-29`).
///
/// Records pitch-normalized `(x, y)` lift points alongside each tapped ASCII letter on the letters
/// layer, and clears them as soon as a separator, swipe, layer switch, cursor move or session end
/// happens. Verified against the finished word's letter key so stale or mixed edits never match.
extension KeyboardView {
    struct WordTapBuffer {
        var letters: [UInt8] = []
        var points: [TapPoint] = []
        var keyCentres: [TapPoint] = []
        var isValid = true

        mutating func reset() {
            letters.removeAll(keepingCapacity: false)
            points.removeAll(keepingCapacity: false)
            keyCentres.removeAll(keepingCapacity: false)
            isValid = true
        }

        mutating func invalidate() {
            letters.removeAll(keepingCapacity: false)
            points.removeAll(keepingCapacity: false)
            keyCentres.removeAll(keepingCapacity: false)
            isValid = false
        }
    }

    /// Whether the letters layer uses the iPad's full-width staggered rows (`1.25`-unit Tab,
    /// `1.55`-unit Caps Lock, `2.0`-unit Left Shift / `1.5`-unit Right Shift).
    public var usesPadFullWidthLayout: Bool {
        padKeyWidth == .fullWidth && !letterLayout.isGrid
    }

    /// Pitch-normalized 2D centres (`a`–`z`) derived directly from the laid-out letter keys, or
    /// `nil` if the letters layer hasn't been laid out yet.
    public func laidOutKeyCentres() -> [TapPoint]? {
        currentPitchFrame()?.centres
    }

    public func clearWordTaps() {
        wordTaps.reset()
        lastSpaceTap = nil
    }

    /// Reads and clears the most recent pitch-normalized `.space` tap coordinate.
    public func takeLastSpaceTap() -> (point: TapPoint, keyCentres: [TapPoint])? {
        defer { lastSpaceTap = nil }
        return lastSpaceTap
    }

    /// Reads and clears the current word's tap coordinates when they match `word` letter-for-letter.
    public func takeWordTapContext(for word: String) -> TapContext? {
        defer { wordTaps.reset() }
        guard wordTaps.isValid,
              word.unicodeScalars.allSatisfy({
                  CharacterSet.letters.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
              }),
              let key = LexiconFormat.key(for: word, script: letterLayout.script),
              key.count >= 1,
              wordTaps.letters == key,
              wordTaps.points.count == key.count,
              !wordTaps.keyCentres.isEmpty,
              wordTaps.keyCentres.count <= LexiconFormat.maxAlphabetSize
        else { return nil }
        return TapContext(points: wordTaps.points, keyCentres: wordTaps.keyCentres)
    }

    /// Non-destructively snapshots current Latin tap coordinates for live Pinyin composition.
    public func currentPinyinTapContext(for cleanLetters: String) -> TapContext? {
        guard wordTaps.isValid,
              let key = LexiconFormat.key(for: cleanLetters, script: .latin),
              !key.isEmpty,
              wordTaps.letters == key,
              wordTaps.points.count == key.count,
              !wordTaps.keyCentres.isEmpty,
              wordTaps.keyCentres.count <= LexiconFormat.maxAlphabetSize
        else { return nil }
        return TapContext(points: wordTaps.points, keyCentres: wordTaps.keyCentres)
    }

    /// Drops `count` leading buffered taps after committing a Pinyin prefix candidate.
    public func dropLeadingWordTaps(_ count: Int) {
        guard count > 0 else { return }
        if wordTaps.isValid, count < wordTaps.letters.count, wordTaps.points.count == wordTaps.letters.count {
            wordTaps.letters.removeFirst(count)
            wordTaps.points.removeFirst(count)
        } else {
            wordTaps.reset()
        }
    }

    /// Simulates a finger tap lifting at `point` in `KeyboardView` coordinates (used by tests).
    public func tap(at point: CGPoint) {
        guard let target = key(at: point) else { return }
        trigger(target.spec.action, at: point)
    }

    func recordTapBeforeTrigger(_ action: KeyAction, at point: CGPoint?) {
        switch action {
        case .shift, .capsLock:
            return
        case .backspace:
            if wordTaps.isValid, !wordTaps.points.isEmpty {
                wordTaps.letters.removeLast()
                wordTaps.points.removeLast()
            } else {
                wordTaps.reset()
            }
        case let .character(char):
            guard let letter = singleLetterIndex(char) else { return }
            guard currentLayer == .letters, let point, wordTaps.isValid,
                  wordTaps.points.count < Autocorrection.maxSplitTokenLength,
                  let frame = currentPitchFrame()
            else {
                wordTaps.invalidate()
                return
            }
            let mapped = TapPoint(
                x: Float((point.x - frame.origin.x) / frame.pitchX),
                y: Float((point.y - frame.origin.y) / frame.pitchY)
            )
            wordTaps.keyCentres = frame.centres
            wordTaps.letters.append(letter)
            wordTaps.points.append(mapped)
        case .space:
            if currentLayer == .letters, let point, let frame = currentPitchFrame() {
                let mapped = TapPoint(
                    x: Float((point.x - frame.origin.x) / frame.pitchX),
                    y: Float((point.y - frame.origin.y) / frame.pitchY)
                )
                lastSpaceTap = (mapped, frame.centres)
            } else {
                lastSpaceTap = nil
            }
        default:
            return
        }
    }

    func recordTapAfterTrigger(_ action: KeyAction) {
        switch action {
        case .shift, .capsLock, .backspace, .space:
            return
        case let .character(char) where singleLetterIndex(char) != nil:
            return
        default:
            wordTaps.reset()
            lastSpaceTap = nil
        }
    }

    private func singleLetterIndex(_ text: String) -> UInt8? {
        letterLayout.script.primaryKeyIndex(for: text)
    }

    private struct PitchFrame {
        var origin: CGPoint
        var pitchX: CGFloat
        var pitchY: CGFloat
        var centres: [TapPoint]
    }

    private func currentPitchFrame() -> PitchFrame? {
        let count = letterLayout.script.alphabetSize
        var rawCentres = [CGPoint?](repeating: nil, count: count)
        var rowYs: [CGFloat] = []
        var xSpacings: [CGFloat] = []
        for row in keyViews {
            var prevLetterX: CGFloat?
            var rowLetterY: CGFloat?
            for view in row where view.bounds.width > 0 && view.bounds.height > 0 {
                guard case let .character(label) = view.spec.action,
                      let index = singleLetterIndex(label)
                else {
                    prevLetterX = nil
                    continue
                }
                let centre = view.center
                rawCentres[Int(index)] = centre
                rowLetterY = rowLetterY ?? centre.y
                if let prev = prevLetterX, centre.x > prev {
                    xSpacings.append(centre.x - prev)
                }
                prevLetterX = centre.x
            }
            if let rowY = rowLetterY {
                rowYs.append(rowY)
            }
        }
        let unwrapped = rawCentres.compactMap(\.self)
        guard unwrapped.count >= min(count, 16), !xSpacings.isEmpty, rowYs.count >= 3 else { return nil }
        xSpacings.sort()
        let ySpacings = zip(rowYs, rowYs.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.sorted()
        guard let pitchX = median(of: xSpacings), pitchX > 1,
              let pitchY = median(of: ySpacings), pitchY > 1
        else { return nil }
        let origin = rawCentres[0] ?? unwrapped[0]
        let normalized = rawCentres.map { maybePoint -> TapPoint in
            guard let point = maybePoint else { return TapPoint(x: .nan, y: .nan) }
            return TapPoint(x: Float((point.x - origin.x) / pitchX), y: Float((point.y - origin.y) / pitchY))
        }
        return PitchFrame(origin: origin, pitchX: pitchX, pitchY: pitchY, centres: normalized)
    }

    private func median(of sorted: [CGFloat]) -> CGFloat? {
        guard !sorted.isEmpty else { return nil }
        return sorted[sorted.count / 2]
    }
}
