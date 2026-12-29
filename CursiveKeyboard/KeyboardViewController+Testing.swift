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

    /// The keyboard's own defaults (not the App Group's, which it can't write without Full
    /// Access); a unit test's own suite under test.
    var keyboardDefaults: UserDefaults {
        #if DEBUG
            if let testEnvironment {
                return testEnvironment.defaults
            }
        #endif
        return .standard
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
        /// The keyboard's own defaults (private mode), apart from every other test's.
        let defaultsName = "CursiveTests.keyboard.\(UUID().uuidString)"
        lazy var defaults = UserDefaults(suiteName: defaultsName) ?? .standard
        /// The emoji picker's recents and skin tones, apart from every other test's.
        let emojiDirectory = FileManager.default.temporaryDirectory.appending(path: "emoji-\(UUID().uuidString)")
        /// The learned phrases, apart from every other test's.
        var learnedPhrases: LearnedPhrases {
            didSet {
                synchronousBackgroundIO.learnedPhrases = learnedPhrases
                backgroundIO?.learnedPhrases = learnedPhrases
            }
        }
        /// The Built-in dictionary changes, apart from every other test's.
        var dictionaryChanges = DictionaryChanges() {
            didSet {
                dictionaryChangesVersion &+= 1
                synchronousBackgroundIO.dictionaryChanges = dictionaryChanges
                backgroundIO?.dictionaryChanges = dictionaryChanges
            }
        }
        var dictionaryChangesVersion: UInt64 = 0
        /// Optional in-memory `UILexicon` stand-in for controller tests.
        var supplementaryLexicon = SupplementaryLexicon.empty {
            didSet {
                synchronousBackgroundIO.supplementaryLexicon = supplementaryLexicon
                backgroundIO?.supplementaryLexicon = supplementaryLexicon
            }
        }
        /// Per-test synchronous background I/O state so parallel harnesses never race on
        /// `sharedBackgroundIO` while keeping `usesAsyncBackgroundIO == false`.
        var synchronousBackgroundIO: BackgroundIOState
        /// Optional isolated background I/O state for async controller tests.
        var backgroundIO: BackgroundIOState?
        /// Optional isolated language packs container and learning root for multi-language tests.
        var languagePacksContainerURL: URL?
        var learningDirectory: URL?
        var resourceBundle: Bundle?
        /// Optional isolated App Group snapshot path for `SystemAccessibility` sync tests.
        var systemAccessibilityURL: URL?
        /// Accessibility overrides and recorded announcements for unit tests.
        var highContrastOverride: Bool?
        var reduceTransparencyOverride: Bool?
        var buttonShapesOverride: Bool?
        var differentiateWithoutColorOverride: Bool?
        var reduceMotionOverride: Bool?
        var wordListAuthenticator: (any WordListAuthenticating)?
        var announcements: [String] = []

        init(
            field: UITextDocumentProxy,
            settings: KeyboardSettings,
            lexicon: Lexicon?,
            learnedWords: LearnedWords = LearnedWords(
                directory: FileManager.default.temporaryDirectory.appending(path: "learned-\(UUID().uuidString)")
            )
        ) {
            let phrases = LearnedPhrases(
                directory: FileManager.default.temporaryDirectory.appending(path: "phrases-\(UUID().uuidString)")
            )
            let state = BackgroundIOState(
                learnedWords: learnedWords,
                learnedPhrases: phrases,
                didLoadLearningStores: true
            )
            state.dictionaryChangesStamp = .some(DictionaryChanges.modificationDate())
            self.field = field
            self.settings = settings
            self.lexicon = lexicon
            self.learnedPhrases = phrases
            self.synchronousBackgroundIO = state
        }

        deinit {
            UserDefaults.standard.removePersistentDomain(forName: defaultsName)
        }
    }

    extension KeyboardViewController {
        /// Clears what keyboard controllers share across the process, so each test starts as
        /// a freshly launched keyboard with its own stores.
        static func resetSharedState(learnedWords: LearnedWords) {
            let phrases = LearnedPhrases(
                directory: FileManager.default.temporaryDirectory.appending(path: "phrases-\(UUID().uuidString)")
            )
            let state = BackgroundIOState(
                learnedWords: learnedWords,
                learnedPhrases: phrases,
                didLoadLearningStores: true
            )
            state.dictionaryChangesStamp = .some(DictionaryChanges.modificationDate())
            sharedBackgroundIO = state
            sharedDecoder = nil
            removedSwipeData = true // tests use their own folders
        }
    }
#endif
