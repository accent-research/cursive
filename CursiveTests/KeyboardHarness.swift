@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// A text field for the keyboard to type into: the whole text and a cursor. Unlike a real
/// app it always reports all of the text around the cursor.
final class FakeTextField: NSObject, UITextDocumentProxy {
    var text: String
    /// Characters before the cursor (the selection's start, with one).
    var cursor: Int
    /// Characters selected from the cursor on (0: none). Like iOS, the text before and after
    /// the cursor then leaves the selection out, and typing replaces it.
    var selectionLength = 0
    let identifier = UUID()

    @objc var keyboardType: UIKeyboardType {
        get { noteTraitRead(); return storedKeyboardType }
        set { storedKeyboardType = newValue }
    }

    @objc var autocapitalizationType: UITextAutocapitalizationType {
        get { noteTraitRead(); return storedAutocapitalizationType }
        set { storedAutocapitalizationType = newValue }
    }
    @objc var autocorrectionType: UITextAutocorrectionType {
        get { noteTraitRead(); return storedAutocorrectionType }
        set { storedAutocorrectionType = newValue }
    }

    @objc var returnKeyType: UIReturnKeyType {
        get { noteTraitRead(); return storedReturnKeyType }
        set { storedReturnKeyType = newValue }
    }

    private var storedKeyboardType: UIKeyboardType = .default
    private var storedAutocapitalizationType: UITextAutocapitalizationType = .none
    private var storedAutocorrectionType: UITextAutocorrectionType = .default
    private var storedReturnKeyType: UIReturnKeyType = .default
    /// The keyboard has gone away: UIKit's real proxy then hands back freed traits, and reading
    /// them crashed the keyboard (nightly UI run, 2026-12-01). Reads from then on are counted.
    var isDetached = false
    private(set) var traitReadsWhileDetached = 0
    /// How many times the keyboard has read the field's traits.
    var traitReadCount = 0

    private func noteTraitRead() {
        traitReadCount += 1
        if isDetached {
            traitReadsWhileDetached += 1
        }
    }
    @objc var keyboardAppearance: UIKeyboardAppearance = .default
    @objc var isSecureTextEntry: Bool {
        get { noteTraitRead(); return storedIsSecureTextEntry }
        set { storedIsSecureTextEntry = newValue }
    }

    @objc var textContentType: UITextContentType? {
        get { noteTraitRead(); return storedTextContentType }
        set { storedTextContentType = newValue }
    }

    private var storedIsSecureTextEntry = false
    private var storedTextContentType: UITextContentType?
    @objc var smartDashesType: UITextSmartDashesType = .default
    @objc var smartQuotesType: UITextSmartQuotesType = .default

    /// What the field reports instead of its real text, like a terminal that never shows its
    /// screen to the keyboard ("") or one whose report is stale (nil: the real text).
    var reportedBefore: String?
    var reportedAfter: String?
    /// When set, the context getters report at most this many characters around the cursor.
    var contextWindow: Int?
    /// When set, the context getters report the state from this many edits ago.
    var lagSteps: Int = 0
    private var snapshots: [(String, String)] = []

    init(text: String = "") {
        self.text = text
        cursor = text.count
    }

    var documentContextBeforeInput: String? {
        if let lagged = laggedSnapshot() {
            return windowed(lagged.0, trailing: true)
        }
        return windowed(reportedBefore ?? String(text.prefix(cursor)), trailing: true)
    }

    var documentContextAfterInput: String? {
        if let lagged = laggedSnapshot() {
            return windowed(lagged.1, trailing: false)
        }
        return windowed(reportedAfter ?? String(text.dropFirst(cursor + selectionLength)), trailing: false)
    }

    private func laggedSnapshot() -> (String, String)? {
        guard lagSteps > 0, snapshots.count > lagSteps else { return nil }
        return snapshots[snapshots.count - 1 - lagSteps]
    }

    private func windowed(_ value: String, trailing: Bool) -> String? {
        guard let window = contextWindow else { return value }
        return trailing ? String(value.suffix(window)) : String(value.prefix(window))
    }

    private func noteMutation() {
        snapshots.append((String(text.prefix(cursor)), String(text.dropFirst(cursor + selectionLength))))
    }

