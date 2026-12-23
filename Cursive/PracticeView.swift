import CursiveKeyboardKit
import SwiftUI

// Moved out of `LayoutPracticeViews.swift` for SwiftLint's size limits (2026-11-28).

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
    @State var isShown = false
    @Environment(\.scenePhase) private var scenePhase
    @State var level: PracticeLevel
    /// The chosen difficulty (an index into `PracticeSession.limits`).
    @State var difficulty = 0
    @State var session: PracticeSession?
    /// Changes with every round, so the timer task restarts.
    @State var round = UUID()
    @State var text = ""
    @State var last: LastWord?
    @State var change = PracticeRecords.Change.nothing
    @FocusState var isFocused: Bool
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

    var isSentences: Bool {
        level.kind == .sentences
    }

    /// The star this level's next round plays for.
    var stars: Int {
        records.record(layout, level.kind).stars
    }

    var body: some View {
        VStack(spacing: 20) {
            if let session, session.isFinished {
                results(session)
            } else if let session {
                ScrollView {
                    playing(session)
                }
            } else {
                ScrollView {
                    ready
                }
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
}

extension PracticeView {
    private var ready: some View {
        let open = records.difficulties(layout, level.kind)
        return VStack(spacing: 16) {
            StarsView(stars: stars).font(.title2)
            Picker("Difficulty", selection: $difficulty) {
                ForEach(Array(open), id: \.self) { tier in
                    // Segments don't wrap: the name only, the time in the note below (2026-11-25).
                    Text(PracticeSession.difficultyTitle(tier)).tag(tier)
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
        let name = PracticeSession.difficultyTitle(difficulty)
        let seconds = Self.seconds(PracticeSession.limits[difficulty])
        let earned = difficulty < stars
        var note = String(localized: "\(name): \(seconds) a word.", bundle: AppStrings.bundle)
        note += " " + (earned
            ? String(localized: "Its star is earned.", bundle: AppStrings.bundle)
            : String(localized: "90 % right earns a star.", bundle: AppStrings.bundle))
        if open.upperBound < PracticeSession.limits.count - 1 {
            let current = PracticeSession.difficultyTitle(open.upperBound)
            let next = PracticeSession.difficultyTitle(open.upperBound + 1)
            note += " " + String(localized: "A star at \(current) opens \(next).", bundle: AppStrings.bundle)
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
                .font(isSentences ? .title3.weight(.semibold) : .largeTitle.bold())
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(.center)
                .frame(minHeight: isSentences ? 50 : 60)
                .accessibilityIdentifier("practiceTarget")

            if let last {
                Label(
                    last.timedOut
                        ? (session.isWaitingAfterTimeout
                            ? String(localized: "Out of time. Swipe any word to go on", bundle: AppStrings.bundle)
                            : String(localized: "Out of time", bundle: AppStrings.bundle))
                        : last.right
                            ? String(localized: "Right", bundle: AppStrings.bundle)
                            : String(localized: "That was “\(last.typed)”", bundle: AppStrings.bundle),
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
                    Text("\(PracticeSession.difficultyTitle(session.tier + 1)) is open.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            case .newBest: Text("New personal best").font(.headline).foregroundStyle(.secondary)
            case .nothing: EmptyView()
            }
            summary(session)
            if session.stars == 0 {
                Text("90 % right in time earns the star.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            buttons(session)
            Button("Done") { dismiss() }
            // The round's words, last (a long list goes at the bottom).
            RoundTable(entries: session.entries)
        }
        }
        .scrollDismissesKeyboard(.never)
    }

    private func summary(_ session: PracticeSession) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow { Text("Right"); Text("\(session.correct) of \(session.items.count)") }
            GridRow { Text("Out of time"); Text("\(session.timeouts)") }
            GridRow {
                Text("Difficulty")
                let name = PracticeSession.difficultyTitle(session.tier)
                let seconds = Self.seconds(PracticeSession.limits[session.tier])
                Text("\(name), \(seconds) a word")
            }
            GridRow { Text("Speed"); Text("\(Int(session.wordsPerMinute().rounded())) words a minute") }
            GridRow { Text("Longest streak"); Text("\(session.bestStreak)") }
        }
        .monospacedDigit()
    }

    private func buttons(_ session: PracticeSession) -> some View {
        HStack {
            Button("Again") {
                // Back to the start screen, to pick the difficulty.
                self.session = nil
                last = nil
                change = .nothing
            }
                .buttonStyle(.bordered)
            if records.offersNextDifficulty(after: session, layout: layout) {
                Button(PracticeSession.difficultyTitle(session.tier + 1)) {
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
    }

    static func seconds(_ value: TimeInterval) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 1))) + " s"
    }

    private var nextLevel: PracticeLevel? {
        guard let index = levels.firstIndex(where: { $0.kind == level.kind }), index + 1 < levels.count
        else { return nil }
        return levels[index + 1]
    }
}
