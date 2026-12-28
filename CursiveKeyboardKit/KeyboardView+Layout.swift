import UIKit

extension KeyboardView {
    override public func layoutSubviews() {
        super.layoutSubviews()
        if lastLaidOutSize != .zero, lastLaidOutSize != bounds.size {
            dismissPopup()
        }
        lastLaidOutSize = bounds.size
        trailView.frame = bounds
        let area = keyArea
        layoutOneHandedButtons(beside: area)
        let hGap: CGFloat = 6
        // Tighter rows when short (landscape), so keys stay a usable height.
        let vGap: CGFloat = bounds.height < 200 ? 8 : 11
        let sideInset: CGFloat = 3
        let rowCount = CGFloat(keyViews.count)
        guard rowCount > 0 else { return }
        if bounds.width > 0 { StartupSignposts.mark("keys laid out") }
        let rowHeight = (bounds.height - vGap * rowCount) / rowCount
        // Unit width is set by the widest row (the 10-key top row).
        // Rows with flexible keys fit themselves to the others, so they don't count.
        let fixedRows = keyViews.filter { !$0.contains(where: \.spec.isFlexible) }
        let maxUnits = fixedRows.map { $0.reduce(0) { $0 + $1.spec.width } }.max() ?? 10
        let maxCount = CGFloat(fixedRows.map(\.count).max() ?? 10)
        let unit = (area.width - 2 * sideInset - hGap * (maxCount - 1)) / maxUnits

        // Rows with flexible keys span the same width as the letters layer's shift row (keys
        // may be narrower than letters, down to three quarters: the math row has eight), so
        // their end keys line up with shift and backspace.
        let shiftRow = KeyboardLayout.rows(for: .letters, showGlobe: false, pad: usesPadRows)[2]
        let shiftRowWidth = shiftRow.reduce(0) { $0 + $1.width } * unit
            + hGap * CGFloat(shiftRow.count - 1)

        for (rowIndex, row) in keyViews.enumerated() {
            let gaps = hGap * CGFloat(row.count - 1)
            let fixedUnits = row.filter { !$0.spec.isFlexible }.reduce(0) { $0 + $1.spec.width }
            let flexibleCount = CGFloat(row.count(where: \.spec.isFlexible))
            var flexibleWidth: CGFloat = 0
            var rowWidth = fixedUnits * unit + gaps
            var stretch: CGFloat = 1
            if flexibleCount > 0 {
                // The iPad's rows all span the full width (`KeyboardLayout.padRows`).
                let span = usesPadRows ? area.width - 2 * sideInset : shiftRowWidth
                flexibleWidth = max(unit * 0.75, (span - fixedUnits * unit - gaps) / flexibleCount)
                rowWidth += flexibleWidth * flexibleCount
            } else if rowIndex == keyViews.count - 1 || usesPadRows {
                // The bottom row always spans the full width, and on the iPad every row does
                // (rows with fewer keys have fewer gaps, so their keys widen a little).
                let target = area.width - 2 * sideInset
                stretch = (target - gaps) / (fixedUnits * unit)
                rowWidth = target
            }
            var x = area.minX + (area.width - rowWidth) / 2
            let y = vGap / 2 + CGFloat(rowIndex) * (rowHeight + vGap)
            for key in row {
                let width = key.spec.isFlexible ? flexibleWidth : key.spec.width * unit * stretch
                key.frame = CGRect(x: x, y: y, width: width, height: rowHeight)
                x += width + hGap
            }
        }
        splitKeys(area: area)
        swipeLayoutCache = nil
        updateStaticPreviewTrail()
    }

    /// Pulls the split keyboard's halves to the screen's edges: each key by its centre, the
    /// space bar stretched across the gap. On a row with an
    /// odd number of letters the middle one goes left ("g" in a s d f g | h j k l, as on
    /// Apple's split keyboard).
    func splitKeys(area: CGRect) {
        // The split keyboard puts the fold in its gap; otherwise the keys just step off it.
        if padKeyWidth != .split, let fold = foldGap {
            splitShift = nil
            clearFold(fold)
            return
        }
        guard padKeyWidth == .split, currentLayer != .digits, bounds.width > area.width + 1 else {
            splitShift = nil
            return
        }
        let shift = SplitShift(mid: area.midX, left: bounds.minX - area.minX, right: bounds.maxX - area.maxX)
        splitShift = shift
        for key in keyViews.joined() {
            var frame = key.frame
            if key.spec.action == .space {
                frame.size.width += shift.right - shift.left
                frame.origin.x += shift.left
            } else {
                frame.origin.x += frame.midX <= shift.mid + 1 ? shift.left : shift.right
            }
            key.frame = frame
        }
    }

