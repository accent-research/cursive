import Foundation

/// Everything third-party that ships in Cursive and needs its license or notice shown to the
/// people using it. Kept in step with `LICENSES.md`: add a row here whenever something is
/// added there that ships in the app.
///
/// The texts aren't in git. The fetch scripts download them pinned by SHA-256, and the app's
/// "About: build info and license notices" build phase copies them into the bundle's
/// `Licenses` folder, where `text` reads them.
struct Acknowledgement: Identifiable {
    var name: String
    /// What it does in Cursive, and any copyright line the license files themselves leave out.
    var about: String
    var license: String
    /// File names in the bundle's `Licenses` folder, shown one after the other.
    var files: [String]
    var id: String {
        name
    }

    /// The license texts, or nil if this build doesn't include them (the fetch scripts haven't
    /// been run).
    var text: String? {
        let texts = files.compactMap(Self.licenseFile)
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n———\n\n")
    }

    static func licenseFile(_ name: String) -> String? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Licenses") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Cursive's own license and notice.
    static let cursive = Acknowledgement(
        name: "Cursive", about: "", license: "Apache License 2.0",
        files: ["Cursive-NOTICE.txt", "Cursive-LICENSE.txt"]
    )

    static let swipeModels: [Acknowledgement] = [
        Acknowledgement(
            name: "FUTO Swipe dataset",
            about: "Cursive's swipe model is trained on FUTO's public swipe data (swipe.futo.org). "
                + "Copyright (c) 2025 FUTO.",
            license: "MIT", files: ["FUTO-Swipe-Dataset-LICENSE.txt"]
        ),
    ]

    /// The keyboard layouts other than QWERTY: arrangements of letters, credited as their
    /// authors ask (none needs a license text; see `LICENSES.md`).
    static let layouts: [(name: String, credit: String)] = [
        ("KASROZ", "By FUTO, found by searching layouts for swipe accuracy; from FUTO's swipe dataset (MIT)."),
        ("ClearFlow", "Public domain, free for any keyboard."),
        ("Dvorak", "By August Dvorak and William Dealey (1936)."),
        ("Colemak", "By Shai Coleman. Public domain."),
        ("Colemak-DH", "Colemak Mod-DH by Steve P. Public domain (CC0)."),
        ("Workman", "Workman keyboard layout originally proposed by OJ Bucao (workmanlayout.org)."),
        ("BÉPO", "French ergonomic layout standardized by AFNOR NF Z71-300 (bepo.fr)."),
        ("Neo 2", "German ergonomic layout from the Neo project (neo-layout.org)."),
        ("Nativo", "Portuguese ergonomic layout by Ari Caldeira (XKB pt(nativo))."),
    ]

    /// Color palettes behind the community themes (`KeyboardTheme.community`). Their license
    /// texts are committed in `ThirdParty/Themes/`.
    static let themes: [Acknowledgement] = [
        Acknowledgement(
            name: "Solarized", about: "Colors of the Solarized Dark and Light themes. By Ethan Schoonover.",
            license: "MIT", files: ["Solarized-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "gruvbox", about: "Colors of the Gruvbox Dark and Light themes. By Pavel Pertsev (morhetz).",
            license: "MIT", files: ["Gruvbox-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Nord", about: "Colors of the Nord theme. By Sven Greb.",
            license: "MIT", files: ["Nord-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Dracula", about: "Colors of the Dracula theme. By Dracula Theme.",
            license: "MIT", files: ["Dracula-LICENSE.txt"]
        ),
    ]

    static let dictionary: [Acknowledgement] = [
        Acknowledgement(
            name: "SCOWL (English Speller Database)", about: "The English word list.",
            license: "SCOWL license (MIT-like)", files: ["SCOWL-Copyright.txt"]
        ),
        Acknowledgement(
            name: "Google Books Ngram dataset", about: "How common each word is.",
            license: "CC BY 3.0", files: ["GoogleBooksNgram-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "C4 (Allen Institute for AI)",
            about: "Everyday web words, hyphenated words, how common they and words with apostrophes "
                + "are, the English context models (the neural sentence model and the word-pair and "
                + "triple table), and optional Wave-1 multilingual language packs.",
            license: "ODC-By 1.0", files: ["C4-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "Unicode emoji data and CLDR (Unicode, Inc.)",
            about: "The emoji, their order and skin tones (Emoji 16.0), and their names and search words (CLDR 46).",
            license: "Unicode License v3", files: ["Unicode-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "List of Dirty, Naughty, Obscene, and Otherwise Bad Words (Shutterstock, Inc.)",
            about: "The words Learning → Offensive words suggests less. © 2012–2020 Shutterstock, Inc.; "
                + "github.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words. Changed: only "
                + "single words the dictionary has, sorted into slurs and profanity, everyday words left out, "
                + "and a few slurs the list lacks added.",
            license: "CC BY 4.0", files: ["LDNOOBW-LICENSE.txt"]
        ),
    ]
}
