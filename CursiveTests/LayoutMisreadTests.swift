@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// How likely each layout is to have a swipe misread (user, 2026-11-25: "develop a metric for
/// likelihood of misinterpreted swipes"). Two measures, on the keyboard's own key positions (in
/// points, so a thumb's error is the same size on every layout), over the dictionary's commonest
/// words weighted by how common they are (the noisy channel's frequency scale).
/// **Look-alikes**: each word's ideal swipe (through key centres, resampled to 24 points) and
///   the nearest other word's; the share of use whose nearest look-alike is closer on average
///   than `lookAlikeDistance`. Words that differ only in doubled letters or apostrophes have the
///   same path on every layout and are left out.
/// Synthetic swipes were tried and dropped (2026-11-25: straight lines mislead on a grid; the user:
/// "it wouldn't yield useful metrics"); misreads come from real swipe sets. Opt-in
/// (`CURSIVE_LAYOUT_METRICS`, seconds); prints `METRIC` lines.
@MainActor
struct LayoutMisreadTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["CURSIVE_LAYOUT_METRICS"] != nil
    static let layouts: [LetterLayout] = [.qwerty, .kasroz, .clearflow]
    /// About a third of a QWERTY key on the 430-point phone.
    static let lookAlikeDistance: CGFloat = 13

    struct Word {
        var spelling: String
        var weight: Double
    }

    func words(_ count: Int) throws -> [Word] {
        let appex = try #require(TestModels.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let perNat = Double(Autocorrection.ChannelModel.standard.pointsPerNat)
        return LayoutPractice.commonWords(from: lexicon, excluding: [], limit: 50000)
            .filter { $0.count >= 2 }.prefix(count).compactMap { word in
                let frequency = lexicon.lookup(word).filter { $0.spelling == word }.map(\.frequency).max() ?? 0
                return Word(spelling: word, weight: exp((Double(frequency) - 255) / perNat))
            }
    }

    func keys(_ layout: LetterLayout) -> (KeyboardView, [Character: CGPoint]) {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = layout
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        // Keys come normalised to the key area (`SwipeKey`); distances are measured in points.
        let size = view.bounds.size
        var centres: [Character: CGPoint] = [:]
        for key in view.swipeKeys() where key.label.count == 1 {
            centres[Character(key.label.lowercased())] = CGPoint(
                x: key.center.x * size.width, y: key.center.y * size.height
            )
        }
        return (view, centres)
    }

    static func resampled(_ points: [CGPoint], count: Int = 24) -> [CGPoint] {
        guard points.count > 1 else { return Array(repeating: points.first ?? .zero, count: count) }
        var lengths = [CGFloat(0)]
        for (a, b) in zip(points, points.dropFirst()) {
            lengths.append((lengths.last ?? 0) + hypot(b.x - a.x, b.y - a.y))
        }
        let total = lengths.last ?? 0
        guard total > 0 else { return Array(repeating: points[0], count: count) }
        var out: [CGPoint] = []
        var segment = 0
        for index in 0 ..< count {
            let target = total * CGFloat(index) / CGFloat(count - 1)
            while segment < points.count - 2, lengths[segment + 1] < target {
                segment += 1
            }
            let span = lengths[segment + 1] - lengths[segment]
            let t = span > 0 ? (target - lengths[segment]) / span : 0
            let a = points[segment], b = points[segment + 1]
            out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return out
    }

    @Test(.enabled(if: enabled)) func lookAlikes() throws {
        let words = try words(Int(ProcessInfo.processInfo.environment["CURSIVE_LAYOUT_WORDS"] ?? "") ?? 3000)
        let total = words.reduce(0) { $0 + $1.weight }
        for layout in Self.layouts {
            let (_, centres) = keys(layout)
            let paths = words.map { word in Self.resampled(word.spelling.compactMap { centres[$0] }) }
            var confusable = 0.0
            var nearestSum = 0.0
            var examples: [(Double, String)] = []
            for (index, word) in words.enumerated() {
                var nearest = CGFloat.infinity
                var nearestWord = ""
                let path = paths[index]
                for (other, otherPath) in paths.enumerated() where other != index {
                    // Cheap filter first: the ends must be near.
                    guard hypot(path[0].x - otherPath[0].x, path[0].y - otherPath[0].y) < 3 * Self.lookAlikeDistance,
                          hypot(path[23].x - otherPath[23].x, path[23].y - otherPath[23].y)
                              < 3 * Self.lookAlikeDistance,
                          !LayoutPractice.sameShape(word.spelling, words[other].spelling)
                    else { continue }
                    var sum: CGFloat = 0
                    for point in 0 ..< 24 {
                        sum += hypot(path[point].x - otherPath[point].x, path[point].y - otherPath[point].y)
                    }
                    if sum / 24 < nearest {
                        nearest = sum / 24
                        nearestWord = words[other].spelling
                    }
                }
                nearestSum += word.weight * Double(min(nearest, 100))
                if nearest < Self.lookAlikeDistance {
                    confusable += word.weight
                    examples.append((word.weight, "\(word.spelling)~\(nearestWord)"))
                }
            }
            let top = examples.sorted { $0.0 > $1.0 }.prefix(8).map(\.1).joined(separator: " ")
            print("METRIC lookalikes \(layout.rawValue): \(String(format: "%.1f", 100 * confusable / total)) % of use "
                + "has a look-alike within \(Int(Self.lookAlikeDistance)) pt; mean nearest "
                + "\(String(format: "%.1f", nearestSum / total)) pt; e.g. \(top)")
        }
    }
}