    var selectedText: String? {
        selectionLength > 0 ? String(text.dropFirst(cursor).prefix(selectionLength)) : nil
    }

    var documentInputMode: UITextInputMode? {
        nil
    }

    @objc var documentIdentifier: UUID {
        identifier
    }

    var hasText: Bool {
        !text.isEmpty
    }

    func insertText(_ inserted: String) {
        let index = text.index(text.startIndex, offsetBy: cursor)
        if selectionLength > 0 {
            text.removeSubrange(index ..< text.index(index, offsetBy: selectionLength))
            selectionLength = 0
        }
        let beforeCount = text.count
        text.insert(contentsOf: inserted, at: text.index(text.startIndex, offsetBy: cursor))
        // Combining marks (Devanagari matras, Thai tone marks, emoji ZWJ) merge into the
        // preceding Character grapheme cluster; keep cursor clamped to actual Character count.
        cursor = min(max(cursor + (text.count - beforeCount), 0), text.count)
        noteMutation()
    }

    func deleteBackward() {
        if selectionLength > 0 {
            let index = text.index(text.startIndex, offsetBy: cursor)
            text.removeSubrange(index ..< text.index(index, offsetBy: selectionLength))
            selectionLength = 0
            noteMutation()
            return
        }
        guard cursor > 0 else { return }
        let index = text.index(text.startIndex, offsetBy: cursor - 1)
        text.remove(at: index)
        cursor -= 1
        noteMutation()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        cursor = min(max(cursor + offset, 0), text.count)
    }

    func setMarkedText(_: String, selectedRange _: NSRange) {}
    func unmarkText() {}
}

/// The real keyboard controller (compiled into this test target) typing into a
/// `FakeTextField`, with its own learned-words and swipe stores in a temporary folder, a
/// small dictionary, and the decoder's swipe records made up from each swipe's candidates.
/// Each step reports the text change the way iOS does (`textDidChange`).
@MainActor
final class KeyboardHarness {
    static let dictionary = [
        "about", "abbott", "abbot", "above", "the", "cat", "sat", "on", "mat", "hello", "world", "great",
        "good", "we", "said", "word", "dog", "ran",
    ]

    /// The default dictionary's trie, built once per process (roadmap 1.2.2) instead of on
    /// every harness init.
    private static let defaultBuiltLexicon: Lexicon? = try? Lexicon(
        data: LexiconBuilder.build(dictionary.map { .init(spelling: $0, count: 1000) })
    )

    static var testSettings: KeyboardSettings {
        KeyboardSettings.defaults
    }

    let field: FakeTextField
    let controller: KeyboardViewController
    let learned: LearnedWords
    let environment: KeyboardTestEnvironment
    private let directory: URL
    private let defaultsName: String

