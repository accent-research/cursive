import CursiveKeyboardKit
import CoreGraphics
import Foundation

/// Pure coaching evaluation, layout-aware diagram geometry, and animated stroke sampling for
/// teaching Swype-style swipe-up capitalization (`docs/roadmap.md` §5.1).
nonisolated enum SwipeUpTutorial {
    static let demoWord = "cursive"
    static let demoLetter: Character = "c"
    private static let demoLetters = Array(demoWord)

    enum Mode: String, CaseIterable, Sendable {
        case word
        case allCaps
        case singleLetter

        var title: String {
            switch self {
            case .word: String(localized: "Capitalize a word", bundle: AppStrings.bundle)
            case .allCaps: String(localized: "ALL CAPS", bundle: AppStrings.bundle)
            case .singleLetter: String(localized: "Single capital", bundle: AppStrings.bundle)
            }
        }

        var instruction: String {
            switch self {
            case .word:
                String(localized: """
                    Touch a word's first letter, slide up into the suggestions bar above the keys, and \
                    continue through the rest of the word.
                    """, bundle: AppStrings.bundle)
            case .allCaps:
                String(localized: """
                    Touch a word's first letter, slide up into the suggestions bar and loop above the keys \
                    (or dip up into the bar twice), then continue through the rest of the word.
                    """, bundle: AppStrings.bundle)
            case .singleLetter:
                String(localized: """
                    Touch a letter, slide up into the suggestions bar, and lift your finger above the \
                    keys to type just that capital letter.
                    """, bundle: AppStrings.bundle)
            }
        }

        var placeholder: String {
            switch self {
            case .word: String(localized: "Swipe “Cursive” (or any word)", bundle: AppStrings.bundle)
            case .allCaps: String(localized: "Swipe “CURSIVE” (or any word)", bundle: AppStrings.bundle)
            case .singleLetter: String(localized: "Swipe up and lift in the bar", bundle: AppStrings.bundle)
            }
        }
    }

    enum Outcome: Equatable, Sendable {
        case capitalizedWord(String)
        case lowercaseWord(String)
        case allCapsWord(String)
        case titleCaseInAllCapsMode(String)
        case lowercaseInAllCapsMode(String)
        case singleCapitalInWordMode(String)
        case tappedLetter
        case capitalLetter(String)
        case lowercaseLetter(String)
        case wordInsteadOfLetter(String)

        var isSuccess: Bool {
            switch self {
            case .capitalizedWord, .allCapsWord, .capitalLetter: true
            default: false
            }
        }

        var message: String {
            switch self {
            case let .capitalizedWord(word):
                String(localized: "Capitalized “\(word)”!", bundle: AppStrings.bundle)
            case let .lowercaseWord(word):
                String(localized: """
                    “\(word)” stayed lowercase — slide up into the suggestions bar right from the first \
                    letter before moving sideways.
                    """, bundle: AppStrings.bundle)
            case let .allCapsWord(word):
                String(localized: "Swiped “\(word)” in ALL CAPS!", bundle: AppStrings.bundle)
            case let .titleCaseInAllCapsMode(word):
                String(localized: """
                    “\(word)” capitalized only the first letter — loop above the keys (or dip into the bar \
                    twice) before continuing the swipe.
                    """, bundle: AppStrings.bundle)
            case let .lowercaseInAllCapsMode(word):
                String(localized: """
                    “\(word)” stayed lowercase — slide up into the suggestions bar and loop above the keys \
                    before moving sideways.
                    """, bundle: AppStrings.bundle)
            case let .singleCapitalInWordMode(letter):
                String(localized: """
                    Typed “\(letter)” — to capitalize a whole word, come back onto the keys and swipe \
                    the rest of the word before lifting.
                    """, bundle: AppStrings.bundle)
            case .tappedLetter:
                String(localized: """
                    Swipe in one stroke: touch the first letter, slide up into the suggestions bar, then \
                    swipe the rest of the word.
                    """, bundle: AppStrings.bundle)
            case let .capitalLetter(letter):
                String(localized: "Typed capital “\(letter)”!", bundle: AppStrings.bundle)
            case let .lowercaseLetter(letter):
                String(localized: """
                    “\(letter)” stayed lowercase — slide up into the suggestions bar above the top row \
                    before lifting.
                    """, bundle: AppStrings.bundle)
            case let .wordInsteadOfLetter(word):
                String(localized: """
                    That swiped “\(word)” — for a single capital letter, lift your finger while it's \
                    still in the suggestions bar.
                    """, bundle: AppStrings.bundle)
            }
        }
    }

    struct KeyTile: Equatable, Sendable {
        let character: Character
        let frame: CGRect
        var isOrigin: Bool { character == SwipeUpTutorial.demoLetter }
        var isPathKey: Bool { SwipeUpTutorial.demoLetters.contains(character) }
    }

    static func evaluate(old: String, new: String, mode: Mode) -> Outcome? {
        guard !new.isEmpty, new.count > old.count else { return nil }
        if !new.hasPrefix(old) {
            let oldLast = old.split(whereSeparator: \.isWhitespace).last?.lowercased()
            let newLast = new.split(whereSeparator: \.isWhitespace).last?.lowercased()
            if oldLast != nil, oldLast == newLast {
                return nil
            }
        }
        let rawAdded = new.hasPrefix(old)
            ? String(new.dropFirst(old.count))
            : (new.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "")
        let appendedMidWord = new.hasPrefix(old)
            && (old.last?.isLetter == true)
            && (rawAdded.first?.isWhitespace == false)
        let letters = rawAdded
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0 == "'" || $0 == "’" }
        guard let first = letters.first, first.isLetter else { return nil }
        if appendedMidWord && letters.count == 1 {
            if mode == .word || mode == .allCaps { return .tappedLetter }
            return first.isUppercase ? .capitalLetter(String(first)) : .lowercaseLetter(String(first))
        }
        switch mode {
        case .word:
            if letters.count >= 2 {
                return first.isUppercase ? .capitalizedWord(letters) : .lowercaseWord(letters)
            }
            return first.isUppercase ? .singleCapitalInWordMode(String(first)) : .tappedLetter
        case .allCaps:
            if letters.count >= 2 {
                let alpha = letters.filter(\.isLetter)
                if !alpha.isEmpty && alpha.allSatisfy(\.isUppercase) {
                    return .allCapsWord(letters)
                }
                return first.isUppercase ? .titleCaseInAllCapsMode(letters) : .lowercaseInAllCapsMode(letters)
            }
            return first.isUppercase ? .singleCapitalInWordMode(String(first)) : .tappedLetter
        case .singleLetter:
            if letters.count == 1 {
                return first.isUppercase ? .capitalLetter(String(first)) : .lowercaseLetter(String(first))
            }
            return .wordInsteadOfLetter(letters)
        }
    }

    static func keyTiles(
        for layout: LetterLayout, in size: CGSize, barHeight: CGFloat = 28, barGap: CGFloat = 8
    ) -> [KeyTile] {
        guard size.width > 0, size.height > barHeight + barGap else { return [] }
        let rows = layout.rowStrings.map { $0.unicodeScalars.map(Character.init) }
        let maxColumns = CGFloat(rows.map(\.count).max() ?? 1)
        let keyPitchX = size.width / max(maxColumns, 1)
        let gapX = max(2, keyPitchX * 0.14)
        let keyWidth = max(4, keyPitchX - gapX)
        let keysHeight = size.height - barHeight - barGap
        let rowCount = CGFloat(max(rows.count, 1))
        let gapY = max(2, (keysHeight / rowCount) * 0.16)
        let keyHeight = max(4, (keysHeight - gapY * max(0, rowCount - 1)) / rowCount)
        var tiles: [KeyTile] = []
        for (rowIndex, row) in rows.enumerated() {
            let rowWidth = CGFloat(row.count) * keyWidth + CGFloat(max(0, row.count - 1)) * gapX
            let startX = (size.width - rowWidth) / 2
            let y = barHeight + barGap + CGFloat(rowIndex) * (keyHeight + gapY)
            for (colIndex, char) in row.enumerated() {
                let x = startX + CGFloat(colIndex) * (keyWidth + gapX)
                tiles.append(KeyTile(character: char, frame: CGRect(x: x, y: y, width: keyWidth, height: keyHeight)))
            }
        }
        return tiles
    }

    private static func interpolateSegment(from start: CGPoint, to end: CGPoint, steps: Int) -> [CGPoint] {
        guard steps > 0 else { return [start, end] }
        return (0 ... steps).map { step in
            let frac = CGFloat(step) / CGFloat(steps)
            return CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac)
        }
    }
}

