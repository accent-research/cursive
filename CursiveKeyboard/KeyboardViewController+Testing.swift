import CursiveKeyboardKit
import UIKit

/// What the controller reads from outside itself, with unit tests' stand-ins.
///
/// `CursiveTests/KeyboardBehaviorTests.swift` compiles this target's sources and drives the
/// real controller: taps, swipes, picks in the bar, cursor moves and closing, against a fake
/// text field, fixed settings, a small dictionary and the swipe record the decoder would
/// have made. That's how the learning, demotion and swipe-labelling rules are tested end to
/// end. Debug builds only; the release keyboard always uses the real text field, the app's
/// settings and the loaded decoder.
extension KeyboardViewController {
    /// The dictionary (the decoder's, or the test's).
    var lexicon: Lexicon? {
        #if DEBUG
            if let testEnvironment {
                return testEnvironment.lexicon
            }
        #endif
        return decoderEngine?.lexicon
    }

    /// Where the emoji picker keeps its recents: nil, the keyboard's own Application Support
    /// folder (next to the learned words), or a test's own folder.
    var emojiDirectory: URL? {
        #if DEBUG
            if let testEnvironment {
                return testEnvironment.emojiDirectory
            }
        #endif
        return nil
    }

    /// Running under unit tests: leave the App Group (the app's wipe requests) alone.
    var isTesting: Bool {
        #if DEBUG
            testEnvironment != nil
        #else
            false
        #endif
    }
}

#if DEBUG
    /// Stand-ins for a unit test (see the extension above).
    @MainActor
    final class KeyboardTestEnvironment {
        var field: UITextDocumentProxy
        var settings: KeyboardSettings
        var lexicon: Lexicon?
        /// The keyboard asked to be put away.
        var keyboardHidden = false
        /// The emoji picker's recents and skin tones, apart from every other test's.
        let emojiDirectory = FileManager.default.temporaryDirectory.appending(path: "emoji-\(UUID().uuidString)")

        init(field: UITextDocumentProxy, settings: KeyboardSettings, lexicon: Lexicon?) {
            self.field = field
            self.settings = settings
            self.lexicon = lexicon
        }
    }

    extension KeyboardViewController {
        /// Clears what keyboard controllers share across the process, so each test starts as
        /// a freshly launched keyboard with its own stores.
        static func resetSharedState(learnedWords: LearnedWords) {
            sharedLearnedWords = learnedWords
            sharedLearnedPhrases = LearnedPhrases(
                directory: FileManager.default.temporaryDirectory.appending(path: "phrases-\(UUID().uuidString)")
            )
            sharedDecoder = nil
            sharedPersonalDictionaryStamp = nil
            sharedDictionaryChanges = DictionaryChanges()
            sharedDictionaryChangesStamp = .some(DictionaryChanges.modificationDate())
            removedSwipeData = true // tests use their own folders
            let scratch = FileManager.default.temporaryDirectory.appending(path: "collection-\(UUID().uuidString)")
            swipeCollection = SwipeCollection(
                base: scratch,
                defaults: UserDefaults(suiteName: scratch.lastPathComponent) ?? .standard
            )
            collectedKept = []
        }
    }
#endif
