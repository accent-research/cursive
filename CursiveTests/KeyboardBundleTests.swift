import Foundation
import Testing

/// The keyboard inside the built app has its dictionary and models where it looks for them
/// (the top of its bundle; see `KeyboardViewController.setUpDecoder`). Without them it falls
/// back to the stub decoder and swiping is broken: a build from a worktree whose model
/// folders were symlinks copied them into subfolders and shipped that way (2026-11-12).
struct KeyboardBundleTests {
    @Test(arguments: [
        ("en-US", "lexicon"), ("en-US", "ngram"),
        ("CursiveEncoder", "mlmodelc"), ("CursiveContext", "mlmodelc"), ("CursiveReranker", "mlmodelc"),
    ])
    func keyboardHasItsDictionaryAndModels(name: String, type: String) throws {
        let plugins = try #require(Bundle.main.builtInPlugInsURL)
        let keyboard = try #require(Bundle(url: plugins.appending(path: "CursiveKeyboard.appex")))
        #expect(keyboard.url(forResource: name, withExtension: type) != nil, "\(name).\(type)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] != nil
        || ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil))
    func ciNeverRunsWithMissingFetchedTestAssets() throws {
        #expect(TestModels.sharedLexicon != nil)
        #expect(TestModels.sharedNGram != nil)
        #expect(TestModels.sharedEncoder != nil)
        #expect(TestModels.sharedReranker != nil)
        let appex = try #require(TestModels.appex)
        let bundle = try #require(Bundle(url: appex))
        #expect(bundle.url(forResource: "Emoji", withExtension: "tsv") != nil)
        for scope in ["es", "de", "ru", "tr", "ar", "ko", "zh-Hans", "zh-Hant", "ja", "hi", "th"] {
            #expect(bundle.url(forResource: "OffensiveWords-\(scope)", withExtension: "tsv") != nil, "\(scope)")
        }
    }
}
