import Foundation

extension LocaleMediaSpec {
    /// English and European/SEA Latin App Store media demo scripts.
    static let latinSpecs: [String: LocaleMediaSpec] = [
        "en-US": fallbackEnglish,
        "en-GB": englishVariant("en-GB"),
        "en-CA": englishVariant("en-CA"),
        "en-AU": englishVariant("en-AU"),
        "ca": .init(
            ascLocale: "ca", languageID: "ca", layoutID: "qwertySpanish",
            anchorKey: "g", dictionarySearch: "teclat",
            inputMode: .swipe(
                screenshotWords: [w("escriu"), w("rapid", "ràpid"), w("privat")],
                expectedScreenshot: "Escriu ràpid privat",
                videoSentences: [
                    s(["teclat", "privat", "sempre", "offline"]),
                    s(["sense", "telemetria"]),
                ],
                expectedVideo: "Teclat privat sempre offline. Sense telemetria."
            )
        ),
        "cs": .init(
            ascLocale: "cs", languageID: "cs", layoutID: "qwertz",
            anchorKey: "g", dictionarySearch: "slova",
            inputMode: .swipe(
                screenshotWords: [w("rychle"), w("slova"), w("offline")],
                expectedScreenshot: "Rychle slova offline",
                videoSentences: [
                    s(["ahoj", "slova", "rychle"]),
                    .init(words: [w("vzdy", "vždy"), w("offline")], terminator: .doubleSpace),
                ],
                expectedVideo: "Ahoj slova rychle. Vždy offline."
            )
        ),
        "da": .init(
            ascLocale: "da", languageID: "da", layoutID: "qwertyDanish",
            anchorKey: "g", dictionarySearch: "tastatur",
            inputMode: .swipe(
                screenshotWords: [w("skriv"), w("hurtigt"), w("privat")],
                expectedScreenshot: "Skriv hurtigt privat",
                videoSentences: [
                    s(["skriv", "hurtigt", "privat"]),
                    s(["altid", "offline"]),
                ],
                expectedVideo: "Skriv hurtigt privat. Altid offline."
            )
        ),
        "de-DE": .init(
            ascLocale: "de-DE", languageID: "de", layoutID: "qwertz",
            anchorKey: "g", dictionarySearch: "tastatur",
            inputMode: .swipe(
                screenshotWords: [w("schreibe"), w("schnell"), w("privat")],
                expectedScreenshot: "Schreibe schnell privat",
                videoSentences: [
                    s(["schreibe", "schnell", "privat"]),
                    s(["immer", "offline"]),
                    s(["deine", "worte"]),
                ],
                expectedVideo: "Schreibe schnell privat. Immer offline. Deine Worte."
            )
        ),
        "es-ES": spanishVariant("es-ES"),
        "es-MX": spanishVariant("es-MX"),
        "fi": .init(
            ascLocale: "fi", languageID: "fi", layoutID: "qwertyNordicAao",
            anchorKey: "g", dictionarySearch: "sanat",
            inputMode: .swipe(
                screenshotWords: [w("kirjoita"), w("nopeasti"), w("vapaasti")],
                expectedScreenshot: "Kirjoita nopeasti vapaasti",
                videoSentences: [
                    s(["kirjoita", "nopeasti", "vapaasti"]),
                    s(["aina", "offline"]),
                ],
                expectedVideo: "Kirjoita nopeasti vapaasti. Aina offline."
            )
        ),
        "fr-FR": frenchVariant("fr-FR", layoutID: "azerty"),
        "fr-CA": frenchVariant("fr-CA", layoutID: "qwerty"),
        "hu": .init(
            ascLocale: "hu", languageID: "hu", layoutID: "qwertz",
            anchorKey: "g", dictionarySearch: "szavak",
            inputMode: .swipe(
                screenshotWords: [w("szia"), w("gyorsan"), w("offline")],
                expectedScreenshot: "Szia gyorsan offline",
                videoSentences: [
                    s(["szavak", "mindig", "offline"]),
                    .init(words: [w("gyorsan"), w("egyszeru", "egyszerű")], terminator: .doubleSpace),
                ],
                expectedVideo: "Szavak mindig offline. Gyorsan egyszerű."
            )
        ),
        "id": .init(
            ascLocale: "id", languageID: "id", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "papan",
            inputMode: .swipe(
                screenshotWords: [w("ketik"), w("cepat"), w("aman")],
                expectedScreenshot: "Ketik cepat aman",
                videoSentences: [
                    s(["ketik", "cepat", "pribadi"]),
                    s(["tanpa", "sensor"]),
                    s(["selalu", "offline"]),
                ],
                expectedVideo: "Ketik cepat pribadi. Tanpa sensor. Selalu offline."
            )
        ),
        "it": .init(
            ascLocale: "it", languageID: "it", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "tastiera",
            inputMode: .swipe(
                screenshotWords: [w("scrivi"), w("veloce"), w("privato")],
                expectedScreenshot: "Scrivi veloce privato",
                videoSentences: [
                    s(["scrivi", "veloce", "privato"]),
                    s(["senza", "telemetria"]),
                    s(["sempre", "offline"]),
                ],
                expectedVideo: "Scrivi veloce privato. Senza telemetria. Sempre offline."
            )
        ),
        "ms": .init(
            ascLocale: "ms", languageID: "ms", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "papan",
            inputMode: .swipe(
                screenshotWords: [w("tulis"), w("pantas"), w("selamat")],
                expectedScreenshot: "Tulis pantas selamat",
                videoSentences: [
                    s(["tulis", "pantas", "peribadi"]),
                    s(["tanpa", "sensor"]),
                    s(["luar", "talian"]),
                ],
                expectedVideo: "Tulis pantas peribadi. Tanpa sensor. Luar talian."
            )
        ),
        "nl-NL": .init(
            ascLocale: "nl-NL", languageID: "nl", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "woorden",
            inputMode: .swipe(
                screenshotWords: [w("schrijf"), w("snel"), w("offline")],
                expectedScreenshot: "Schrijf snel offline",
                videoSentences: [
                    s(["jouw", "bericht", "altijd", "offline"]),
                    s(["snel", "toetsenbord"]),
                ],
                expectedVideo: "Jouw bericht altijd offline. Snel toetsenbord."
            )
        ),
        "no": .init(
            ascLocale: "no", languageID: "no", layoutID: "qwertyNorwegian",
            anchorKey: "g", dictionarySearch: "tastatur",
            inputMode: .swipe(
                screenshotWords: [w("skriv"), w("raskt"), w("privat")],
                expectedScreenshot: "Skriv raskt privat",
                videoSentences: [
                    s(["skriv", "raskt", "privat"]),
                    s(["alltid", "offline"]),
                    s(["dine", "ord"]),
                ],
                expectedVideo: "Skriv raskt privat. Alltid Offline. Dine ord."
            )
        ),
        "pl": .init(
            ascLocale: "pl", languageID: "pl", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "klawiatura",
            inputMode: .swipe(
                screenshotWords: [w("prosto"), w("szybko"), w("prywatnie")],
                expectedScreenshot: "Prosto szybko prywatnie",
                videoSentences: [
                    s(["prosto", "szybko", "prywatnie"]),
                    s(["zawsze", "offline"]),
                    .init(words: [w("twoje"), w("slowa", "słowa")], terminator: .doubleSpace),
                ],
                expectedVideo: "Prosto szybko prywatnie. Zawsze offline. Twoje słowa."
            )
        ),
        "pt-BR": portugueseVariant("pt-BR"),
        "pt-PT": portugueseVariant("pt-PT"),
        "ro": .init(
            ascLocale: "ro", languageID: "ro", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "cuvinte",
            inputMode: .swipe(
                screenshotWords: [w("scrie"), w("rapid"), w("privat")],
                expectedScreenshot: "Scrie rapid privat",
                videoSentences: [
                    s(["scrie", "rapid", "privat"]),
                    s(["mereu", "offline"]),
                ],
                expectedVideo: "Scrie rapid privat. Mereu offline."
            )
        ),
        "sk": .init(
            ascLocale: "sk", languageID: "sk", layoutID: "qwertz",
            anchorKey: "g", dictionarySearch: "slova",
            inputMode: .swipe(
                screenshotWords: [w("ahoj"), w("rychlo", "rýchlo"), w("offline")],
                expectedScreenshot: "Ahoj rýchlo offline",
                videoSentences: [
                    .init(words: [
                        w("slova", "slová"), w("rychlo", "rýchlo"), w("offline"),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("vzdy", "vždy"), w("sukromne", "súkromné"),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Slová rýchlo offline. Vždy súkromné."
            )
        ),
        "sv": .init(
            ascLocale: "sv", languageID: "sv", layoutID: "qwertyNordicAao",
            anchorKey: "g", dictionarySearch: "tangentbord",
            inputMode: .swipe(
                screenshotWords: [w("skriv"), w("snabbt"), w("privat")],
                expectedScreenshot: "Skriv snabbt privat",
                videoSentences: [
                    s(["skriv", "snabbt", "privat"]),
                    s(["alltid", "offline"]),
                    s(["dina", "ord"]),
                ],
                expectedVideo: "Skriv snabbt privat. Alltid offline. Dina ord."
            )
        ),
        "tr": .init(
            ascLocale: "tr", languageID: "tr", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "klavye",
            inputMode: .swipe(
                screenshotWords: [w("merhaba"), w("gizli"), w("klavye")],
                expectedScreenshot: "Merhaba gizli klavye",
                videoSentences: [
                    s(["gizli", "klavye", "zaman", "offline"]),
                    .init(words: [w("kelimeler"), w("guvenli", "güvenli")], terminator: .doubleSpace),
                ],
                expectedVideo: "Gizli klavye zaman Offline. Kelimeler güvenli."
            )
        ),
        "vi": .init(
            ascLocale: "vi", languageID: "vi", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "phim",
            inputMode: .swipe(
                screenshotWords: [w("nhanh"), w("rieng", "riêng"), w("offline")],
                expectedScreenshot: "Nhanh riêng offline",
                videoSentences: [
                    .init(words: [w("xin"), w("chao", "chào"), w("nhanh")], terminator: .doubleSpace),
                    .init(words: [w("an"), w("toan", "toàn"), w("offline")], terminator: .doubleSpace),
                ],
                expectedVideo: "Xin chào nhanh. An toàn offline."
            )
        ),
    ]
}
