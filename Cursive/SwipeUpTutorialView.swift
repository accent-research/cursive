import CursiveKeyboardKit
import SwiftUI

/// Animated diagram and live try-it field teaching Swype-style swipe-up capitalization (`§5.1`).
struct SwipeUpTutorialView: View {
    @Binding var settings: KeyboardSettings
    @State private var mode: SwipeUpTutorial.Mode = .word
    @State private var text = ""
    @State private var outcome: SwipeUpTutorial.Outcome?
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                tutorialBody
            }
            tryItBar
        }
        .padding()
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Swipe up to capitalize")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard UITestHook.autoFocusTryIt else { return }
            try? await Task.sleep(for: .milliseconds(100))
            isFocused = true
            try? await Task.sleep(for: .milliseconds(500))
            isFocused = true
        }
        .onChange(of: mode) { _, _ in
            text = ""
            outcome = nil
            isFocused = true
        }
    }

    private var tutorialBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !settings.swipeUpToCapitalize {
                disabledBanner
            }
            Picker("Gesture", selection: $mode) {
                ForEach(SwipeUpTutorial.Mode.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("swipeUpModePicker")

            SwipeUpGestureDiagram(layout: settings.letterLayout, mode: mode, reduceMotion: reduceMotion)
                .frame(height: settings.letterLayout.isGrid ? 186 : 148)
                .accessibilityIdentifier("swipeUpDiagram")

            VStack(alignment: .leading, spacing: 6) {
                Text(mode.instruction)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                if mode == .word || mode == .allCaps {
                    Text("The lowercase word stays in the suggestions bar if you want it back.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let outcome {
                feedbackRow(outcome)
            }
        }
    }

    private var disabledBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("Swipe up to capitalize is turned off.")
                .font(.footnote)
            Spacer()
            Button("Turn on") {
                settings.swipeUpToCapitalize = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("enableSwipeUpButton")
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func feedbackRow(_ outcome: SwipeUpTutorial.Outcome) -> some View {
        Label {
            Text(outcome.message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: outcome.isSuccess ? "checkmark.circle.fill" : "arrow.up.circle")
                .foregroundStyle(outcome.isSuccess ? .green : .orange)
        }
        .accessibilityIdentifier("swipeUpFeedback")
    }

    private var tryItBar: some View {
        HStack(spacing: 8) {
            TextField(mode.placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isFocused)
                .accessibilityIdentifier("swipeUpTryField")
                .onChange(of: text) { old, new in
                    if new.isEmpty {
                        outcome = nil
                        return
                    }
                    if let evaluated = SwipeUpTutorial.evaluate(old: old, new: new, mode: mode) {
                        outcome = evaluated
                        if evaluated.isSuccess {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    outcome = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .accessibilityLabel("Clear")
            }
        }
    }
}

/// Animated miniature keyboard + suggestions bar illustrating the swipe-up capitalization gesture.
struct SwipeUpGestureDiagram: View {
    let layout: LetterLayout
    let mode: SwipeUpTutorial.Mode
    let reduceMotion: Bool
    @State private var startedAt = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let progress = animationProgress(at: context.date)
            Canvas { canvas, size in
                drawDiagram(in: &canvas, size: size, progress: progress)
            }
        }
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: mode) { _, _ in startedAt = Date() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(diagramAccessibilityLabel)
    }

    private var diagramAccessibilityLabel: String {
        switch mode {
        case .word:
            String(localized: """
                Animated diagram showing a swipe starting on C, rising into the suggestions bar, \
                and returning across the keys to spell Cursive
                """, bundle: AppStrings.bundle)
        case .allCaps:
            String(localized: """
                Animated diagram showing a swipe starting on C, looping in the suggestions bar, \
                and returning across the keys to spell CURSIVE in all caps
                """, bundle: AppStrings.bundle)
        case .singleLetter:
            String(localized: """
                Animated diagram showing a swipe starting on C, rising into the suggestions bar, \
                and lifting to insert capital C
                """, bundle: AppStrings.bundle)
        }
    }

    private func animationProgress(at date: Date) -> Double {
        guard !reduceMotion else { return 1.0 }
        let cycle: Double = switch mode {
        case .word: 3.2
        case .allCaps: 3.8
        case .singleLetter: 2.1
        }
        let elapsed = max(0, date.timeIntervalSince(startedAt))
            .truncatingRemainder(dividingBy: cycle)
        let activeSpan = cycle * 0.72
        return min(max(elapsed / activeSpan, 0), 1)
    }

    private func drawDiagram(in canvas: inout GraphicsContext, size: CGSize, progress: Double) {
        let inset: CGFloat = 10
        let innerSize = CGSize(width: max(40, size.width - inset * 2), height: max(40, size.height - inset * 2))
        let barHeight: CGFloat = 28
        let barGap: CGFloat = 8
        let preview = SwipeUpTutorial.barPreview(mode: mode, progress: progress)

        drawBar(in: &canvas, origin: CGPoint(x: inset, y: inset), width: innerSize.width, height: barHeight,
                preview: preview)

        let tiles = SwipeUpTutorial.keyTiles(for: layout, in: innerSize, barHeight: barHeight, barGap: barGap)
        for tile in tiles {
            let shifted = CGRect(
                x: tile.frame.minX + inset, y: tile.frame.minY + inset,
                width: tile.frame.width, height: tile.frame.height
            )
            let isPathHighlight = (mode == .word || mode == .allCaps) && tile.isPathKey
            let fill: Color = tile.isOrigin
                ? .accentColor
                : isPathHighlight ? .accentColor.opacity(0.24) : Color.secondary.opacity(0.16)
            canvas.fill(RoundedRectangle(cornerRadius: 6).path(in: shifted), with: .color(fill))
            let label = Text(String(tile.character))
                .font(.caption.weight(tile.isOrigin ? .bold : .medium))
                .foregroundStyle(tile.isOrigin ? Color.white : Color.primary)
            canvas.draw(label, at: CGPoint(x: shifted.midX, y: shifted.midY))
        }

        let rawPoints = SwipeUpTutorial.sampledPath(for: layout, mode: mode, in: innerSize,
                                                    barHeight: barHeight, barGap: barGap)
        let points = rawPoints.map { CGPoint(x: $0.x + inset, y: $0.y + inset) }
        drawTrail(points, in: &canvas, progress: progress)
    }

    private func drawBar(
        in canvas: inout GraphicsContext,
        origin: CGPoint,
        width: CGFloat,
        height: CGFloat,
        preview: SwipeUpTutorial.BarPreview
    ) {
        let rect = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        let pill = RoundedRectangle(cornerRadius: 8).path(in: rect)
        canvas.fill(pill, with: .color(preview.highlighted ? .accentColor.opacity(0.2) : .secondary.opacity(0.12)))
        if preview.highlighted {
            canvas.stroke(pill, with: .color(.accentColor.opacity(0.7)), lineWidth: 1.5)
        }
        guard let center = preview.center else {
            let hint = Text("Suggestions bar").font(.caption2).foregroundStyle(.secondary)
            canvas.draw(hint, at: CGPoint(x: rect.midX, y: rect.midY))
            return
        }
        if let left = preview.left {
            canvas.draw(
                Text(left).font(.caption).foregroundStyle(.secondary),
                at: CGPoint(x: rect.minX + width * 0.22, y: rect.midY)
            )
        }
        canvas.draw(
            Text(center).font(.caption.weight(.bold)).foregroundStyle(Color.primary),
            at: CGPoint(x: rect.midX, y: rect.midY)
        )
        if let right = preview.right {
            canvas.draw(
                Text(right).font(.caption).foregroundStyle(.secondary),
                at: CGPoint(x: rect.maxX - width * 0.22, y: rect.midY)
            )
        }
    }

    private func drawTrail(_ points: [CGPoint], in canvas: inout GraphicsContext, progress: Double) {
        let (trail, finger) = SwipeUpTutorial.prefixPath(points, progress: progress)
        guard trail.count >= 2 else {
            drawFinger(at: finger, in: &canvas)
            return
        }
        var path = Path()
        path.addLines(trail)
        canvas.stroke(
            path,
            with: .color(.accentColor.opacity(0.45)),
            style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
        )
        canvas.stroke(
            path,
            with: .color(.accentColor),
            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        )
        drawFinger(at: finger, in: &canvas)
    }

    private func drawFinger(at point: CGPoint, in canvas: inout GraphicsContext) {
        let halo = CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18)
        let dot = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
        canvas.fill(Path(ellipseIn: halo), with: .color(.accentColor.opacity(0.28)))
        canvas.fill(Path(ellipseIn: dot), with: .color(.accentColor))
    }
}
