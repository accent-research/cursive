import CursiveKeyboardKit
import SwiftUI

/// Learn KASROZ and ClearFlow: what the layout is, why, how to practise, and the levels
/// (`LayoutPractice.swift`). The level list goes last, below every other row (UI rules).
struct LayoutLearningView: View {
    @Binding var settings: KeyboardSettings
    @State private var layout: LetterLayout
    @State private var records = PracticeRecords.load()
    @State private var common: [String]?

    init(settings: Binding<KeyboardSettings>) {
        _settings = settings
        let current = settings.wrappedValue.letterLayout
        _layout = State(initialValue: current.isGrid ? current : .kasroz)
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
                LayoutDiagram(layout: layout)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } footer: {
                Text("Highlighted: the two middle rows, where most of your swipes will be.")
            }

            Section("Why it's laid out this way") {
                Text(why)
                Text("Both layouts are FUTO's, designed for swiping.")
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
                Text("Changes apply the next time the keyboard opens. You can switch back in Keys.")
            }

            Section("How to practise") {
                Text("Ten minutes a day works better than one long session. Swipe slowly at first and "
                    + "watch the trail: a clean shape matters more than speed, and speed follows.")
                Text("Use the layout for real messages too, and don't switch back in between.")
                Text("Practice doesn't teach the keyboard anything and nothing you type here is kept, "
                    + "only your scores.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if common == nil {
                    ProgressView()
                }
                ForEach(levels) { level in
                    let unlocked = records.isUnlocked(layout, level.kind)
                    NavigationLink {
                        PracticeView(layout: layout, level: level, levels: levels, records: $records)
                    } label: {
                        LevelRow(level: level, record: records.record(layout, level.kind), unlocked: unlocked)
                    }
                    .disabled(!unlocked || level.items.isEmpty)
                    .accessibilityIdentifier("practiceLevel.\(level.kind.rawValue)")
                }
            } header: {
                Text("Levels")
            } footer: {
                Text("Two stars on a level open the next one.")
            }
        }
        .navigationTitle("Learn \(layout.title)")
        .task {
            guard common == nil else { return }
            common = await Task.detached { LayoutPractice.loadCommonWords() }.value
        }
    }

    private var why: String {
        switch layout {
        case .clearflow:
            "ClearFlow puts the commonest letters in the middle, with similar-looking swipes "
                + "pulled apart so the keyboard can tell them apart. Five short rows make the keys "
                + "taller, and most words are short strokes near the centre."
        default:
            "KASROZ puts the commonest letters (a s r o over e t i u) in the two middle rows. "
                + "Most words become short strokes around the centre instead of long sweeps along a "
                + "wide row, and five short rows make the keys taller and easier to hit."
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
    let layout: LetterLayout

    var body: some View {
        let rows = layout.rowStrings
        VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 6) {
                    ForEach(Array(row), id: \.self) { letter in
                        Text(String(letter))
                            .font(.title3.weight(.semibold))
                            .frame(width: 40, height: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(index == 1 || index == 2 ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12))
                            )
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
                    Text("Best: \(Int((record.bestAccuracy * 100).rounded())) % right, "
                        + "\(Int(record.bestWordsPerMinute.rounded())) words a minute")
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

/// One round: swipe each word (or sentence) shown into the field. A swiped word is checked as it
/// lands; a tapped one when it matches or with the space bar. The field turns correction off,
/// so the keyboard neither corrects nor learns here.
struct PracticeView: View {
    let layout: LetterLayout
    let levels: [PracticeLevel]
    @Binding var records: PracticeRecords
    @State private var session: PracticeSession
    @State private var text = ""
    @State private var last: (typed: String, right: Bool)?
    @State private var improved = false
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(layout: LetterLayout, level: PracticeLevel, levels: [PracticeLevel], records: Binding<PracticeRecords>) {
        self.layout = layout
        self.levels = levels
        _records = records
        _session = State(initialValue: PracticeSession(level: level))
    }

    private var isSentences: Bool {
        session.level.kind == .sentences
    }

    var body: some View {
        VStack(spacing: 20) {
            if session.isFinished {
                results
            } else {
                round
            }
        }
        .padding()
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle(session.level.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Focus set while the page slides in is ignored; again once it's there.
            isFocused = true
            try? await Task.sleep(for: .milliseconds(500))
            isFocused = true
        }
    }

    private var round: some View {
        VStack(spacing: 16) {
            ProgressView(value: Double(session.results.count), total: Double(session.items.count))
            HStack {
                Text("\(session.results.count + 1) of \(session.items.count)")
                Spacer()
                if session.streak >= 3 {
                    Label("\(session.streak)", systemImage: "flame.fill").foregroundStyle(.orange)
                }
                Text("\(session.correct) right")
            }
            .font(.subheadline)
            .monospacedDigit()
            Text(session.target ?? "")
                .font(isSentences ? .title2.weight(.semibold) : .system(size: 44, weight: .bold))
                .multilineTextAlignment(.center)
                .frame(minHeight: 80)
                .accessibilityIdentifier("practiceTarget")
            TextField(isSentences ? "Swipe the sentence here" : "Swipe it here", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isFocused)
                .onSubmit { submit(text) }
                .onChange(of: text) { old, new in check(old: old, new: new) }
                .accessibilityIdentifier("practiceField")
            if let last {
                Label(last.right ? "Right" : "That was “\(last.typed)”",
                      systemImage: last.right ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(last.right ? .green : .red)
            }
            Button("Skip") { submit("") }
                .font(.footnote)
        }
    }

    private var results: some View {
        VStack(spacing: 16) {
            StarsView(stars: session.stars)
                .font(.largeTitle)
            if improved {
                Text("New best!").font(.headline).foregroundStyle(.orange)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Right"); Text("\(session.correct) of \(session.items.count)") }
                GridRow { Text("Speed"); Text("\(Int(session.wordsPerMinute().rounded())) words a minute") }
                GridRow { Text("Longest streak"); Text("\(session.bestStreak)") }
            }
            .monospacedDigit()
            if session.stars < PracticeRecords.starsToUnlock {
                Text("Two stars (90 % right) open the next level.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button("Again") { restart(session.level) }
                    .buttonStyle(.bordered)
                if let next = nextLevel, records.isUnlocked(layout, next.kind) {
                    Button("Next level") { restart(next) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Button("Done") { dismiss() }
        }
    }

    private var nextLevel: PracticeLevel? {
        guard let index = levels.firstIndex(where: { $0.kind == session.level.kind }), index + 1 < levels.count
        else { return nil }
        return levels[index + 1]
    }

    /// A full match, a space, or a word that lands at once (a swipe, a picked suggestion) and
    /// isn't the start of the target ends the try; letters tapped one by one wait.
    private func check(old: String, new: String) {
        guard let target = session.target, !new.isEmpty else { return }
        let typed = LayoutPractice.normalised(new)
        if typed == LayoutPractice.normalised(target) {
            submit(new)
        } else if isSentences {
            if typed.split(separator: " ").count > target.split(separator: " ").count {
                submit(new)
            }
        } else if new.last?.isWhitespace == true
            || (new.count - old.count >= 2 && !LayoutPractice.normalised(target).hasPrefix(typed))
        {
            // A word that landed at once and can't become the target (a start of it may still
            // be arriving).
            submit(new)
        }
    }

    private func submit(_ typed: String) {
        guard !session.isFinished else { return }
        let right = session.submit(typed)
        last = (LayoutPractice.normalised(typed), right)
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(right ? .success : .error)
        if session.isFinished {
            isFocused = false
            improved = records.note(session, layout: layout)
            records.save()
        }
    }

    private func restart(_ level: PracticeLevel) {
        session = PracticeSession(level: level)
        last = nil
        improved = false
        text = ""
        isFocused = true
    }
}
