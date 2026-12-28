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
            about: String(localized: """
                Cursive's swipe model is trained on FUTO's public swipe data (swipe.futo.org). \
                Copyright (c) 2025 FUTO.
                """, bundle: AppStrings.bundle),
            license: "MIT", files: ["FUTO-Swipe-Dataset-LICENSE.txt"]
        ),
    ]

    /// The keyboard layouts other than QWERTY: arrangements of letters, credited as their
    /// authors ask (none needs a license text; see `LICENSES.md`).
    static let layouts: [(name: String, credit: String)] = [
        (
            "KASROZ",
            String(localized: """
                By FUTO, found by searching layouts for swipe accuracy; from FUTO's swipe dataset (MIT).
                """, bundle: AppStrings.bundle)
        ),
        ("ClearFlow", String(localized: "Public domain, free for any keyboard.", bundle: AppStrings.bundle)),
        ("Dvorak", String(localized: "By August Dvorak and William Dealey (1936).", bundle: AppStrings.bundle)),
        ("Colemak", String(localized: "By Shai Coleman. Public domain.", bundle: AppStrings.bundle)),
        ("Colemak-DH", String(localized: "Colemak Mod-DH by Steve P. Public domain (CC0).", bundle: AppStrings.bundle)),
        (
            "Workman",
            String(
                localized: "Workman keyboard layout originally proposed by OJ Bucao (workmanlayout.org).",
                bundle: AppStrings.bundle
            )
        ),
        ("BÉPO", String(
            localized: "French ergonomic layout standardized by AFNOR NF Z71-300 (bepo.fr).",
            bundle: AppStrings.bundle
        )),
        ("Neo 2", String(
            localized: "German ergonomic layout from the Neo project (neo-layout.org).",
            bundle: AppStrings.bundle
        )),
        ("Nativo", String(
            localized: "Portuguese ergonomic layout by Ari Caldeira (XKB pt(nativo)).",
            bundle: AppStrings.bundle
        )),
    ]

    /// Color palettes behind the community themes (`KeyboardTheme.community`). Their license
    /// texts are committed in `ThirdParty/Themes/`.
    static let themes: [Acknowledgement] = [
        Acknowledgement(
            name: "Solarized",
            about: String(
                localized: "Colors of the Solarized Dark and Light themes. By Ethan Schoonover.",
                bundle: AppStrings.bundle
            ),
            license: "MIT", files: ["Solarized-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "gruvbox",
            about: String(
                localized: "Colors of the Gruvbox Dark and Light themes. By Pavel Pertsev (morhetz).",
                bundle: AppStrings.bundle
            ),
            license: "MIT", files: ["Gruvbox-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Nord",
            about: String(localized: "Colors of the Nord theme. By Sven Greb.", bundle: AppStrings.bundle),
            license: "MIT", files: ["Nord-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Dracula",
            about: String(localized: "Colors of the Dracula theme. By Dracula Theme.", bundle: AppStrings.bundle),
            license: "MIT", files: ["Dracula-LICENSE.txt"]
        ),
    ]

    static let dictionary: [Acknowledgement] = [
        Acknowledgement(
            name: "SCOWL (English Speller Database)",
            about: String(localized: "The English word list.", bundle: AppStrings.bundle),
            license: "SCOWL license (MIT-like)", files: ["SCOWL-Copyright.txt"]
        ),
        Acknowledgement(
            name: "Google Books Ngram dataset",
            about: String(localized: "How common each word is.", bundle: AppStrings.bundle),
            license: "CC BY 3.0", files: ["GoogleBooksNgram-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "C4 (Allen Institute for AI)",
            about: String(localized: """
                Everyday web words, hyphenated words, how common they and words with apostrophes \
                are, the English context models (the neural sentence model and the word-pair and \
                triple table), and optional Wave-1 multilingual language packs.
                """, bundle: AppStrings.bundle),
            license: "ODC-By 1.0", files: ["C4-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "FineWeb and FineWeb-2 (Hugging Face)",
            about: String(localized: """
                Regional English and multilingual web text used offline to build optional language \
                pack context models (4-gram tables and per-language neural sentence models).
                """, bundle: AppStrings.bundle),
            license: "ODC-By 1.0", files: ["FineWeb-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "Unicode emoji data and CLDR (Unicode, Inc.)",
            about: String(localized: """
                The emoji, their order and skin tones (Emoji 16.0), and their names and search words (CLDR 46).
                """, bundle: AppStrings.bundle),
            license: "Unicode License v3", files: ["Unicode-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "List of Dirty, Naughty, Obscene, and Otherwise Bad Words (Shutterstock, Inc.)",
            about: String(localized: """
                The words Learning → Offensive words suggests less. © 2012–2020 Shutterstock, Inc.; \
                github.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words. Changed: only \
                single words the dictionary has, sorted into slurs and profanity, everyday words left out, \
                and a few slurs the list lacks added.
                """, bundle: AppStrings.bundle),
            license: "CC BY 4.0", files: ["LDNOOBW-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "OpenCC (Open Chinese Convert)",
            about: String(localized: """
                Traditional-to-Simplified character and phrase tables used offline to build the optional \
                Simplified Chinese language pack from global web text.
                """, bundle: AppStrings.bundle),
            license: "Apache License 2.0", files: ["OpenCC-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "mozillazg/pinyin-data and phrase-pinyin-data",
            about: String(localized: """
                Mandarin Pinyin readings derived from Unicode Unihan tables and MIT-licensed overrides \
                and phrase readings for the optional Simplified Chinese language pack. Excludes CC BY-SA \
                and non-Unihan dictionary files.
                """, bundle: AppStrings.bundle),
            license: "MIT / Unicode License v3", files: ["PinyinData-LICENSE.txt", "PhrasePinyinData-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "jieba",
            about: String(localized: """
                Base Chinese word segmentation dictionary used offline to build the optional Simplified \
                Chinese language pack.
                """, bundle: AppStrings.bundle),
            license: "MIT", files: ["Jieba-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Mozc (Google)",
            about: String(localized: """
                Japanese Kana-Kanji dictionary used offline to build the optional Japanese language pack. \
                Includes IPAdic, NAIST Japanese Dictionary, ICOT, and Okinawa Dictionary data.
                """, bundle: AppStrings.bundle),
            license: "BSD 3-Clause / IPAdic", files: ["Mozc-LICENSE.txt", "Mozc-Dictionary-README.txt"]
        ),
        Acknowledgement(
            name: "ICU (Unicode Consortium)",
            about: String(localized: """
                Thai word-break dictionary used offline to segment text for the optional Thai language pack.
                """, bundle: AppStrings.bundle),
            license: "Unicode License v3", files: ["ICU-LICENSE.txt"]
        ),
    ]
}
