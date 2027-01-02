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
                    .init(words: [
                        w("teclat"), w("privat"), w("sempre"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                    s(["sense", "telemetria"]),
                ],
                expectedVideo: "Teclat privat sempre OFFLINE. Sense telemetria."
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
                    .init(words: [
                        w("vzdy", "vždy"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Ahoj slova rychle. Vždy OFFLINE."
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
                    .init(words: [w("altid"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                ],
                expectedVideo: "Skriv hurtigt privat. Altid OFFLINE."
            )
        ),
        "de-DE": .init(
            ascLocale: "de-DE", languageID: "de", layoutID: "qwertzUmlaut",
            anchorKey: "g", dictionarySearch: "tastatur",
            inputMode: .swipe(
                screenshotWords: [w("schreibe"), w("schnell"), w("privat")],
                expectedScreenshot: "Schreibe schnell privat",
                videoSentences: [
                    s(["schreibe", "schnell", "privat"]),
                    .init(words: [w("immer"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                    s(["deine", "worte"]),
                ],
                expectedVideo: "Schreibe schnell privat. Immer OFFLINE. Deine Worte."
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
                    .init(words: [w("aina"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                ],
                expectedVideo: "Kirjoita nopeasti vapaasti. Aina OFFLINE."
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
                    .init(words: [
                        w("szavak"), w("mindig"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                    .init(words: [w("gyorsan"), w("egyszeru", "egyszerű")], terminator: .doubleSpace),
                ],
                expectedVideo: "Szavak mindig OFFLINE. Gyorsan egyszerű."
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
                    .init(words: [w("selalu"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                ],
                expectedVideo: "Ketik cepat pribadi. Tanpa sensor. Selalu OFFLINE."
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
                    .init(words: [w("sempre"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                ],
                expectedVideo: "Scrivi veloce privato. Senza telemetria. Sempre OFFLINE."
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
                    .init(words: [w("tanpa", gesture: .loopAllCaps), w("sensor")], terminator: .doubleSpace),
                    s(["luar", "talian"]),
                ],
                expectedVideo: "Tulis pantas peribadi. TANPA sensor. Luar talian."
            )
        ),
        "nl-NL": .init(
            ascLocale: "nl-NL", languageID: "nl", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "woorden",
            inputMode: .swipe(
                screenshotWords: [w("schrijf"), w("snel"), w("offline")],
                expectedScreenshot: "Schrijf snel offline",
                videoSentences: [
                    .init(words: [
                        w("jouw"), w("bericht"), w("altijd"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                    s(["snel", "toetsenbord"]),
                ],
                expectedVideo: "Jouw bericht altijd OFFLINE. Snel toetsenbord."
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
                    .init(words: [w("alltid"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                    s(["dine", "ord"]),
                ],
                expectedVideo: "Skriv raskt privat. Alltid OFFLINE. Dine ord."
            )
        ),
        "pl": .init(
            ascLocale: "pl", languageID: "pl", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "klawiatura",
            inputMode: .swipe(
                screenshotWords: [w("twoje"), w("slowa", "słowa"), w("prywatnie")],
                expectedScreenshot: "Twoje słowa prywatnie",
                videoSentences: [
                    s(["prosto", "szybko", "prywatnie"]),
                    .init(words: [w("zawsze"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                    .init(words: [w("twoje"), w("slowa", "słowa")], terminator: .doubleSpace),
                ],
                expectedVideo: "Prosto szybko prywatnie. Zawsze OFFLINE. Twoje słowa."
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
                    .init(words: [w("mereu"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                ],
                expectedVideo: "Scrie rapid privat. Mereu OFFLINE."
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
                        w("slova", "slová"), w("rychlo", "rýchlo"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("vzdy", "vždy"), w("sukromne", "súkromné"),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Slová rýchlo OFFLINE. Vždy súkromné."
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
                    .init(words: [w("alltid"), w("offline", gesture: .loopAllCaps)], terminator: .doubleSpace),
                    s(["dina", "ord"]),
                ],
                expectedVideo: "Skriv snabbt privat. Alltid OFFLINE. Dina ord."
            )
        ),
        "tr": .init(
            ascLocale: "tr", languageID: "tr", layoutID: "qwertyTurkish",
            anchorKey: "g", dictionarySearch: "klavye",
            inputMode: .swipe(
                screenshotWords: [w("merhaba"), w("gizli"), w("klavye")],
                expectedScreenshot: "Merhaba gizli klavye",
                videoSentences: [
                    .init(words: [
                        w("gizli"), w("klavye"), w("zaman"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                    .init(words: [w("kelimeler"), w("güvenli")], terminator: .doubleSpace),
                ],
                expectedVideo: "Gizli klavye zaman OFFLINE. Kelimeler güvenli."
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
                    .init(words: [
                        w("rieng", "riêng"), w("tu", "tư"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Xin chào nhanh. Riêng tư OFFLINE."
            )
        ),
    ]
}
