import Foundation

extension LocaleMediaSpec {
    /// Non-Latin, RTL, Hangul, CJK, Indic, and Thai tap-only App Store media scripts.
    /// Chinese localizations focus copy on accuracy and offline privacy rather than "uncensored".
    static let extendedSpecs: [String: LocaleMediaSpec] = [
        "ar-SA": .init(
            ascLocale: "ar-SA", languageID: "ar", layoutID: "arabic",
            anchorKey: "ت", dictionarySearch: "لوحة",
            inputMode: .swipe(
                screenshotWords: [w("كتابة"), w("سريعة"), w("خاصة")],
                expectedScreenshot: "كتابة سريعة خاصة",
                videoSentences: [
                    s(["لوحة", "مفاتيح", "خاصة"]),
                    .init(words: [w("دون"), w("انترنت", "إنترنت")], terminator: .doubleSpace),
                    s(["خصوصية", "بسيطة"]),
                ],
                expectedVideo: "لوحة مفاتيح خاصة. دون إنترنت. خصوصية بسيطة."
            )
        ),
        "el": .init(
            ascLocale: "el", languageID: "el", layoutID: "greek",
            anchorKey: "γ", dictionarySearch: "πληκτρολογιο",
            inputMode: .swipe(
                screenshotWords: [
                    w("γραφω", "γράφω"),
                    w("γρηγορα", "γρήγορα"),
                    w("ιδιωτικο", "ιδιωτικό"),
                ],
                expectedScreenshot: "Γράφω γρήγορα ιδιωτικό",
                videoSentences: [
                    .init(words: [
                        w("γεια", "γεια"),
                        w("πληκτρολογιο", "πληκτρολόγιο"),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("χωρις", "χωρίς"),
                        w("ιντερνετ", "ίντερνετ", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Γεια πληκτρολόγιο. Χωρίς ΊΝΤΕΡΝΕΤ."
            )
        ),
        "he": .init(
            ascLocale: "he", languageID: "he", layoutID: "hebrew",
            anchorKey: "כ", dictionarySearch: "מקלדת",
            inputMode: .swipe(
                screenshotWords: [w("מקלדת"), w("מהירה"), w("פרטית")],
                expectedScreenshot: "מקלדת מהירה פרטית",
                videoSentences: [
                    s(["שלום", "מקלדת", "פרטית"]),
                    s(["בלי", "חיבור"]),
                    s(["הקלדה", "מהירה"]),
                ],
                expectedVideo: "שלום מקלדת פרטית. בלי חיבור. הקלדה מהירה."
            )
        ),
        "hi": .init(
            ascLocale: "hi", languageID: "hi", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "हिंदी",
            inputMode: .swipe(
                screenshotWords: [
                    w("namaste", "नमस्ते"),
                    w("bharat", "भारत"),
                    w("hindi", "हिंदी"),
                ],
                expectedScreenshot: "नमस्ते भारत हिंदी",
                videoSentences: [
                    .init(words: [
                        w("namaste", "नमस्ते"),
                        w("hindi", "हिंदी"),
                    ], terminator: .numbersPunctuation("।")),
                    .init(words: [
                        w("surakshit", "सुरक्षित"),
                        w("shabd", "शब्द"),
                    ], terminator: .numbersPunctuation("।")),
                ],
                expectedVideo: "नमस्ते हिंदी। सुरक्षित शब्द।"
            )
        ),
        "ja": .init(
            ascLocale: "ja", languageID: "ja", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "日本",
            inputMode: .swipe(
                screenshotWords: [
                    w("nihongo", "日本語"),
                    w("shizen", "自然"),
                    w("nyuuryoku", "入力"),
                ],
                expectedScreenshot: "日本語自然入力",
                videoSentences: [
                    .init(words: [
                        w("arigatou", "ありがとう"),
                        w("nihon", "日本"),
                    ], terminator: .numbersPunctuation("。")),
                    .init(words: [
                        w("anzen", "安全"),
                        w("anshin", "安心"),
                    ], terminator: .numbersPunctuation("。")),
                ],
                expectedVideo: "ありがとう日本。安全安心。"
            )
        ),
        "ko": .init(
            ascLocale: "ko", languageID: "ko", layoutID: "korean2Beolsik",
            anchorKey: "ㅇ", dictionarySearch: "키보드",
            inputMode: .swipe(
                screenshotWords: [
                    w("ㅎㅏㄴㄱㅜㄱㅇㅓ", "한국어"),
                    w("ㅇㅏㄴㅈㅓㄴㅎㅏㄱㅔ", "안전하게"),
                    w("ㅇㅣㅂㄹㅕㄱ", "입력"),
                ],
                expectedScreenshot: "한국어 안전하게 입력",
                videoSentences: [
                    .init(words: [
                        w("ㅇㅏㄴㄴㅕㅇㅎㅏㅅㅔㅇㅛ", "안녕하세요"),
                        w("ㅋㅣㅂㅗㄷㅡ", "키보드"),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("ㅇㅗㅍㅡㄹㅏㅇㅣㄴ", "오프라인"),
                        w("ㅇㅏㄴㅈㅓㄴㅎㅏㄱㅔ", "안전하게"),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "안녕하세요 키보드. 오프라인 안전하게."
            )
        ),
        "ru": .init(
            ascLocale: "ru", languageID: "ru", layoutID: "jcuken",
            anchorKey: "п", dictionarySearch: "клавиатура",
            inputMode: .swipe(
                screenshotWords: [w("быстрая"), w("удобная"), w("клавиатура")],
                expectedScreenshot: "Быстрая удобная клавиатура",
                videoSentences: [
                    .init(words: [
                        w("привет"), w("клавиатура"), w("работает"), w("офлайн", "оффлайн"),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("без", gesture: .loopAllCaps), w("рекламы"),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Привет клавиатура работает оффлайн. БЕЗ рекламы."
            )
        ),
        "th": .init(
            ascLocale: "th", languageID: "th", layoutID: "thaiKedmanee",
            anchorKey: "ด", dictionarySearch: "ไทย",
            inputMode: .tapOnly(
                screenshotPrefix: "พิมพ์ภาษา",
                screenshotRemainder: "ไทยง่ายและปลอดภัย",
                expectedScreenshot: "พิมพ์ภาษาไทยง่ายและปลอดภัย",
                videoText: "สวัสดีครับ พิมพ์ภาษาไทยง่ายและเร็ว ปลอดภัยออฟไลน์",
                expectedVideo: "สวัสดีครับ พิมพ์ภาษาไทยง่ายและเร็ว ปลอดภัยออฟไลน์"
            )
        ),
        "uk": .init(
            ascLocale: "uk", languageID: "uk", layoutID: "ukrainianJcuken",
            anchorKey: "п", dictionarySearch: "клавіатура",
            inputMode: .swipe(
                screenshotWords: [w("швидка"), w("приватна"), w("клавіатура")],
                expectedScreenshot: "Швидка приватна клавіатура",
                videoSentences: [
                    s(["текст", "зручна", "клавіатура"]),
                    s(["без", "реклами"]),
                    .init(words: [
                        w("без", gesture: .loopAllCaps), w("інтернету"),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Текст зручна клавіатура. Без реклами. БЕЗ інтернету."
            )
        ),
        "zh-Hans": .init(
            ascLocale: "zh-Hans", languageID: "zh-Hans", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "键盘",
            inputMode: .swipe(
                screenshotWords: [
                    w("yinsi", "隐私"),
                    w("shuru", "输入"),
                    w("zhunque", "准确"),
                ],
                expectedScreenshot: "隐私输入准确",
                videoSentences: [
                    .init(words: [
                        w("nihao", "你好"),
                        w("jianpan", "键盘"),
                    ], terminator: .numbersPunctuation("。")),
                    .init(words: [
                        w("yinsi", "隐私"),
                        w("anquan", "安全"),
                    ], terminator: .numbersPunctuation("。")),
                    .init(words: [
                        w("shuru", "输入"),
                        w("zhunque", "准确"),
                    ], terminator: .numbersPunctuation("。")),
                ],
                expectedVideo: "你好键盘。隐私安全。输入准确。"
            )
        ),
        "zh-Hant": .init(
            ascLocale: "zh-Hant", languageID: "zh-Hant", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "鍵盤",
            inputMode: .swipe(
                screenshotWords: [
                    w("yinsi", "隱私"),
                    w("shuru", "輸入"),
                    w("zhunque", "準確"),
                ],
                expectedScreenshot: "隱私輸入準確",
                videoSentences: [
                    .init(words: [
                        w("nihao", "你好"),
                        w("jianpan", "鍵盤"),
                    ], terminator: .numbersPunctuation("。")),
                    .init(words: [
                        w("yinsi", "隱私"),
                        w("anquan", "安全"),
                    ], terminator: .numbersPunctuation("。")),
                    .init(words: [
                        w("shuru", "輸入"),
                        w("zhunque", "準確"),
                    ], terminator: .numbersPunctuation("。")),
                ],
                expectedVideo: "你好鍵盤。隱私安全。輸入準確。"
            )
        ),
    ]
}
