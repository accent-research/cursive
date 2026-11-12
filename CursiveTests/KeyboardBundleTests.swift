import Foundation
import Testing

/// The keyboard inside the built app has its dictionary and models where it looks for them
/// (the top of its bundle; see `KeyboardViewController.setUpDecoder`). Without them it falls
/// back to the stub decoder and swiping is broken: a build from a worktree whose model
/// folders were symlinks copied them into subfolders and shipped that way (2026-11-12).
struct KeyboardBundleTests {
    @Test(arguments: [
        ("en-US", "lexicon"), ("honorable_sturgeon_fp32", "pte"), ("chosen_planarian_context_lm", "pte"),
        ("chosen_planarian_vocab", "txt"),
    ])
    func keyboardHasItsDictionaryAndModels(name: String, type: String) throws {
        let plugins = try #require(Bundle.main.builtInPlugInsURL)
        let keyboard = try #require(Bundle(url: plugins.appending(path: "CursiveKeyboard.appex")))
        #expect(keyboard.url(forResource: name, withExtension: type) != nil, "\(name).\(type)")
    }
}
