@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct LocalizationTests {
    private static let supportedLocales = Array(KeyboardLanguage.uiLocalizedScopes).sorted()
        .map { $0 == "no" ? "nb" : $0 }

    private struct KeyCapExpectation {
        var language: KeyboardLanguage
        var space: String
        var returnTitle: String
    }

    @Test func allBundlesExposeWave1Localizations() throws {
        let appexURL = try #require(
            Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
        )
        let appexBundle = try #require(Bundle(url: appexURL))
        let bundles: [(String, Bundle)] = [
            ("Cursive", .main),
            ("CursiveKeyboard.appex", appexBundle),
            ("CursiveKeyboardKit", KeyboardKitStrings.baseBundle),
        ]
        for (name, bundle) in bundles {
            let locs = Set(bundle.localizations)
            for code in Self.supportedLocales {
                #expect(locs.contains(code), "\(name) bundle missing localization '\(code)'")
            }
        }
    }

    private func localized(_ key: String, in bundle: Bundle, code: String) throws -> String {
        let lprojURL = try #require(bundle.url(forResource: code, withExtension: "lproj"))
        let lprojBundle = try #require(Bundle(url: lprojURL))
        return lprojBundle.localizedString(forKey: key, value: nil, table: nil)
    }

    @Test func stringCatalogsTranslateRepresentativeKeysAcrossLocales() throws {
        let appexURL = try #require(
            Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
        )
        let appexBundle = try #require(Bundle(url: appexURL))
        let nonEnglish = Self.supportedLocales.filter { $0 != "en" }
        for code in nonEnglish {
            let locale = Locale(identifier: code)
            let appText = try localized("Languages", in: .main, code: code)
            #expect(appText != "Languages", "Cursive missing '\(code)' translation for Languages")

            let kbText = try localized("Keyboard settings", in: appexBundle, code: code)
            #expect(kbText != "Keyboard settings", "CursiveKeyboard missing '\(code)' for Keyboard settings")

            let kitText = try localized("Learned words", in: KeyboardKitStrings.baseBundle, code: code)
            #expect(kitText != "Learned words", "CursiveKeyboardKit missing '\(code)' for Learned words")

            let undoTemplate = try localized("Undo delete (%lld words)", in: appexBundle, code: code)
            let undoText = String(format: undoTemplate, locale: locale, 3)
            #expect(undoText.contains("3"), "CursiveKeyboard '\(code)' lost interpolated count in undo delete")
            #expect(undoText != "Undo delete (3 words)")

            let typeTemplate = try localized("Type %lld words", in: KeyboardKitStrings.baseBundle, code: code)
            let typeText = String(format: typeTemplate, locale: locale, 5)
            #expect(typeText.contains("5"), "CursiveKeyboardKit '\(code)' lost interpolated count in Type words")
            #expect(typeText != "Type 5 words")
        }
    }

    @Test func spaceAndReturnKeyCapsLocalizeWithoutChangingIdentifiers() {
        let expectations: [KeyCapExpectation] = [
            .init(language: .enUS, space: "space", returnTitle: "return"),
            .init(language: .es, space: "espacio", returnTitle: "intro"),
            .init(language: .frFR, space: "espace", returnTitle: "retour"),
            .init(language: .de, space: "Leerzeichen", returnTitle: "Eingabe"),
            .init(language: .pt, space: "espaço", returnTitle: "retorno"),
            .init(language: .it, space: "spazio", returnTitle: "invio"),
            .init(language: .nl, space: "spatie", returnTitle: "return"),
            .init(language: .ru, space: "пробел", returnTitle: "ввод"),
            .init(language: .tr, space: "boşluk", returnTitle: "giriş"),
            .init(language: .pl, space: "spacja", returnTitle: "powrót"),
            .init(language: .ar, space: "مسافة", returnTitle: "إدخال"),
            .init(language: .ko, space: "스페이스", returnTitle: "이동"),
            .init(language: .uk, space: "пробіл", returnTitle: "ввід"),
            .init(language: .kk, space: "бос орын", returnTitle: "енгізу"),
            .init(language: .sw, space: "nafasi", returnTitle: "ingiza"),
            .init(language: .he, space: "רווח", returnTitle: "החזר"),
            .init(language: .zhHans, space: "空格", returnTitle: "换行"),
            .init(language: .zhHant, space: "空白", returnTitle: "換行"),
            .init(language: .ja, space: "空白", returnTitle: "改行"),
            .init(language: .hi, space: "स्पेस", returnTitle: "रिटर्न"),
            .init(language: .th, space: "เว้นวรรค", returnTitle: "รีเทิร์น"),
        ]
        for item in expectations {
            #expect(item.language.spaceKeyLabel == item.space)
            #expect(item.language.returnKeyLabel == item.returnTitle)

            let spaceKey = KeyCapView(spec: KeySpec(.space), theme: .light, language: item.language)
            spaceKey.configure(shift: .off)
            #expect(spaceKey.labelText == item.space)
            #expect(spaceKey.accessibilityIdentifier == "key-space")

            let returnKey = KeyCapView(spec: KeySpec(.returnKey), theme: .light, language: item.language)
            returnKey.configure(shift: .off)
            #expect(returnKey.labelText == item.returnTitle)
            #expect(returnKey.accessibilityIdentifier == "key-return")
        }
    }

    @Test func panelWordListAccessibilityIdentifiersStayInvariant() throws {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        panel.show(.init(
            privateMode: false,
            learningEnabled: true,
            learnedWords: [.init(word: "cursive", count: 3)],
            addedNotInPersonalDictionary: ["teh"]
        ))
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        let cell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cell.accessibilityIdentifier == "wordList-My added words")
        #expect(KeyboardPanelView.Page.added.identifier == "My added words")
    }

    @Test func dynamicActiveLanguageLocalizesBundleTitlesAndPanel() throws {
        try KeyboardKitStrings.withActiveLanguage(.es) {
            let learned = String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
            #expect(learned != "Learned words")
            let esDone = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
            #expect(esDone != "Done")
            let esTurkishTitle = KeyboardLanguage.tr.title
            #expect(esTurkishTitle.lowercased().contains("turc"))

            let panel = KeyboardPanelView(theme: .light)
            panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
            panel.show(.init(
                privateMode: false,
                learningEnabled: true,
                learnedWords: []
            ))
            let doneButton = try #require(panel.subviews.compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "panelDone" })
            #expect(doneButton.attributedTitle(for: .normal)?.string == esDone)
            let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)
            let wordsCell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 1))
            #expect(wordsCell.textLabel?.text == learned)
        }

        KeyboardKitStrings.withActiveLanguage(.ru) {
            let learned = String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
            #expect(learned != "Learned words")
            let ruDone = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
            #expect(ruDone != "Done")
        }

        KeyboardKitStrings.withActiveLanguage(.tr) {
            let learned = String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
            #expect(learned != "Learned words")
            let trDone = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
            #expect(trDone != "Done")
        }

        #expect(KeyboardLanguage.allCases.allSatisfy { $0.uiLocalizationCode != nil })

        for lang in [KeyboardLanguage.sw, .he, .kk, .no, .zhHans, .zhHant, .ja, .hi, .th] {
            KeyboardKitStrings.withActiveLanguage(lang) {
                let learned = String(localized: "Learned words", bundle: KeyboardKitStrings.bundle)
                #expect(learned != "Learned words", "Expected localized Learned words for \(lang.rawValue)")
                let done = String(localized: "Done", bundle: KeyboardKitStrings.bundle)
                #expect(done != "Done", "Expected localized Done for \(lang.rawValue)")
                let appLanguages = String(
                    localized: "Languages",
                    bundle: KeyboardKitStrings.localizedBundle(for: .main)
                )
                #expect(appLanguages != "Languages", "Expected localized Languages for \(lang.rawValue)")
            }
        }
    }

    @Test func letterLayoutSupportsSwipingMatchesTapOnlySet() {
        let tapOnly: Set<LetterLayout> = [.zhuyin, .japaneseKana, .devanagariInScript, .thaiKedmanee]
        for layout in LetterLayout.allCases {
            #expect(layout.supportsSwiping == !tapOnly.contains(layout), "\(layout.rawValue)")
        }
    }

    @Test func tapOnlyLayoutNotesTranslateAcrossAllNonEnglishLocales() throws {
        let keys = [
            "Tap-only layout (swiping isn't available on this layout).",
            "The current layout is tap-only. Swipe settings apply to swipeable layouts.",
        ]
        for code in Self.supportedLocales where code != "en" {
            for key in keys {
                let value = try localized(key, in: .main, code: code)
                #expect(value != key, "Cursive missing '\(code)' translation for \(key)")
            }
        }
    }

    @Test func kasrozClearFlowEnglishQualifierTranslatesAcrossAllNonEnglishLocales() throws {
        let keys = [
            "Timed practice levels on QWERTY, KASROZ, and ClearFlow (English), plus an interactive "
                + "guide to capitalizing words by swiping up into the suggestions bar.",
            "Swiping works with every layout. KASROZ and ClearFlow (English) are five-row grids designed for "
                + "swiping, on a taller keyboard. On QWERTY-shaped layouts a key's hold has the symbol of "
                + "the QWERTY key in its place (the top row is 1–0). Keyboard height scales the keys. "
                + "Always show uppercase keys keeps letter key caps in A–Z block capitals even when "
                + "unshifted without changing what typing inserts. Credits are in About.",
            "Regional English and multilingual web text used offline to build optional language pack "
                + "context models (4-gram tables and per-language neural sentence models).",
        ]
        for code in Self.supportedLocales where code != "en" {
            for key in keys {
                let value = try localized(key, in: .main, code: code)
                #expect(value != key, "Cursive missing '\(code)' translation for \(key)")
                if key.contains("ClearFlow") {
                    #expect(value.contains("ClearFlow"), "Cursive '\(code)' lost ClearFlow in \(key)")
                }
            }
        }
    }

    @Test func wordListLockStringsTranslateAcrossAllNonEnglishLocales() throws {
        let appKeys = [
            "Lock word lists",
            "Requires Face ID, Touch ID, or your device passcode to view, search, or export "
                + "learned words in the keyboard and your personal dictionary here. Swiping and "
                + "predictions still use your words unless Private mode is on.",
            "Locked",
            "Passcode required",
            "Set a passcode in iOS Settings first to lock your word lists.",
            "Authenticate to turn off Lock word lists.",
            "Unlock your Cursive word lists.",
            "Couldn't verify with Face ID or passcode.",
            "Authenticate to reset Cursive settings.",
            "Personal dictionary is locked",
            "Authenticate to view, search, edit, or export your personal dictionary.",
            "Unlock",
        ]
        let kitKeys = [
            "Locked",
            "Authenticate to view, search, or edit learned words. Swiping and predictions "
                + "still use them unless Private mode is on.",
            "Unlock your learned words.",
            "Set a passcode in iOS Settings to unlock word lists, or turn off Lock word lists "
                + "in the Cursive app.",
            "Couldn't verify with Face ID or passcode here. To view learned words, turn off "
                + "Lock word lists in the Cursive app.",
        ]
        for code in Self.supportedLocales where code != "en" {
            for key in appKeys {
                let value = try localized(key, in: .main, code: code)
                #expect(value != key, "Cursive missing '\(code)' translation for \(key)")
            }
            for key in kitKeys {
                let value = try localized(key, in: KeyboardKitStrings.baseBundle, code: code)
                #expect(value != key, "CursiveKeyboardKit missing '\(code)' translation for \(key)")
            }
        }
    }
}