    /// The iPhone Duo partly folded: each half of every row is squeezed towards its edge so no
    /// key sits on the fold (a few percent narrower; the space bar still spans it). A middle
    /// key straddling the centre goes to the side its centre is on, trimmed at the fold. The
    /// swipe model reads keys and path where they are on screen, so nothing else changes.
    func clearFold(_ fold: CGRect) {
        let mid = bounds.midX
        let leftScale = fold.minX / mid
        let rightScale = (bounds.maxX - fold.maxX) / (bounds.maxX - mid)
        func left(_ x: CGFloat) -> CGFloat {
            min(x, mid) * leftScale
        }
        func right(_ x: CGFloat) -> CGFloat {
            fold.maxX + (max(x, mid) - mid) * rightScale
        }
        for key in keyViews.joined() {
            let frame = key.frame
            let (minX, maxX): (CGFloat, CGFloat) = if key.spec.action == .space, currentLayer != .digits {
                (left(frame.minX), right(frame.maxX))
            } else if frame.midX <= mid + 1 {
                (left(frame.minX), left(frame.maxX))
            } else {
                (right(frame.minX), right(frame.maxX))
            }
            key.frame = CGRect(x: minX, y: frame.minY, width: maxX - minX, height: frame.height)
        }
    }
}

public extension KeyboardView {
    /// Height of the bar above the keys (suggestions; pop-ups may cover it).
    static let topBarHeight: CGFloat = 40

    /// The whole keyboard's height, top bar included. Landscape is shorter, like the
    /// system keyboard.
    /// `scale` is the user's keyboard height (`KeyboardSettings.keyboardHeight`): it scales
    /// the key rows, not the suggestions bar. A fraction of each device's usual height, so it
    /// carries over to other screen sizes.
    /// `isPad`: the iPad's full-width keyboard (not its floating one), a little taller in
    /// both orientations, like the system keyboard.
    static func preferredHeight(
        isLandscape: Bool, layout: LetterLayout = .qwerty, scale: Double = 1, isPad: Bool = false,
        isSplit: Bool = false
    ) -> CGFloat {
        // The grid layouts have five letter rows: taller, so keys stay a usable size (user,
        // 2026-11-13: not too tall, the grid is meant for one hand).
        let base: CGFloat = if isPad, !isSplit {
            layout.isGrid ? 380 : (layout.hasFourLetterRows ? 345 : 310)
        } else if layout.isGrid {
            isLandscape ? 230 : 320
        } else if layout.hasFourLetterRows {
            isLandscape ? 215 : 295
        } else {
            isLandscape ? 200 : 270
        }
        // Never so short that a row of keys gets thinner than `minimumKeyHeight` (the grid's six
        // rows in landscape at the smallest height did, 2026-11-13).
        let rows: CGFloat = layout.isGrid ? 6 : (layout.hasFourLetterRows ? 5 : 4)
        let keys = max(((base - topBarHeight) * CGFloat(scale)).rounded(), rows * (minimumKeyHeight + 8))
        return topBarHeight + keys
    }

    /// The smallest keys the layout makes: a floor against squeezed layouts (small phones,
    /// narrow one-handed keyboards, short keyboards), not a comfort target.
    static let minimumKeyWidth: CGFloat = 24
    static let minimumKeyHeight: CGFloat = 24

    /// The grid layouts in landscape keep their keys to a block in the middle rather than
    /// stretching eight columns across the whole screen.
    internal static let landscapeGridMaxWidth: CGFloat = 560

    /// Draws a static tapering swipe swoosh across four interior keys when previewing a theme.
    func updateStaticPreviewTrail() {
        guard showsStaticPreviewTrail else { return }
        guard letterLayout.supportsSwiping, currentLayer == .letters,
              bounds.width > 10, bounds.height > 10
        else {
            trailView.clear()
            return
        }
        trailView.showStaticPreview(through: previewTrailPoints())
    }

    private func previewTrailPoints() -> [CGPoint] {
        var latinByChar: [String: CGPoint] = [:]
        for key in keyViews.joined() {
            if case let .character(char) = key.spec.action, !key.frame.isEmpty {
                latinByChar[char.lowercased()] = CGPoint(x: key.frame.midX, y: key.frame.midY)
            }
        }
        let target = ["s", "i", "v", "e"]
        let matched = target.compactMap { latinByChar[$0] }
        if matched.count == target.count {
            return matched
        }
        let rows = keyViews.prefix(3).map { row in
            row.filter { key in
                if case .character = key.spec.action { return !key.frame.isEmpty }
                return false
            }
        }
        guard rows.count >= 3, rows.allSatisfy({ !$0.isEmpty }) else { return [] }
        func pick(row: Int, fraction: Double) -> CGPoint {
            let keys = rows[row]
            let idx = min(max(Int((Double(keys.count - 1) * fraction).rounded()), 0), keys.count - 1)
            let frame = keys[idx].frame
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        return [
            pick(row: 1, fraction: 0.20),
            pick(row: 0, fraction: 0.72),
            pick(row: 2, fraction: 0.42),
            pick(row: 0, fraction: 0.28),
        ]
    }
}