    /// `lexicon`: the dictionary to use instead of `dictionary` (the real one, for reports).
    init(
        text: String = "",
        settings: KeyboardSettings = KeyboardHarness.testSettings,
        lexicon real: Lexicon? = nil
    ) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "harness-\(UUID().uuidString)")
        defaultsName = "CursiveTests.harness.\(UUID().uuidString)"
        learned = LearnedWords(directory: directory.appending(path: "learned"))
        KeyboardViewController.removedSwipeData = true
        let lexicon = try real ?? #require(Self.defaultBuiltLexicon)
        field = FakeTextField(text: text)
        environment = KeyboardTestEnvironment(
            field: field, settings: settings, lexicon: lexicon, learnedWords: learned
        )
        controller = KeyboardViewController()
        controller.traitOverrides.userInterfaceIdiom = .phone
        controller.traitOverrides.horizontalSizeClass = .compact
        controller.traitOverrides.verticalSizeClass = .regular
        controller.testEnvironment = environment
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.inputView?.frame = CGRect(x: 0, y: 0, width: 393, height: 260)
        controller.inputView?.layoutIfNeeded()
        // iOS reports the field once the keyboard is up (auto-shift follows the field).
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    var text: String {
        field.text
    }

    // MARK: Actions

    func tap(_ action: KeyAction) {
        controller.keyboardView(controller.keyboardView, didTrigger: action)
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    /// Taps out `text` letter by letter (" " is the space bar).
    func type(_ text: String) {
        for char in text {
            tap(char == " " ? .space : .character(String(char)))
        }
    }

    /// Types out `text` letter by letter without flushing the bar's work.
    func typeWithoutFlushing(_ text: String) {
        for char in text {
            controller.keyboardView(
                controller.keyboardView, didTrigger: char == " " ? .space : .character(String(char))
            )
        }
    }

    func backspace(_ times: Int = 1) {
        for _ in 0 ..< times {
            tap(.backspace)
        }
    }

    /// A swipe the decoder read as `candidates`, best first.
    func swipe(_ candidates: String...) {
        controller.keyboardView(
            controller.keyboardView, didSwipe: SwipePath(points: [], width: 1, height: 1), candidates: candidates
        )
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    /// Selects the first `word` in the text, as a double tap would.
    func select(_ word: String) throws {
        let range = try #require(text.range(of: word))
        field.cursor = text.distance(from: text.startIndex, to: range.lowerBound)
        field.selectionLength = word.count
        controller.selectionDidChange(nil)
        controller.flushBarWork()
    }

    /// Taps a word in the suggestions bar.
    func pick(_ word: String) {
        controller.suggestionBar.onSelect?(word)
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    /// Puts the cursor right after the first `word` in the text, as a tap in the text would.
    func moveCursor(after word: String) throws {
        let range = try #require(field.text.range(of: word))
        field.cursor = field.text.distance(from: field.text.startIndex, to: range.upperBound)
        controller.selectionDidChange(nil)
        controller.flushBarWork()
    }

    /// Puts the cursor after `offset` characters.
    func moveCursor(to offset: Int) {
        field.cursor = offset
        controller.selectionDidChange(nil)
        controller.flushBarWork()
    }

    func moveCursorToEnd() {
        field.cursor = field.text.count
        controller.selectionDidChange(nil)
        controller.flushBarWork()
    }

    /// The app empties the field (a message sent).
    func send() {
        field.text = ""
        field.cursor = 0
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    /// The app changes the text by itself (a terminal echoing a control key from its own
    /// toolbar, say) and tells the keyboard.
    func appSetsText(_ new: String) {
        field.text = new
        field.cursor = new.count
        controller.textDidChange(nil)
        controller.flushBarWork()
    }

    /// The field stops showing its text to the keyboard: it reports `before` (and nothing
    /// after the cursor) whatever is typed, like a terminal view.
    func hideText(reporting before: String = "") {
        field.reportedBefore = before
        field.reportedAfter = ""
    }

    /// The keyboard goes away.
    func close() {
        controller.viewWillDisappear(false)
    }

    /// Another keyboard comes up later (the next field or app): a new controller with this
    /// one's stores and the keyboard's own defaults.
    func openAnotherKeyboard() -> KeyboardViewController {
        let next = KeyboardViewController()
        next.testEnvironment = environment
        next.loadViewIfNeeded()
        next.viewWillAppear(false)
        next.textDidChange(nil)
        return next
    }

    // MARK: What happened

    /// The swiped word and its alternatives, as the bar shows them.
    var bar: [String] {
        controller.suggestions.map { [$0.current] + $0.alternatives } ?? []
    }

    /// The word the bar treats as being typed (nil when it shows something else).
    var typedWord: String? {
        controller.typedWord
    }

    func uses(_ word: String) -> Int {
        learned.count(of: word)
    }

    /// The bar offers to add a word to the dictionary.
    var offersAdd: Bool {
        controller.suggestionBar.shownTitles.contains { $0?.hasPrefix("Add") == true }
    }

    func isTurnedDown(_ word: String) -> Bool {
        learned.rejections[word] != nil
    }
}

extension KeyboardView {
    /// The key that types `letter`; a test fails (and gets a stand-in key) if there's none.
    func letterKey(_ letter: String) -> KeyCapView {
        if let key = keyViews.joined().first(where: { $0.spec.action == .character(letter) }) {
            return key
        }
        Issue.record("no \(letter) key")
        return KeyCapView(spec: KeySpec(.character(letter)), theme: .light)
    }
}