extension LocalizationTests {
    @Test func presetThemeNamesLocalizeWhilePreservingCommunityBrands() throws {
        let translatedKeys = ["Dark", "Light", "High Contrast"]
        let brandKeys = [
            ("Solarized Dark", "Solarized"),
            ("Solarized Light", "Solarized"),
            ("Gruvbox Dark", "Gruvbox"),
            ("Gruvbox Light", "Gruvbox"),
        ]
        for code in Self.supportedLocales where code != "en" {
            for key in translatedKeys {
                let value = try localized(key, in: KeyboardKitStrings.baseBundle, code: code)
                #expect(value != key, "CursiveKeyboardKit missing '\(code)' translation for theme '\(key)'")
            }
            for (key, brand) in brandKeys {
                let value = try localized(key, in: KeyboardKitStrings.baseBundle, code: code)
                #expect(value.contains(brand), "CursiveKeyboardKit '\(code)' lost brand '\(brand)' in '\(key)'")
                #expect(value != key, "CursiveKeyboardKit missing '\(code)' qualifier translation for '\(key)'")
            }
            for key in ["Amber", "Amber Light"] {
                let value = try localized(key, in: KeyboardKitStrings.baseBundle, code: code)
                #expect(!value.isEmpty, "CursiveKeyboardKit empty '\(code)' value for '\(key)'")
            }
        }
        #expect(KeyboardTheme.nord.displayName == "Nord")
        #expect(KeyboardTheme.dracula.displayName == "Dracula")
    }

