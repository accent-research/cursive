import CursiveKeyboardKit
import SwiftUI

/// Practice swiping on QWERTY, KASROZ or ClearFlow: what the layout is, why, how to practice, and the levels
/// (`LayoutPractice.swift`). The level list goes last, below every other row (UI rules).
struct LayoutLearningView: View {
    @Binding var settings: KeyboardSettings
    @State private var layout: LetterLayout
    @State private var records = PracticeRecords.load()
    @State private var common: [String]?
    /// The user's own layout while practice borrows the keyboard.
    @State private var lending = KeyboardLending()

    init(settings: Binding<KeyboardSettings>) {
        _settings = settings
        let current = settings.wrappedValue.letterLayout
        _layout = State(initialValue: LayoutPractice.layouts.contains(current) ? current : .qwerty)
    }

    private var levels: [PracticeLevel] {
        common.map { LayoutPractice.levels(for: layout, common: $0) } ?? []
    }

    var body: some View {
        Form {
            Section {
                Picker("Layout", selection: $layout) {
                    ForEach(LayoutPractice.layouts, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("practiceLayoutPicker")
            }

            Section {
                // QWERTY's ten-key row needs smaller keys to fit (2026-11-25: it was cut off).
                LayoutDiagram(layout: layout, keySize: layout.isGrid ? 40 : 31)
                    .listRowInsets(EdgeInsets(top: 12, leading: 8, bottom: 12, trailing: 8))
            } header: {
                Text("The layout")
            } footer: {
                Text("Highlighted: the ten letters used most in English, where most of your swipes will be.")
            }

            Section {
                if common == nil {
                    ProgressView()
                }
                ForEach(levels) { level in
                    let unlocked = records.isUnlocked(layout, level.kind)
                    NavigationLink {
                        PracticeView(
                            layout: layout, level: level, levels: levels, records: $records, settings: $settings,
                            lending: lending
                        )
                    } label: {
                        LevelRow(level: level, record: records.record(layout, level.kind), unlocked: unlocked)
                    }
                    .disabled(!unlocked || level.items.isEmpty)
                    .accessibilityIdentifier("practiceLevel.\(level.kind.rawValue)")
                }
            } header: {
                Text("Levels")
            } footer: {
                Text("""
                    Every word is timed. Easy (8 s a word), Medium (3.5 s) and Hard (2.5 s) each earn a star \
                    with 90 % right; a star opens the next difficulty and the next level. The \
                    keyboard switches to \(layout.title) while you practice and back when you leave.
                    """)
            }

            if records.hasAny {
                Section {
                    BestsTable(records: records, layouts: LayoutPractice.layouts)
                } header: {
                    Text("Your bests")
                } footer: {
                    Text("Best % right and words a minute per level and layout, for comparing your swiping.")
                }
            }

            Section {
                ForEach(LayoutPractice.benefits(of: layout), id: \.self) { Text($0) }
            } header: {
                Text("Why use it")
            } footer: {
                Text(LayoutPractice.travelNote(of: layout))
            }

            Section {
                Text(LayoutPractice.realSwipes(of: layout))
            } header: {
                Text("On real swipes")
            } footer: {
                if layout == .qwerty {
                    Text("Your own swiping will differ from FUTO's volunteers'.")
                } else {
                    Text("""
                        The swipes come from different volunteers and words for each layout, so this \
                        compares loosely. Cursive's swipe reader never trained on KASROZ or ClearFlow.
                        """)
                }
            }

            Section("How it was made") {
                Text(LayoutPractice.origin(of: layout))
                Text(LayoutPractice.credit(of: layout))
                    .foregroundStyle(.secondary)
            }

            Section("How to practice") {
                Text("""
                    Ten minutes a day works better than one long session. Swipe slowly at first and \
                    watch the trail: a clean shape matters more than speed, and speed follows.
                    """)
                Text("Use the layout for real messages too, and don't switch back in between.")
                NavigationLink {
                    SwipeUpTutorialView(settings: $settings)
                } label: {
                    Label("Swipe up to capitalize", systemImage: "arrow.up.to.line")
                }
                .accessibilityIdentifier("practiceSwipeUpTutorialLink")
                Text("""
                    Practice doesn't teach the keyboard anything and nothing you type here is kept, \
                    only your scores.
                    """)
                    .foregroundStyle(.secondary)
            }

            Section {
                if settings.letterLayout == layout {
                    Label("Your keyboard uses \(layout.title).", systemImage: "checkmark.circle")
                } else {
                    Button("Use \(layout.title) on the keyboard") {
                        settings.letterLayout = layout
                    }
                    .accessibilityIdentifier("useLayoutButton")
                }
            } footer: {
                Text("""
                    To keep it outside practice. Changes apply the next time the keyboard opens; you can \
                    switch back in Keys.
                    """)
            }
        }
        .navigationTitle("Practice \(layout.title)")
        .task {
            guard common == nil else { return }
            common = await Task.detached { LayoutPractice.loadCommonWords() }.value
        }
    }
}

extension LayoutPractice {
    /// The bundled dictionary's commonest words, without the offensive-word list. Empty if the
    /// keyboard's files aren't in the bundle.
    nonisolated static func loadCommonWords() -> [String] {
        guard let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"),
              let lexicon = Lexicon(contentsOf: appex.appending(path: "en-US.lexicon"))
        else { return [] }
        let offensive = OffensiveWordList(contentsOf: appex.appending(path: "OffensiveWords.tsv"))
        return commonWords(from: lexicon, excluding: Set(offensive.map { Array($0.kinds.keys) } ?? []), limit: 3000)
    }
}

/// The layout's five rows, as on the keyboard, with the middle two highlighted.
struct LayoutDiagram: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    let layout: LetterLayout
    var highlighted: Set<Character> = LayoutPractice.busiestLetters
    /// Shown stronger: where the word starts.
    var start: Character?
    var keySize: CGFloat = 40

    var body: some View {
        let rows = layout.rowStrings
        let spacing = keySize * 0.15
        VStack(spacing: spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: spacing) {
                    ForEach(Array(row), id: \.self) { letter in
                        let radius = keySize * 0.2
                        Text(String(letter))
                            .font(keySize >= 36 ? .title3.weight(.semibold) : .callout.weight(.semibold))
                            .foregroundStyle(letter == start ? Color.white : Color.primary)
                            .frame(width: keySize, height: keySize * 1.1)
                            .background(
                                RoundedRectangle(cornerRadius: radius)
                                    .fill(letter == start ? Color.accentColor
                                        : highlighted.contains(letter) ? Color.accentColor.opacity(0.3)
                                        : Color.secondary.opacity(0.12))
                            )
                            .overlay {
                                if letter == start {
                                    RoundedRectangle(cornerRadius: radius)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                } else if highlighted.contains(letter), differentiateWithoutColor {
                                    RoundedRectangle(cornerRadius: radius)
                                        .strokeBorder(
                                            Color.accentColor,
                                            style: StrokeStyle(lineWidth: 1.75, dash: [5, 3])
                                        )
                                }
                            }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(layout.title) rows: " + rows.joined(separator: ", "))
    }
}

struct StarsView: View {
    let stars: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0 ..< 3, id: \.self) { index in
                Image(systemName: index < stars ? "star.fill" : "star")
                    .foregroundStyle(index < stars ? .yellow : .secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stars) of 3 stars")
    }
}

private struct LevelRow: View {
    let level: PracticeLevel
    let record: PracticeRecords.Record
    let unlocked: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(level.title)
                Text(level.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if record.bestWordsPerMinute > 0 {
                    let accuracy = Int((record.bestAccuracy * 100).rounded())
                    let speed = Int(record.bestWordsPerMinute.rounded())
                    Text("Best: \(accuracy) % right, \(speed) words a minute")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if unlocked {
                StarsView(stars: record.stars)
            } else {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
            }
        }
    }
}

/// Each prompted word of a round: how long it took, and right, wrong (with what came out) or out of
/// time (user, 2026-11-25). Shown on the results only; nothing of it is kept.
struct RoundTable: View {
    let entries: [PracticeSession.Entry]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Word")
                Text("Time")
                Text("Result")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                GridRow {
                    Text(entry.word)
                    Text(entry.seconds.formatted(.number.precision(.fractionLength(1))) + " s")
                        .monospacedDigit()
                        .gridColumnAlignment(.trailing)
                    result(entry)
                }
            }
        }
        .padding(.top, 8)
        .accessibilityIdentifier("practiceRoundTable")
    }

    @ViewBuilder private func result(_ entry: PracticeSession.Entry) -> some View {
        if entry.isRight {
            Label("Right", systemImage: "checkmark").foregroundStyle(.green)
        } else if entry.timedOut {
            // With the word that landed late, if one did (user, 2026-11-25).
            Label(entry.typed.isEmpty ? "Out of time" : "Out of time: “\(entry.typed)”", systemImage: "clock")
                .foregroundStyle(.orange)
        } else {
            Label("“\(entry.typed)”", systemImage: "xmark").foregroundStyle(.red)
        }
    }
}

/// Each level's best accuracy and speed on each layout, side by side (user, 2026-11-25: "a personal
/// benchmark for swipe performance compared to other layouts").
struct BestsTable: View {
    let records: PracticeRecords
    let layouts: [LetterLayout]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Level")
                ForEach(layouts, id: \.self) { Text($0.title).gridColumnAlignment(.trailing) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            ForEach(PracticeLevel.Kind.allCases, id: \.self) { kind in
                GridRow {
                    Text(PracticeLevel(kind: kind, items: []).title)
                        .font(.footnote)
                    ForEach(layouts, id: \.self) { layout in
                        let record = records.record(layout, kind)
                        Text(record.bestWordsPerMinute > 0
                            ? "\(Int((record.bestAccuracy * 100).rounded())) % · "
                                + "\(Int(record.bestWordsPerMinute.rounded()))"
                            : "–")
                            .font(.footnote)
                            .monospacedDigit()
                    }
                }
            }
        }
        .accessibilityIdentifier("practiceBests")
    }
}
