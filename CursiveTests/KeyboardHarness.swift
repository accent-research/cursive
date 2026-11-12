@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// A text field for the keyboard to type into: the whole text and a cursor. Unlike a real
/// app it always reports all of the text around the cursor.
final class FakeTextField: NSObject, UITextDocumentProxy {
    var text: String
    /// Characters before the cursor.
    var cursor: Int
    let identifier = UUID()

    @objc var keyboardType: UIKeyboardType = .default
    @objc var autocapitalizationType: UITextAutocapitalizationType = .none
    @objc var keyboardAppearance: UIKeyboardAppearance = .default
    @objc var isSecureTextEntry = false
    @objc var smartDashesType: UITextSmartDashesType = .default
    @objc var smartQuotesType: UITextSmartQuotesType = .default

    init(text: String = "") {
        self.text = text
        cursor = text.count
    }

    var documentContextBeforeInput: String? {
        String(text.prefix(cursor))
    }

    var documentContextAfterInput: String? {
        String(text.dropFirst(cursor))
    }

    var selectedText: String? {
        nil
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
        text.insert(contentsOf: inserted, at: index)
        cursor += inserted.count
    }

    func deleteBackward() {
        guard cursor > 0 else { return }
        let index = text.index(text.startIndex, offsetBy: cursor - 1)
        text.remove(at: index)
        cursor -= 1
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

    /// Defaults, with "Adapt to my swiping" on so swipes are kept.
    static var adaptingSettings: KeyboardSettings {
        var settings = KeyboardSettings.defaults
        settings.swipeTuningEnabled = true
        return settings
    }

    let field: FakeTextField
    let controller: KeyboardViewController
    let learned: LearnedWords
    let swipes: SwipeSampleStore
    let environment: KeyboardTestEnvironment
    private let directory: URL
    private let defaultsName: String

    init(text: String = "", settings: KeyboardSettings = KeyboardHarness.adaptingSettings) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "harness-\(UUID().uuidString)")
        defaultsName = "CursiveTests.harness.\(UUID().uuidString)"
        learned = LearnedWords(directory: directory.appending(path: "learned"))
        KeyboardViewController.resetSharedState(learnedWords: learned)
        swipes = try SwipeSampleStore(
            directory: directory.appending(path: "swipes"), defaults: #require(UserDefaults(suiteName: defaultsName))
        )
        let data = try LexiconBuilder.build(Self.dictionary.map { .init(spelling: $0, count: 1000) })
        let lexicon = try #require(Lexicon(data: data))
        field = FakeTextField(text: text)
        environment = KeyboardTestEnvironment(field: field, settings: settings, lexicon: lexicon)
        controller = KeyboardViewController()
        controller.swipeSamples = swipes
        controller.testEnvironment = environment
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        // iOS reports the field once the keyboard is up (auto-shift follows the field).
        controller.textDidChange(nil)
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
    }

    /// Taps out `text` letter by letter (" " is the space bar).
    func type(_ text: String) {
        for char in text {
            tap(char == " " ? .space : .character(String(char)))
        }
    }

    func backspace(_ times: Int = 1) {
        for _ in 0 ..< times {
            tap(.backspace)
        }
    }

    /// A swipe the decoder read as `candidates`, best first.
    func swipe(_ candidates: String...) {
        environment.nextSample = Self.sample(candidates)
        controller.keyboardView(
            controller.keyboardView, didSwipe: SwipePath(points: [], width: 1, height: 1), candidates: candidates
        )
        controller.textDidChange(nil)
    }

    /// Taps a word in the suggestions bar.
    func pick(_ word: String) {
        controller.suggestionBar.onSelect?(word)
        controller.textDidChange(nil)
    }

    /// Puts the cursor right after the first `word` in the text, as a tap in the text would.
    func moveCursor(after word: String) throws {
        let range = try #require(field.text.range(of: word))
        field.cursor = field.text.distance(from: field.text.startIndex, to: range.upperBound)
        controller.selectionDidChange(nil)
    }

    /// Puts the cursor after `offset` characters.
    func moveCursor(to offset: Int) {
        field.cursor = offset
        controller.selectionDidChange(nil)
    }

    func moveCursorToEnd() {
        field.cursor = field.text.count
        controller.selectionDidChange(nil)
    }

    /// The app empties the field (a message sent).
    func send() {
        field.text = ""
        field.cursor = 0
        controller.textDidChange(nil)
    }

    /// The keyboard goes away.
    func close() {
        controller.viewWillDisappear(false)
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

    func isTurnedDown(_ word: String) -> Bool {
        learned.rejections[word] != nil
    }

    /// Kept swipes, as the word each was labelled with.
    var keptSwipes: [String] {
        swipes.samples().map { $0.candidates[$0.label].spelling }
    }

    // MARK: Decoder records

    static func sample(_ candidates: [String]) -> SwipeSample {
        SwipeSample(
            date: Date(), usedContext: false,
            candidates: candidates.enumerated().map { index, spelling in
                SwipeSample.Candidate(
                    spelling: spelling, frequency: 200, keyLength: spelling.count, ctcLogProb: -Double(index + 1),
                    adjustment: 0, contextLogProb: nil
                )
            },
            label: 0, emissions: SwipeSample.pack([-1, -2]), steps: 1, points: SwipeSample.pack([0.5, 0.25])
        )
    }
}
