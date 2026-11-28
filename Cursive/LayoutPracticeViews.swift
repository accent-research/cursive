import CursiveKeyboardKit
import SwiftUI

/// Practise swiping on QWERTY, KASROZ or ClearFlow: what the layout is, why, how to practise, and the levels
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
                Text("Every word is timed. Easy (8 s a word), Medium (3.5 s) and Hard (2.5 s) each earn a star "
                    + "with 90 % right; a star opens the next difficulty and the next level. The "
                    + "keyboard switches to \(layout.title) while you practise and back when you leave.")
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
                Text(layout == .qwerty
                    ? "Your own swiping will differ from FUTO's volunteers'."
                    : "The swipes come from different volunteers and words for each layout, so this "
                        + "compares loosely. Cursive's swipe reader never trained on KASROZ or ClearFlow.")
            }

            Section("How it was made") {
                Text(LayoutPractice.origin(of: layout))
                Text(LayoutPractice.credit(of: layout))
                    .foregroundStyle(.secondary)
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
                if settings.letterLayout == layout {
                    Label("Your keyboard uses \(layout.title).", systemImage: "checkmark.circle")
                } else {
                    Button("Use \(layout.title) on the keyboard") {
                        settings.letterLayout = layout
                    }
                    .accessibilityIdentifier("useLayoutButton")
                }
            } footer: {
                Text("To keep it outside practice. Changes apply the next time the keyboard opens; you can "
                    + "switch back in Keys.")
            }
        }
        .navigationTitle("Practise \(layout.title)")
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
                        Text(String(letter))
                            .font(keySize >= 36 ? .title3.weight(.semibold) : .callout.weight(.semibold))
                            .foregroundStyle(letter == start ? Color.white : Color.primary)
                            .frame(width: keySize, height: keySize * 1.1)
                            .background(
                                RoundedRectangle(cornerRadius: keySize * 0.2)
                                    .fill(letter == start ? Color.accentColor
                                        : highlighted.contains(letter) ? Color.accentColor.opacity(0.3)
                                        : Color.secondary.opacity(0.12))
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

/// The last word's result, shown under the field.
struct LastWord {
    let typed: String
    let right: Bool
    let timedOut: Bool
}

/// One round: swipe each word (or sentence) shown into the field before its bar runs out. A
/// swiped word is checked as it lands; a tapped one when it matches or with the space bar. The
/// field turns correction off, so the keyboard neither corrects nor learns here.
struct PracticeView: View {
    let layout: LetterLayout
    let levels: [PracticeLevel]
    @Binding var records: PracticeRecords
    @Binding var settings: KeyboardSettings
    /// The user's own layout while practice borrows the keyboard (nil when it isn't).
    let lending: KeyboardLending
    @State private var isShown = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var level: PracticeLevel
    /// The chosen difficulty (an index into `PracticeSession.limits`).
    @State private var difficulty = 0
    @State private var session: PracticeSession?
    /// Changes with every round, so the timer task restarts.
    @State private var round = UUID()
    @State private var text = ""
    @State private var last: LastWord?
    @State private var change = PracticeRecords.Change.nothing
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        layout: LetterLayout, level: PracticeLevel, levels: [PracticeLevel], records: Binding<PracticeRecords>,
        settings: Binding<KeyboardSettings>, lending: KeyboardLending
    ) {
        self.lending = lending
        self.layout = layout
        self.levels = levels
        _records = records
        _settings = settings
        _level = State(initialValue: level)
    }

    private var isSentences: Bool {
        level.kind == .sentences
    }

    /// The star this level's next round plays for.
    private var stars: Int {
        records.record(layout, level.kind).stars
    }

    var body: some View {
        VStack(spacing: 20) {
            if let session, session.isFinished {
                results(session)
            } else if let session {
                playing(session)
            } else {
                ready
            }
            // Always there, so the keyboard stays up between rounds.
            TextField(isSentences ? "Swipe the sentence here" : "Swipe it here", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isFocused)
                .onSubmit { if session != nil { submit(text) } }
                .onChange(of: text) { old, new in check(old: old, new: new) }
                .accessibilityIdentifier("practiceField")
                .opacity(session.map { $0.isFinished } ?? true ? 0 : 1)
        }
        .padding()
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle(level.title)
        .navigationBarTitleDisplayMode(.inline)
        // The keyboard plays the layout being practised, and goes back to the user's own when
        // practice is left or the app goes to the background (user, 2026-11-25). Saved before
        // the field takes focus, since the keyboard reads its settings as it opens.
        .onAppear {
            isShown = true
            lending.borrow(&settings, for: layout)
        }
        // The keyboard tints the word's keys: Easy its keys and where it starts, Medium its keys,
        // Hard none (user, 2026-11-25; `PracticeHint`).
        .task(id: hintSignature) {
            // Rewritten every 30 s while the same word is up, so it never goes stale mid-round.
            while !Task.isCancelled {
                publishHint()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onDisappear {
            // SwiftUI can report a pushed page gone while it redraws it (it then reports it back
            // at once): the keyboard goes back only if the page is still gone a moment later.
            isShown = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                if !isShown {
                    lending.giveBack(&settings)
                    PracticeHint.write(nil)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                lending.borrow(&settings, for: layout)
            } else if phase == .background {
                lending.giveBack(&settings)
                PracticeHint.write(nil)
            }
        }
        .task {
            // Focus set while the page slides in is ignored; again once it's there.
            try? await Task.sleep(for: .milliseconds(100))
            isFocused = true
            try? await Task.sleep(for: .milliseconds(500))
            isFocused = true
        }
        .task(id: "\(round)-\(session?.results.count ?? -1)-\(session?.isWaitingAfterTimeout == true)") {
            // The current item's clock (none while a missed word waits for its late swipe).
            guard let session, !session.isFinished, !session.isWaitingAfterTimeout else { return }
            try? await Task.sleep(for: .seconds(session.timeLeft()))
            guard !Task.isCancelled else { return }
            timeOut()
        }
    }

    private var ready: some View {
        let open = records.difficulties(layout, level.kind)
        return VStack(spacing: 16) {
            StarsView(stars: stars).font(.title2)
            Picker("Difficulty", selection: $difficulty) {
                ForEach(Array(open), id: \.self) { tier in
                    // Segments don't wrap: the name only, the time in the note below (2026-11-25).
                    Text(PracticeSession.difficultyNames[tier]).tag(tier)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("practiceDifficulty")
            Text(difficultyNote(open: open))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("The clock runs from when a word shows until it lands, so swipe as soon as you can.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Start") { start(level) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("practiceStart")
        }
        .onAppear { difficulty = min(max(difficulty, open.lowerBound), open.upperBound) }
    }

    private func difficultyNote(open: ClosedRange<Int>) -> String {
        let name = PracticeSession.difficultyNames[difficulty]
        let earned = difficulty < stars
        var note = "\(name): \(Self.seconds(PracticeSession.limits[difficulty])) a word. "
        note += earned ? "Its star is earned. " : "90 % right earns a star. "
        if open.upperBound < PracticeSession.limits.count - 1 {
            note += "A star at \(PracticeSession.difficultyNames[open.upperBound]) opens "
                + "\(PracticeSession.difficultyNames[open.upperBound + 1])."
        }
        return note
    }

    private func playing(_ session: PracticeSession) -> some View {
        VStack(spacing: 16) {
            HStack {
                Text("\(session.results.count + (session.isWaitingAfterTimeout ? 0 : 1)) of \(session.items.count)")
                Spacer()
                if session.streak >= 3 {
                    Label("\(session.streak)", systemImage: "flame.fill").foregroundStyle(.orange)
                }
                Text("\(session.correct) right")
            }
            .font(.subheadline)
            .monospacedDigit()
            TimelineView(.animation) { context in
                let left = session.timeLeft(now: context.date)
                ProgressView(value: left, total: session.timeLimit)
                    .tint(left < 1 ? .red : .accentColor)
                    .animation(nil, value: left)
            }
            Text(session.shown ?? "")
                .font(isSentences ? .title3.weight(.semibold) : .system(size: 40, weight: .bold))
                .multilineTextAlignment(.center)
                .frame(minHeight: isSentences ? 50 : 60)
                .accessibilityIdentifier("practiceTarget")

            if let last {
                Label(
                    last.timedOut
                        ? (session.isWaitingAfterTimeout ? "Out of time. Swipe any word to go on" : "Out of time")
                        : last.right ? "Right" : "That was “\(last.typed)”",
                    systemImage: last.right ? "checkmark.circle.fill"
                        : last.timedOut ? "clock.badge.xmark" : "xmark.circle.fill"
                )
                .foregroundStyle(last.right ? .green : .red)
            }
        }
    }

    private func results(_ session: PracticeSession) -> some View {
        ScrollView {
        VStack(spacing: 16) {
            StarsView(stars: max(stars, session.stars))
                .font(.largeTitle)
            switch change {
            case .newStar:
                Text("New star!").font(.headline).foregroundStyle(.orange)
                if session.tier + 1 < PracticeSession.limits.count {
                    Text("\(PracticeSession.difficultyNames[session.tier + 1]) is open.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            case .newBest: Text("New personal best").font(.headline).foregroundStyle(.secondary)
            case .nothing: EmptyView()
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Right"); Text("\(session.correct) of \(session.items.count)") }
                GridRow { Text("Out of time"); Text("\(session.timeouts)") }
                GridRow {
                    Text("Difficulty")
                    Text("\(PracticeSession.difficultyNames[session.tier]), "
                        + "\(Self.seconds(PracticeSession.limits[session.tier])) a word")
                }
                GridRow { Text("Speed"); Text("\(Int(session.wordsPerMinute().rounded())) words a minute") }
                GridRow { Text("Longest streak"); Text("\(session.bestStreak)") }
            }
            .monospacedDigit()
            if session.stars == 0 {
                Text("90 % right in time earns the star.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button("Again") {
                    // Back to the start screen, to pick the difficulty.
                    self.session = nil
                    last = nil
                    change = .nothing
                }
                    .buttonStyle(.bordered)
                if records.offersNextDifficulty(after: session, layout: layout) {
                    Button(PracticeSession.difficultyNames[session.tier + 1]) {
                        difficulty = session.tier + 1
                        start(level)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("practiceNextDifficulty")
                }
                if let next = nextLevel, records.offersNextLevel(after: session, layout: layout) {
                    Button("Next level") { start(next) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Button("Done") { dismiss() }
            // The round's words, last (a long list goes at the bottom).
            RoundTable(entries: session.entries)
        }
        }
        .scrollDismissesKeyboard(.never)
    }

    static func seconds(_ value: TimeInterval) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 1))) + " s"
    }

    private var nextLevel: PracticeLevel? {
        guard let index = levels.firstIndex(where: { $0.kind == level.kind }), index + 1 < levels.count
        else { return nil }
        return levels[index + 1]
    }

    /// A full match, a space, or a word that lands at once (a swipe, a picked suggestion) and
    /// isn't the start of the target ends the try; letters tapped one by one wait.
    private func check(old: String, new: String) {
        guard let session, let target = session.target, !new.isEmpty else { return }
        if LayoutPractice.isTappedLetter(old: old, new: new) {
            text = old // swiping only
            return
        }
        if session.isWaitingAfterTimeout {
            // A late word (or a space) only moves on; letters tapped one by one wait for more.
            if new.last?.isWhitespace == true || new.count - old.count >= 2
                || LayoutPractice.normalised(new) == LayoutPractice.normalised(session.shown ?? "") {
                moveOn(new)
            }
            return
        }
        let typed = LayoutPractice.normalised(new)
        if LayoutPractice.sameShape(new, target) {
            // Right, doubled letters aside ("of" for "off": the same swipe).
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
        guard var current = session, !current.isFinished else { return }
        let right = current.submit(typed)
        session = current
        last = LastWord(typed: LayoutPractice.normalised(typed), right: right, timedOut: false)
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(right ? .success : .error)
        finishIfDone()
    }

    /// The late word after a timeout landed: on to the next word, unjudged.
    private func moveOn(_ typed: String) {
        guard var current = session else { return }
        current.submit(typed)
        session = current
        last = nil
        text = ""
    }

    private func timeOut() {
        guard var current = session, !current.isFinished else { return }
        current.timeOut()
        session = current
        last = LastWord(typed: "", right: false, timedOut: true)
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        finishIfDone()
    }

    private func finishIfDone() {
        guard let session, session.isFinished else { return }
        // The keyboard goes down for the results (user, 2026-11-25); a new round brings it back.
        isFocused = false
        change = records.note(session, layout: layout)
        records.save()
    }

    /// What the keyboard's hint depends on: changes only when a word lands or the round changes.
    private var hintSignature: String {
        guard let session, !session.isFinished, let shown = session.shown else { return "" }
        return "\(round)|\(session.tier)|\(LayoutPractice.nextWord(of: shown, after: text))"
    }

    private func publishHint() {
        guard let session, !session.isFinished, let shown = session.shown else {
            PracticeHint.write(nil)
            return
        }
        let hint = LayoutPractice.hint(for: LayoutPractice.nextWord(of: shown, after: text), difficulty: session.tier)
        PracticeHint.write(hint.keys.isEmpty ? nil : PracticeHint(
            keys: String(hint.keys.sorted()), start: hint.start.map(String.init)
        ))
    }

    private func start(_ level: PracticeLevel) {
        // The keyboard reads its layout as it opens: if it had to change, reopen it so the first
        // word already has it.
        if lending.borrow(&settings, for: layout) {
            isFocused = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                isFocused = true
            }
        } else {
            isFocused = true
        }
        self.level = level
        difficulty = min(difficulty, records.difficulties(layout, level.kind).upperBound)
        session = PracticeSession(level: level, stars: difficulty)
        round = UUID()
        last = nil
        change = .nothing
        text = ""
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
