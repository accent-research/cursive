import UIKit

/// Where the keys go (the full width, one-handed, the iPad's compact and split blocks, around the
/// iPhone Duo's fold). Moved out of `KeyboardView.swift` for SwiftLint's size limits (2026-11-28).
extension KeyboardView {
    /// Where the keys go: the full width, or the one-handed part of it.
    /// The narrowest the keys can be laid out with every key at least `minimumKeyWidth`.
    var minimumKeyAreaWidth: CGFloat {
        let fixedRows = keyViews.filter { !$0.contains(where: \.spec.isFlexible) }
        let units = fixedRows.map { $0.reduce(0) { $0 + $1.spec.width } }.max() ?? 10
        let count = CGFloat(fixedRows.map(\.count).max() ?? 10)
        return units * Self.minimumKeyWidth + (count - 1) * 6 + 2 * 3
    }

    var keyArea: CGRect {
        guard let side = effectiveOneHandedSide else {
            var maxWidth: CGFloat = switch padKeyWidth {
            case .compact: Self.padKeyAreaWidth
            case .split: Self.splitBlockWidth
            default: .infinity
            }
            if letterLayout.usesCompactBlockOnWideScreens, currentLayer == .letters,
               bounds.width > 2 * bounds.height || padKeyWidth != nil
            {
                maxWidth = min(maxWidth, Self.landscapeGridMaxWidth)
            }
            if bounds.width > maxWidth {
                return CGRect(
                    x: ((bounds.width - maxWidth) / 2).rounded(),
                    y: 0,
                    width: maxWidth,
                    height: bounds.height
                )
            }
            return bounds
        }
        // The one-handed width, but never so narrow the keys get smaller than the minimum (on a
        // small phone, or with Dvorak's eleven-key row, it's wider than the setting).
        let width = min(bounds.width, max((bounds.width * settings.oneHandedWidth).rounded(), minimumKeyAreaWidth))
        return CGRect(x: side == .left ? 0 : bounds.width - width, y: 0, width: width, height: bounds.height)
    }

    /// One-handed only in portrait: landscape is wide and short enough for both thumbs. Never
    /// on the iPad, nor on the iPhone Duo's inner screen in either orientation (user,
    /// 2026-11-14: it's held in both hands; the outer screen keeps it).
    var effectiveOneHandedSide: Hand? {
        padKeyWidth != nil || isWideScreen || bounds.width > 3 * bounds.height || foldGap != nil ? nil : oneHandedSide
    }

    /// Two-thumb words on unsplit layouts (Keys → Two-thumb swiping; user, 2026-11-16). Split
    /// layouts always have them.
    var twoThumbsUnsplit: Bool {
        settings.usesTwoThumbs(isDuoOuterScreen: isDuoOuterScreen)
    }

    /// The iPad's own rows: full width, except the grid's letters (they keep their block).
    var usesPadRows: Bool {
        padKeyWidth == .fullWidth && !(currentLayer == .letters && letterLayout.usesCompactBlockOnWideScreens)
    }

    /// The compact iPad keys' block: keys about as wide as on a big iPhone in landscape (iPad
    /// mini in portrait, 744 pt, is just under it and uses its full width).
    public static let padKeyAreaWidth: CGFloat = 760

    /// The split keyboard's two halves together: laid out like a big iPhone's keys in this
    /// width, then pulled apart to the screen's edges (`splitShift`).
    public static let splitBlockWidth: CGFloat = 480

    /// The split keyboard's halves: keys left of `mid` (in the block they're laid out in) move
    /// by `left`, the rest by `right`; the space bar spans the gap. Nil when not split.
    struct SplitShift {
        var mid: CGFloat
        var left: CGFloat
        var right: CGFloat

        /// Where a point on screen was in the block before the split: the path and keys the
        /// swipe model reads, so a split swipe looks like any other. A point in the gap
        /// is spread across the middle.
        func unsplit(_ x: CGFloat) -> CGFloat {
            let leftEnd = mid + left
            let rightStart = mid + right
            if x <= leftEnd {
                return x - left
            }
            if x >= rightStart {
                return x - right
            }
            return mid
        }
    }

    /// The iPhone Duo's fold when it's partly folded and crosses the keyboard: Apple's guidance
    /// is to keep content off it (HIG "Designing for iPhone Duo" → Reserved regions). The keys
    /// split around it like the iPad's split keyboard, so the halves stay where they were and
    /// only the middle moves (user, 2026-11-14). Nil when flat, closed, or not on a Duo.
    public var foldGap: CGRect? {
        if let testFoldGap {
            return testFoldGap
        }
        // Reserved regions (the Duo's fold) are iOS 27.1 and later; earlier there's no Duo.
        guard #available(iOS 27.1, *) else { return nil }
        let fold = reservedRegions(kind: .division).first { region in
            region.isActive && region.frame.intersects(bounds)
                && region.frame.height >= bounds.height / 2 && region.frame.width < bounds.width / 3
        }
        return fold.map { $0.frame.intersection(bounds) }
    }

    /// The letter keys and the shift key, the only keys whose look depends on shift.
    func refreshShiftLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        for key in keyViews.joined() {
            switch key.spec.action {
            case .character, .shift, .capsLock:
                key.configure(shift: effectiveShift)
            default:
                break
            }
        }
    }

    func refreshUppercaseLetters() {
        let upper = settings.uppercaseKeys && currentLayer == .letters
        for key in keyViews.joined() {
            key.showsUppercaseLetters = upper
        }
    }

    func refreshLabels() {
        let effectiveShift = currentLayer == .letters ? shiftState : .off
        for key in keyViews.flatMap(\.self) {
            key.configure(shift: effectiveShift)
            if case let .character(char) = key.spec.action, settings.symbolHintsShown {
                key.hint = KeyboardLayout.secondary(for: char, layer: currentLayer, letters: letterLayout)
            } else if key.spec.action == .emoji, settings.symbolHintsShown {
                // What holding it opens.
                key.hint = currentLayer == .math ? "123" : "π∫"
            } else {
                key.hint = nil
            }
        }
    }
}