nonisolated extension SwipeUpTutorial {
    struct BarPreview: Equatable, Sendable {
        let left: String?
        let center: String?
        let right: String?
        let highlighted: Bool
    }

    static func sampledPath(
        for layout: LetterLayout, mode: Mode, in size: CGSize, barHeight: CGFloat = 28, barGap: CGFloat = 8
    ) -> [CGPoint] {
        let tiles = keyTiles(for: layout, in: size, barHeight: barHeight, barGap: barGap)
        let centers = Dictionary(uniqueKeysWithValues: tiles.map {
            ($0.character, CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        })
        let sequence = demoCharacters(for: layout)
        guard let originChar = sequence.first, let origin = centers[originChar] else { return [] }
        let barApexY = barHeight * 0.5
        if mode == .singleLetter {
            return interpolateSegment(from: origin, to: CGPoint(x: origin.x, y: barApexY), steps: 14)
        }
        let restCenters = sequence.dropFirst().compactMap { centers[$0] }
        if mode == .allCaps {
            return allCapsPath(origin: origin, restCenters: restCenters, size: size, barHeight: barHeight)
        }
        let firstNext = restCenters.first ?? origin
        let shiftDirection: CGFloat = firstNext.x >= origin.x ? 1 : -1
        let preferredOffset = min(max((firstNext.x - origin.x) * 0.18, -14), 14)
        let hairpinOffset = abs(preferredOffset) >= 8 ? preferredOffset : shiftDirection * 12
        let clampedApexX = min(max(origin.x + hairpinOffset, 12), max(12, size.width - 12))
        let upPeak = CGPoint(x: origin.x, y: barHeight * 0.56)
        let hairpin = CGPoint(x: (origin.x + clampedApexX) * 0.5, y: barHeight * 0.34)
        let downExit = CGPoint(x: clampedApexX, y: barHeight * 0.58)
        let waypoints = [origin, upPeak, hairpin, downExit] + restCenters
        var samples: [CGPoint] = [origin]
        for (start, end) in zip(waypoints, waypoints.dropFirst()) {
            samples.append(contentsOf: interpolateSegment(from: start, to: end, steps: 10).dropFirst())
        }
        return samples
    }

    static func prefixPath(_ points: [CGPoint], progress: Double) -> (trail: [CGPoint], finger: CGPoint) {
        guard let first = points.first else { return ([], .zero) }
        let clamped = min(max(progress, 0), 1)
        guard points.count > 1, clamped > 0 else { return ([first], first) }
        var lengths: [CGFloat] = [0]
        var total: CGFloat = 0
        for (lhs, rhs) in zip(points, points.dropFirst()) {
            total += hypot(rhs.x - lhs.x, rhs.y - lhs.y)
            lengths.append(total)
        }
        guard total > 0 else { return ([first], first) }
        let target = total * CGFloat(clamped)
        var trail: [CGPoint] = [first]
        for index in 1 ..< points.count {
            if lengths[index] <= target {
                trail.append(points[index])
            } else {
                let prev = lengths[index - 1]
                let span = max(lengths[index] - prev, 0.0001)
                let startPoint = points[index - 1]
                let endPoint = points[index]
                let fraction = (target - prev) / span
                let tip = CGPoint(
                    x: startPoint.x + (endPoint.x - startPoint.x) * fraction,
                    y: startPoint.y + (endPoint.y - startPoint.y) * fraction
                )
                trail.append(tip)
                return (trail, tip)
            }
        }
        return (trail, points.last ?? first)
    }

    static func barPreview(mode: Mode, progress: Double) -> BarPreview {
        switch mode {
        case .word:
            if progress < 0.18 { return BarPreview(left: nil, center: nil, right: nil, highlighted: false) }
            if progress < 0.45 { return BarPreview(left: "c", center: "C", right: nil, highlighted: true) }
            return BarPreview(left: "cursive", center: "Cursive", right: "curves", highlighted: true)
        case .allCaps:
            if progress < 0.14 { return BarPreview(left: nil, center: nil, right: nil, highlighted: false) }
            if progress < 0.32 { return BarPreview(left: "c", center: "C", right: nil, highlighted: true) }
            if progress < 0.52 { return BarPreview(left: "c", center: "ALL CAPS", right: nil, highlighted: true) }
            return BarPreview(left: "cursive", center: "CURSIVE", right: "curves", highlighted: true)
        case .singleLetter:
            if progress < 0.45 { return BarPreview(left: nil, center: nil, right: nil, highlighted: false) }
            return BarPreview(left: "c", center: "C", right: nil, highlighted: true)
        }
    }

    private static func allCapsPath(
        origin: CGPoint,
        restCenters: [CGPoint],
        size: CGSize,
        barHeight: CGFloat
    ) -> [CGPoint] {
        let firstNext = restCenters.first ?? origin
        let shiftDirection: CGFloat = firstNext.x >= origin.x ? 1 : -1
        let loopRadiusX: CGFloat = min(14, size.width * 0.06)
        let loopRadiusY: CGFloat = max(4, barHeight * 0.28)
        let loopCenterX = min(
            max(origin.x + shiftDirection * loopRadiusX * 0.35, loopRadiusX + 6),
            max(loopRadiusX + 6, size.width - loopRadiusX - 6)
        )
        let loopCenterY = barHeight * 0.50
        let loopPoints: [CGPoint] = (0 ... 16).map { step in
            let angle = CGFloat.pi / 2 - shiftDirection * (2 * CGFloat.pi) * CGFloat(step) / 16
            return CGPoint(
                x: loopCenterX + cos(angle) * loopRadiusX,
                y: loopCenterY + sin(angle) * loopRadiusY
            )
        }
        var samples = interpolateSegment(from: origin, to: loopPoints[0], steps: 8)
        samples.append(contentsOf: loopPoints.dropFirst())
        if let lastLoop = loopPoints.last {
            let returnWaypoints = [lastLoop] + restCenters
            for (start, end) in zip(returnWaypoints, returnWaypoints.dropFirst()) {
                samples.append(contentsOf: interpolateSegment(from: start, to: end, steps: 10).dropFirst())
            }
        }
        return samples
    }

    /// Demo key sequence for `layout`: `"cursive"` on Latin layouts containing those letters,
    /// or five distinct keys sampled across the layout's rows on non-Latin scripts.
    static func demoCharacters(for layout: LetterLayout) -> [Character] {
        let all = Set(layout.rowStrings.joined())
        if demoLetters.allSatisfy(all.contains) {
            return demoLetters
        }
        let rows = layout.rowStrings.map { $0.unicodeScalars.map(Character.init) }
        var picked: [Character] = []
        if let last = rows.last, let start = last.first {
            picked.append(start)
        }
        for row in rows {
            for char in row where !picked.contains(char) {
                picked.append(char)
                if picked.count >= 5 { return picked }
            }
        }
        return picked
    }
}
