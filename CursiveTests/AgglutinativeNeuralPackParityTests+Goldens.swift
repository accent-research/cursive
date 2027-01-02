@testable import CursiveKeyboardKit
import Foundation

extension AgglutinativeNeuralPackParityTests {
    static let turkicAndUralicGoldens: [PackGolden] = [
        .init(
            language: .az, firstWordIndex: 12, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf-tr:4:lar|lər|ları|ləri>", "<unk-suf-tr:5:dan|dən>",
                "<unk-suf-tr:4:da|də|nda|ndə>", "<unk-suf-tr:4:nın|nin|nun|nün|ın|in|un|ün>",
                "<unk-suf-tr:5:maq|mək|mış|miş|muş|müş|acaq|əcək|ır|ir|ur|ür>",
                "<unk-suf-tr:4:dı|di|du|dü|sa|sə|an|ən|ar|ər>",
                "<unk-suf-tr:4:la|lə|lı|li|lu|lü|ya|yə|na|nə>", "<unk-cap>",
            ],
            context: ["bu", "zqrtplmlər", "zqrt2027"],
            targets: [
                .init(word: "bu", id: 12, logProb: -4.37542),
                .init(word: "çox", id: 17, logProb: -3.70928),
                .init(word: "qeyd", id: 37, logProb: -6.57119),
            ],
            topWord: "da", topLogProb: -2.16578,
            oovChecks: [
                .init(word: "zqrtplmlər", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmdən", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Bakızqrtdən", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "İZMİRZQRTDƏ", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .tr, firstWordIndex: 12, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf-tr:4:lar|ler|ları|leri>", "<unk-suf-tr:5:dan|den|tan|ten>",
                "<unk-suf-tr:4:da|de|ta|te|nda|nde>", "<unk-suf-tr:4:nın|nin|nun|nün|ın|in|un|ün>",
                "<unk-suf-tr:5:yor|mak|mek|mış|miş|muş|müş|acak|ecek|dık|dik>",
                "<unk-suf-tr:4:dı|di|du|dü|tı|ti|tu|tü|sa|se|an|en>",
                "<unk-suf-tr:4:la|le|lı|li|lu|lü|sız|siz|ya|ye|na|ne>", "<unk-cap>",
            ],
            context: ["ve", "zqrtplmşlar", "zqrt2027"],
            targets: [
                .init(word: "ve", id: 12, logProb: -2.72865),
                .init(word: "da", id: 17, logProb: -7.16648),
                .init(word: "iyi", id: 37, logProb: -7.54965),
            ],
            topWord: "ve", topLogProb: -2.72865,
            oovChecks: [
                .init(word: "zqrtplmşlar", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmşdan", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "İstanbulzqrtdan", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "IĞDIRZQRTDAN", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .fi, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:5:ssa|ssä|sta|stä|lla|llä|lta|ltä|lle|ksi|tta|ttä>",
                "<unk-suf:5:seen|siin|ihin|eihin|aan|ään>",
                "<unk-suf:5:nen|sen|set|sten|inen>",
                "<unk-suf:5:vat|vät|isi|nut|nyt|neet|tiin|taan|tään>",
                "<unk-suf:4:na|nä|ta|tä>", "<unk-suf:4:en|in|an|än|on|ön>", "<unk-cap>",
            ],
            context: ["ja", "zqrtplmssa", "zqrt2027"],
            targets: [
                .init(word: "ja", id: 11, logProb: -2.86445),
                .init(word: "myös", id: 16, logProb: -5.13318),
                .init(word: "n", id: 36, logProb: -6.41914),
            ],
            topWord: "on", topLogProb: -1.84033,
            oovChecks: [
                .init(word: "zqrtplmssa", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmseen", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Helsinkizqrt", midID: 10, startID: 2, nfdMidID: 10),
                .init(word: "ZQRT", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .hu, firstWordIndex: 10, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:5:ban|ben|ból|ből|ról|ről|tól|től|hoz|hez|höz|nak|nek|val|vel>",
                "<unk-suf:4:ba|be|ra|re|on|en|ön|ig|ért|ként|an|al|el>",
                "<unk-suf:4:ok|ek|ök|ak|okat|eket>",
                "<unk-suf:5:ott|ett|ött|ni|ás|és|ság|ség>",
                "<unk-suf:4:at|et|ot|öt|t>", "<unk-cap>",
            ],
            context: ["a", "zqrtplmban", "zqrt2027"],
            targets: [
                .init(word: "a", id: 10, logProb: -3.02076),
                .init(word: "nem", id: 15, logProb: -4.53415),
                .init(word: "így", id: 35, logProb: -5.97606),
            ],
            topWord: "és", topLogProb: -2.71530,
            oovChecks: [
                .init(word: "zqrtplmban", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmott", midID: 7, startID: 7, nfdMidID: 7),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Budapestzqrt", midID: 8, startID: 8, nfdMidID: 8),
                .init(word: "ZQRT", midID: 8, startID: 8, nfdMidID: 8),
                .init(word: "zqrt", midID: 8, startID: 8, nfdMidID: 8),
            ]
        ),
        .init(
            language: .et, firstWordIndex: 9, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:sse|st|le|lt|ga|ks|ta|ni|na>",
                "<unk-suf:4:te|de|id|sid|sed|test|dest>",
                "<unk-suf:5:mine|mise|tud|nud|vad|des>",
                "<unk-suf:4:ne|se|us|use|ine>", "<unk-cap>",
            ],
            context: ["ja", "zqrtplmsse", "zqrt2027"],
            targets: [
                .init(word: "ja", id: 9, logProb: -3.75151),
                .init(word: "ka", id: 14, logProb: -4.32867),
                .init(word: "ole", id: 34, logProb: -8.78127),
            ],
            topWord: "on", topLogProb: -2.71191,
            oovChecks: [
                .init(word: "zqrtplmsse", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmmine", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Tallinnzqrt", midID: 8, startID: 2, nfdMidID: 8),
                .init(word: "ZQRT", midID: 8, startID: 8, nfdMidID: 8),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
    ]

    static let otherAgglutinativeGoldens: [PackGolden] = [
        .init(
            language: .ko, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:3:에서|에게|으로|부터|까지|처럼|보다|마다>",
                "<unk-suf:2:은|는|이|가|을|를|의|에|로|도|만|와|과>",
                "<unk-suf:3:니다|습니|입니|합니|됩니|였습|았습|었습>",
                "<unk-suf:2:다|요|죠|네|군|자|지>",
                "<unk-suf:2:고|서|면|며|지만|는데|니까|아서|어서>",
                "<unk-suf:2:한|하는|된|되는|할|될|인|적인|기>",
                "<unk-suf:2:들|들이|들은|들을|들의>",
            ],
            context: ["수", "즈큐알티에서", "즈큐2027"],
            targets: [
                .init(word: "수", id: 11, logProb: -6.31955),
                .init(word: "및", id: 16, logProb: -7.50112),
                .init(word: "것이", id: 36, logProb: -9.52262),
            ],
            topWord: "가장", topLogProb: -4.22282,
            oovChecks: [
                .init(word: "즈큐알티에서", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "즈큐알티니다", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "즈큐2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "즈큐알티은", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "즈큐들", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "즈", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .eu, firstWordIndex: 9, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:ren|aren|en|ko|eko|ako>",
                "<unk-suf:4:tik|etik|ra|era|an|ean|tan|etan|kin|ekin>",
                "<unk-suf:4:ak|ek|ik|ari|ei|ia|na>",
                "<unk-suf:5:tzen|ten|tu|du|go|tze>", "<unk-cap>",
            ],
            context: ["eta", "zqrtplmren", "zqrt2027"],
            targets: [
                .init(word: "eta", id: 9, logProb: -3.19345),
                .init(word: "ere", id: 14, logProb: -4.41592),
                .init(word: "hori", id: 34, logProb: -7.02382),
            ],
            topWord: "eta", topLogProb: -3.19345,
            oovChecks: [
                .init(word: "zqrtplmren", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmtik", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Bilbozqrt", midID: 8, startID: 2, nfdMidID: 8),
                .init(word: "ZQRT", midID: 8, startID: 8, nfdMidID: 8),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .ka, firstWordIndex: 10, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:ის|სთვის|იდან|ამდე>",
                "<unk-suf:4:ში|ზე|ით|ად|თან>",
                "<unk-suf:4:ები|ებს|ების|ებმა|ებით>",
                "<unk-suf:4:მა|ს>",
                "<unk-suf:5:ება|ობს|ავს|ული|ებული|ებაა|ია|ან>",
                "<unk-suf:4:ი|ა>",
            ],
            context: ["და", "ზქრტპლმში", "ზქრტ2027"],
            targets: [
                .init(word: "და", id: 10, logProb: -3.60847),
                .init(word: "თუ", id: 15, logProb: -5.89385),
                .init(word: "უფრო", id: 35, logProb: -5.82076),
            ],
            topWord: "შორის", topLogProb: -2.03690,
            oovChecks: [
                .init(word: "ზქრტპლმში", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "ზქრტპლმის", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "ზქრტ2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "ზქრტპლმები", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "ზქრტპლმი", midID: 9, startID: 9, nfdMidID: 9),
                .init(word: "ზქ", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .uz, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:lar|lari|larni>", "<unk-suf:4:ning|ni|ng>",
                "<unk-suf:5:dan|dagi>", "<unk-suf:4:da|ga|ka|qa>",
                "<unk-suf:5:gan|otgan|moq|ish|adi|ydi|ing>",
                "<unk-suf:4:di|sa|ib|li|siz|ma|an>", "<unk-cap>",
            ],
            context: ["va", "zqrtplmlar", "zqrt2027"],
            targets: [
                .init(word: "va", id: 11, logProb: -2.61411),
                .init(word: "ham", id: 16, logProb: -3.87293),
                .init(word: "agar", id: 36, logProb: -7.60329),
            ],
            topWord: "va", topLogProb: -2.61411,
            oovChecks: [
                .init(word: "zqrtplmlar", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmning", midID: 5, startID: 5, nfdMidID: 5),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Toshkentzqrt", midID: 10, startID: 2, nfdMidID: 10),
                .init(word: "ZQRT", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .kk, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:лар|лер|дар|дер|тар|тер>",
                "<unk-suf:4:ның|нің|дың|дің|тың|тің|ың|ің|ын|ін>",
                "<unk-suf:5:дан|ден|тан|тен|нан|нен>",
                "<unk-suf:4:да|де|та|те|ға|ге|қа|ке>",
                "<unk-suf:4:мен|бен|пен|ды|ді|ты|ті|ны|ні>",
                "<unk-suf:5:ған|ген|қан|кен|ады|еді|йды|йді|ан|ен>", "<unk-cap>",
            ],
            context: ["және", "zqrtplmлар", "zqrt2027"],
            targets: [
                .init(word: "және", id: 11, logProb: -4.09883),
                .init(word: "деп", id: 16, logProb: -7.84788),
                .init(word: "қазақ", id: 36, logProb: -8.78012),
            ],
            topWord: "сәйкес", topLogProb: -2.65770,
            oovChecks: [
                .init(word: "zqrtplmлар", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmдан", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Алматыzqrt", midID: 10, startID: 2, nfdMidID: 10),
                .init(word: "ZQRT", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .ky, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:лар|лер|лор|лөр|дар|дер|тар|тер|ар|ер|әр>",
                "<unk-suf:4:нын|нин|нун|нүн|ның|нің|дың|дің|тын|тин|ың|ің>",
                "<unk-suf:5:дан|ден|дон|дөн|тан|тен|тон|төн|лән>",
                "<unk-suf:4:да|де|до|дө|та|те|га|ге|го|гө|ка|ке|нда|нде>",
                "<unk-suf:4:ган|ген|гон|гөн|гән|кан|кен|ат|ет|ды|ди|ду|дү|ан|ен|ән>",
                "<unk-suf:4:ны|ни|ну|нү|бы|би|нә>", "<unk-cap>",
            ],
            context: ["жана", "zqrtplmлар", "zqrt2027"],
            targets: [
                .init(word: "жана", id: 11, logProb: -2.70698),
                .init(word: "ал", id: 16, logProb: -5.97759),
                .init(word: "кийин", id: 36, logProb: -6.25363),
            ],
            topWord: "каршы", topLogProb: -2.34573,
            oovChecks: [
                .init(word: "zqrtplmлар", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "zqrtplmдын", midID: 2, startID: 2, nfdMidID: 2),
                .init(word: "zqrt2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Бишкекzqrt", midID: 10, startID: 2, nfdMidID: 10),
                .init(word: "ZQRT", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "zqrt", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
        .init(
            language: .mn, firstWordIndex: 11, vocabCount: 32_769,
            specials: [
                "<pad>", "<s>", "<unk>", "<unk-num>",
                "<unk-suf:4:ийн|ын|ний|ны|йн>", "<unk-suf:4:ийг|ыг>",
                "<unk-suf:4:аас|ээс|оос|өөс|аар|ээр|оор|өөр|ар|эр>",
                "<unk-suf:4:тай|тэй|той|гүй|аа|ээ|оо|өө>",
                "<unk-suf:5:ууд|үүд|чууд|чүүд>",
                "<unk-suf:4:сан|сэн|сон|сөн|даг|дэг|дог|дөг|ан|эн>", "<unk-cap>",
            ],
            context: ["нь", "зкртплмийн", "зкрт2027"],
            targets: [
                .init(word: "нь", id: 11, logProb: -4.80685),
                .init(word: "байгаа", id: 16, logProb: -7.17961),
                .init(word: "та", id: 36, logProb: -6.18306),
            ],
            topWord: "ч", topLogProb: -3.72109,
            oovChecks: [
                .init(word: "зкртплмийн", midID: 4, startID: 4, nfdMidID: 4),
                .init(word: "зкртплмаас", midID: 6, startID: 6, nfdMidID: 6),
                .init(word: "зкрт2027", midID: 3, startID: 3, nfdMidID: 3),
                .init(word: "Улаанбаатарзкрт", midID: 10, startID: 2, nfdMidID: 10),
                .init(word: "ZQRT", midID: 10, startID: 10, nfdMidID: 10),
                .init(word: "зк", midID: 2, startID: 2, nfdMidID: 2),
            ]
        ),
    ]
}
