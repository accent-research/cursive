import Foundation

/// The only file in Cursive allowed to contain web addresses. It's exempt from SwiftLint's
/// `no_url_literals` (see `.swiftlint.yml` and the hard rules in `CLAUDE.md`), which still
/// fails the build for a web address anywhere else.
///
/// These are pages a person can open in Safari by tapping a link (SwiftUI `Link`). Cursive
/// never loads them itself: no networking code, nothing downloaded. Only add addresses here
/// that the user opens on purpose, and keep `docs/dictionaries.md` in step.
enum ExternalLinks {
    static let frequencyWords = URL(string: "https://github.com/hermitdave/FrequencyWords")
    static let heliBoardDictionaries = URL(string: "https://codeberg.org/Helium314/aosp-dictionaries")
    static let leipzigCorpora = URL(string: "https://wortschatz.uni-leipzig.de/en/download")
    static let kaikki = URL(string: "https://kaikki.org/dictionary/")
    static let scowl = URL(string: "https://github.com/en-wl/wordlist")
    static let hunspellDictionaries = URL(string: "https://github.com/wooorm/dictionaries")
}