    @Test func cleanLinkStringsTranslateAcrossAllNonEnglishLocales() throws {
        let extURL = try #require(
            Bundle.main.builtInPlugInsURL?.appending(path: "CursiveCleanLink.appex")
        )
        let extBundle = try #require(Bundle(url: extURL))
        let appKeys = [
            "Links",
            "Clean copied link",
            "Copied clean link",
            "Copied link (already clean)",
            "No link on clipboard",
            "Clean Link",
            "Removes tracking parameters from web links offline.",
            "Link or Text",
            "Clean Clipboard Link",
            "Removes tracking parameters from any web link currently on the clipboard.",
            "Offers Clean link in the suggestions bar after you paste or type a web link with "
                + "tracking parameters (such as YouTube or Amazon links). For apps like Messages that "
                + "turn pasted links into previews right away, choose Copy Clean Link in the Share sheet "
                + "or use Clean Clipboard Link in Shortcuts.",
        ]
        let kitKeys = [
            "Copied clean link",
            "Copied link",
            "No link found",
        ]
        let linksCognates: Set<String> = ["da", "de", "mt", "nl", "pt"]
        for code in Self.supportedLocales where code != "en" {
            for key in appKeys {
                let value = try localized(key, in: .main, code: code)
                if key == "Links", linksCognates.contains(code) {
                    #expect(!value.isEmpty, "Cursive empty '\(code)' value for \(key)")
                } else {
                    #expect(value != key, "Cursive missing '\(code)' translation for \(key)")
                }
            }
            for key in kitKeys {
                let value = try localized(key, in: KeyboardKitStrings.baseBundle, code: code)
                #expect(value != key, "CursiveKeyboardKit missing '\(code)' translation for \(key)")
            }
            let lprojURL = try #require(extBundle.url(forResource: code, withExtension: "lproj"))
            let lprojBundle = try #require(Bundle(url: lprojURL))
            let displayName = lprojBundle.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist")
            #expect(displayName != "CFBundleDisplayName", "CursiveCleanLink missing '\(code)' display name")
            #expect(displayName != "Copy Clean Link", "CursiveCleanLink untranslated '\(code)' display name")
        }
    }

    @Test func updatedAboutPrivacyStringsTranslateAndFormatAcrossAllLocales() throws {
        let neverKeepsKey = "The shape of your swipes, where your taps landed, your sentences "
            + "(at most a pair of words, if you turn that on), or the text around a word. "
            + "The words before the cursor, short runs in the current text field, and your "
            + "Contacts names and iOS Text Replacements stay only in memory and are never "
            + "written to disk."
        let whereStaysKey = "On this %@, inside the keyboard. Learned words stay out of %@ "
            + "backups unless you turn backups on, and you can lock your word lists with "
            + "Face ID, Touch ID, or your passcode. See and delete them in the keyboard's "
            + "settings, or delete everything with Delete learned data."
        for code in Self.supportedLocales where code != "en" {
            let never = try localized(neverKeepsKey, in: .main, code: code)
            #expect(never != neverKeepsKey, "Cursive missing '\(code)' translation for neverKeeps")
            let whereTemplate = try localized(whereStaysKey, in: .main, code: code)
            #expect(whereTemplate != whereStaysKey, "Cursive missing '\(code)' translation for whereStays")
            let formatted = String(format: whereTemplate, locale: Locale(identifier: code), "iPhone", "iPhone")
            #expect(formatted.contains("iPhone"), "Cursive '\(code)' lost %@ placeholders in whereStays")
        }
    }
}
