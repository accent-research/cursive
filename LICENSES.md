# Licenses and third-party material

The single list of everything in this repo, or used to build it, that isn't original Cursive code. Add a row **before** adding a dependency, model, word list, font or other asset (see the license rules in `CLAUDE.md`).

## Cursive itself
- **Code, docs and original artwork (including the app icon):** Apache License 2.0, see `LICENSE` and `NOTICE`. Third-party items below keep their own licenses.
- **Xcode template code:** `Cursive/CursiveApp.swift` started as an Xcode template stub. Apple places no restrictions on template-generated code.

## In the repo
| Item | Where | License | License text | Ships in app? | Added |
|---|---|---|---|---|---|
| Great Vibes font (© 2010 The Great Vibes Pro Project Authors) | `Design/Fonts/GreatVibes/` | SIL OFL 1.1 | `Design/Fonts/GreatVibes/OFL.txt` | No, only used to generate the icon | 2026-11-09 |
| Solarized color palette (© 2011 Ethan Schoonover), github.com/altercation/solarized commit `62f656a0` | Colors in `CursiveKeyboardKit/KeyboardTheme.swift` (Solarized Dark/Light themes) | MIT | `ThirdParty/Themes/Solarized-LICENSE.txt` (upstream `LICENSE`, SHA-256 `494aefda…`) | Yes (colors only) | 2026-11-11 |
| gruvbox color palette (Pavel Pertsev, "morhetz"), github.com/morhetz/gruvbox commit `ef8864bb` | Colors in `KeyboardTheme.swift` (Gruvbox Dark/Light themes) | MIT (the README says "MIT/X11"; `package.json` says MIT) | `ThirdParty/Themes/Gruvbox-LICENSE.txt`: upstream has no license file, so this is the standard MIT text with the author as the source names him | Yes (colors only) | 2026-11-11 |
| Nord color palette (© 2016-present Sven Greb), github.com/nordtheme/nord commit `1cef7160` | Colors in `KeyboardTheme.swift` (Nord theme) | MIT | `ThirdParty/Themes/Nord-LICENSE.txt` (upstream `license`, SHA-256 `25ac8188…`) | Yes (colors only) | 2026-11-11 |
| Dracula color palette (© 2023 Dracula Theme), github.com/dracula/dracula-theme commit `8d33e549` | Colors in `KeyboardTheme.swift` (Dracula theme) | MIT | `ThirdParty/Themes/Dracula-LICENSE.txt` (upstream `LICENSE`, SHA-256 `38b806a7…`) | Yes (colors only) | 2026-11-11 |
| App icon "C" outline (generated from Great Vibes) | `Cursive/AppIcon.icon/Assets/C.svg` | Apache-2.0 (Cursive's own). Artwork made with an OFL font isn't "Font Software" under the OFL, so the OFL doesn't apply to it. | — | Yes (icon) | 2026-11-09 |

## Swipe models (gitignored, built at development time)

| Item | Where | License | Notes |
|---|---|---|---|
| Cursive swipe encoder (`CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage`, compiled into the keyboard) | Installed by `scripts/fetch-models.sh` from the GitHub release files, or built by `scripts/export-cursive-encoder.sh` from a checkpoint trained in `training/` | Cursive's own weights (Apache-2.0 like the repo; user, 2026-11-27) | Trained on FUTO's MIT swipe dataset (below); its MIT notice ships as `FUTO-Swipe-Dataset-LICENSE.txt` (copied by the export script; a release file for `fetch-models.sh`) and shows in About. Ships in the app since 2026-11-13. |
| N-gram context model (`CursiveKeyboard/Lexicon/en-US.ngram`) | Built by `scripts/build-context-ngrams.sh` | Derived from C4 (ODC-By 1.0) | See the C4 rows; attribution in About. Ships since 2026-11-13. |
| Neural context model (`CursiveKeyboard/SwipeModels/CursiveContext.mlpackage`, `CursiveContext-vocab.txt`, and `CursiveContext-vocab.cvoc`, gitignored, compiled into the keyboard) | Installed by `scripts/fetch-models.sh` from the GitHub release files, or built by `scripts/export-cursive-context.sh` from a checkpoint trained in `training/` (`lm_train.py`) | Cursive's own weights (Apache-2.0 like the repo; user, 2026-11-27), derived from C4 (ODC-By 1.0) | Trained only on the pinned C4 shards (contamination-filtered); never on FUTO's models or their outputs. Its vocabulary is words of our dictionary ranked by C4 counts. Same C4 notice and About row as the n-gram table. Added 2026-11-24, for 0.5 (`CursiveContext-vocab.cvoc` added 2026-12-13, for 0.6). |

## Formerly shipped, removed 2026-11-13 (FUTO's models and ExecuTorch; were fetched by `scripts/fetch-swipe-deps.sh`, in git history)

Cursive's own models replaced these. Nothing below is in the app any more; kept for the record.
Not committed; the script downloads them pinned by version and SHA-256. First downloaded 2026-11-10 with the user's OK. All ship in the app (models in the keyboard, the runtime linked into `CursiveKeyboardKit`), and each has an entry in the app's About screen (`Cursive/Acknowledgements.swift`). The license texts of the code inside ExecuTorch's binaries are fetched by the same script into `ThirdParty/Licenses/` (pinned per commit, 2026-11-11); which libraries are inside was found from the binaries' symbols, so recheck when the ExecuTorch version changes.
| Item | Where | License | Notes |
|---|---|---|---|
| FUTO Swipe encoder `honorable_sturgeon` (`model_fp32.pte`, Hugging Face `futo-org/futo-swipe`) | `CursiveKeyboard/SwipeModels/` (license text alongside as `FUTO-Model-Weights-License.md`) | FUTO Model Weights License 1.0 | "Powered by "FUTO Swipe" technology" is shown in the app's About screen. Keep notices; pass the license on with derivatives. Models trained on FUTO model outputs are derivatives too, so our own encoder must not be distilled from it. Not FOSS, hence the plan to train our own (`docs/training-plan.md`). |
| FUTO Swipe context language model `chosen_planarian` (`context_lm.pte` + `vocab.txt`, same repo and revision) | `CursiveKeyboard/SwipeModels/` as `chosen_planarian_context_lm.pte`, `chosen_planarian_vocab.txt` | FUTO Model Weights License 1.0 | Same attribution as the encoder. Added 2026-11-10. |
| ExecuTorch 1.6.0 runtime (`executorch`, `backend_xnnpack`, `kernels_optimized` xcframeworks) | `ThirdParty/ExecuTorch/` | BSD 3-clause form (© Meta and others) | Prebuilt binaries from the official SwiftPM package; no license files inside, so the texts come from each project's repository at the commit ExecuTorch 1.6.0 uses. |
| PyTorch `c10` headers (copied into ExecuTorch's runtime) | same | BSD 3-clause form (PyTorch license, © Facebook and others) | License text from PyTorch v2.15.0. |
| FlatBuffers (reads `.pte` files; in `executorch` and `backend_xnnpack`) | same | Apache-2.0 | No NOTICE file upstream. |
| FP16 (half-precision conversion, used by XNNPACK) | same | MIT (© Facebook, Georgia Tech, Google) | |
| pocketfft (FFT in `kernels_optimized`) | same | BSD 3-clause form (© Max-Planck-Society) | |
| XNNPACK (inside `backend_xnnpack`) | same | BSD 3-clause form (© Facebook, Google) | |
| KleidiAI (`kleidiai` xcframework, Arm) | same | Apache-2.0 (some files BSD-3-Clause) | No NOTICE file upstream; the About entry carries Arm's copyright line. |
| pthreadpool and cpuinfo (`threadpool` xcframework and inside the backend) | same | BSD 2-clause form (© Google, Facebook, Georgia Tech, M. Dukhan) | |

## Dictionary data (gitignored, built by `scripts/fetch-dictionary.sh`)
Not committed; the script fetches pinned sources and builds `ThirdParty/Dictionary/en-US.tsv` with the license notices next to it. First fetched 2026-11-10 with the user's OK. Ships in the keyboard as the compiled `en-US.lexicon`; all three notices are in the app's About screen. Chosen for App Store compatibility: no share-alike or non-commercial terms.
| Item | Where | License | Notes |
|---|---|---|---|
| SCOWL v2 / English Speller Database (github.com/en-wl/wordlist, commit `1e5b7d3a…`) | Word list; notice as `ThirdParty/Dictionary/SCOWL-Copyright.txt` | MIT-like (© 2000–2026 Kevin Atkinson; AU notice © 2016 Benjamin Titze; sources mostly public domain) | Generated lists for bundled `en-US` (`A`) and optional `en-GB` (`B`), `en-CA` (`C`), and `en-AU` (`D`) packs use sizes ≤ 80; sizes > 80 would add the UKACD notice. `SCOWL-Copyright.txt` bundled in the app includes both Kevin Atkinson's notice and Benjamin Titze's `=== AU` notice. Built with SCOWL's own Python tooling at development time. |
| C4 (allenai/c4 on Hugging Face, `en` variant, revision `1588ec45…`, shards 00000–00003 of 1024) | Weights for words with apostrophes, the hyphenated words with their weights (about 1,070 made only of common SCOWL words; counts scaled to Ngram units), and since 2026-11-24 the web words: about 2,300 everyday words SCOWL lacks or has only at size 80 ("spacebar", "unfollow"), filtered and reviewed (`build_wordlist.py`, `web_rows`); notice as `ThirdParty/Dictionary/C4-NOTICE.txt` | ODC-By 1.0 (Allen Institute for AI); the underlying text is from Common Crawl, under its terms of use | Attribution required. Only word counts are kept; the ~1.3 GB of shards are streamed and verified against Hugging Face's SHA-256s, never stored. Also the source of the experimental context model `CursiveKeyboard/Lexicon/en-US.ngram` (built by `scripts/build-context-ngrams.sh` from the shards pinned in `training/c4-shards.txt`, contamination-filtered; only pruned word-pair and triple scores are kept), bundled in the keyboard; same notice and About row. |
| FineWeb & FineWeb-2 (`HuggingFaceFW/fineweb` rev `9bb295dd…`, `HuggingFaceFW/fineweb-2` rev `af9c1333…`) | Optional language pack `CNG3` v5 4-gram tables and `256×4` per-language neural context models (including TLD-filtered `.uk`/`.ca`/`.au` regional English and `.ca` French); notice as `ThirdParty/Dictionary/FineWeb-NOTICE.txt` | ODC-By 1.0 (Hugging Face); underlying text from Common Crawl, under its terms of use | Attribution required. Parquet shards are streamed, SHA-256 recorded per pack, and deleted immediately after counting/tokenization. No share-alike or non-commercial sources. |
| Google Books Ngram Viewer dataset, version 20200217, English 1-grams | Word weights (counts 2000–2019), including the abbreviations with periods from Cursive's own list (`scripts/dictionary/abbreviations.txt`); notice as `ThirdParty/Dictionary/GoogleBooksNgram-NOTICE.txt` | CC BY 3.0 Unported (© Google) | Attribution required, with an indication of changes. Raw shards (~6.5 GB) are streamed and reduced, never stored. Google publishes no checksums; the script pins SHA-256s recorded on first fetch. |
| Optional language packs (61 Apple-hosted Managed Background Assets `.aar` packs across 10 scripts; built by `scripts/build-language-packs.sh`) | Regional English (`en-GB`, `en-CA`, `en-AU`: `SCOWL v2` `B`/`C`/`D` + cached Google Books Ngram / C4 counts + `allenai/c4` `en` shard `00000` of 1024), 37 Latin packs (`es`, `fr-FR`, `fr-CA`, `de`, `pt`, `it`, `nl`, `tr`, `pl`, `sv`, `no`, `da`, `fi`, `cs`, `sk`, `hu`, `ro`, `ca`, `id`, `vi`, `ms`, `sl`, `lt`, `lv`, `et`, `is`, `sq`, `eu`, `gl`, `cy`, `ga`, `mt`, `af`, `sw`, `fil`, `az`, `uz`), 10 Cyrillic packs (`ru`, `kk`, `uk`, `bg`, `be`, `sr`, `mk`, `ky`, `mn`, `tg`), 3 non-Latin LTR alphabetic packs (`el`, `hy`, `ka`), 4 RTL abjad packs (`ar`, `he` via `c4-iw`, `fa`, `ur`), Korean Hangul (`ko`), Simplified & Traditional Chinese (`zh-Hans`, `zh-Hant`), and Japanese (`ja`), derived from pinned `allenai/c4` multilingual `00000` shards (revision `1588ec45…`, SHA-256 verified in `scripts/build-language-packs.sh`) plus the permissive dictionaries below | SCOWL license (MIT-like; AU notice included), CC BY 3.0 (Google Books Ngram), ODC-By 1.0 (C4 / Common Crawl terms), Apache-2.0 / MIT / Unicode v3 (Chinese), BSD 3-Clause / IPAdic (Japanese) | Strict on-demand Apple-hosted packs; never downloaded automatically. No GPL or CC BY-NC sources. |

## Emoji data (gitignored, built by `scripts/fetch-emoji.sh`)
Not committed; the script fetches the pinned files into `ThirdParty/Emoji/` and builds the keyboard's `CursiveKeyboard/Emoji/Emoji.tsv` (each emoji's category, name, search words and skin-tone variants). Added 2026-11-19 for the emoji picker (user). Both ship in the keyboard; the Unicode License v3 asks that its notice go with copies, so it's in the app's About screen.
| Item | Where | License | Notes |
|---|---|---|---|
| Unicode `emoji-test.txt`, Emoji 16.0 (unicode.org/Public/emoji/16.0/, SHA-256 `24f0c534…`) | The emoji, their order, groups and skin-tone variants | Unicode License v3 (© Unicode, Inc.); text as `ThirdParty/Emoji/Unicode-LICENSE.txt` | Permissive (MIT-like); App Store compatible. |
| CLDR 46 English annotations (github.com/unicode-org/cldr-json tag `46.0.0`: `annotations/en`, `annotationsDerived/en`) | Emoji names and search keywords | Unicode License v3 (cldr-json's `LICENSE`, SHA-256 `220ba0e1…`) | As above. |

## Offensive words list (gitignored, built by `scripts/fetch-offensive-words.sh`)
Not committed; the script fetches the pinned files into `ThirdParty/OffensiveWords/` and builds the keyboard's `CursiveKeyboard/OffensiveWords/OffensiveWords.tsv`, the words Learning → Offensive words suggests less. Added 2026-11-20 (user). Ships in the keyboard; CC BY 4.0 attribution (creator, copyright, the list's address, the license, and our changes) is in the app's About screen.
| Item | Where | License | Notes |
|---|---|---|---|
| "List of Dirty, Naughty, Obscene, and Otherwise Bad Words" (`en`, plus `ar`, `cs`, `da`, `de`, `es`, `fa`, `fi`, `fil`, `fr`, `hu`, `it`, `ja`, `ko`, `nl`, `no`, `pl`, `pt`, `ru`, `sv`, `tr`, `zh`; © 2012–2020 Shutterstock, Inc.), github.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words commit `5faf2ba4…` (all 22 file SHA-256s pinned in `scripts/fetch-offensive-words.sh`) | Bundled `OffensiveWords.tsv` (`en`) and `OffensiveWords-<scope>.tsv` (22 non-English scopes, including `zh-Hans`, OpenCC-converted `zh-Hant`, and `ja`) for the "profanity" level, plus slur hashes (`slurs.sha256` and `slurs-multilang.sha256`) | CC BY 4.0; text as `ThirdParty/OffensiveWords/LDNOOBW-LICENSE.txt` (upstream `LICENSE`, SHA-256 `55bfbc17…`) | Permissive with attribution; App Store compatible. Changed (as CC BY asks us to say): only single words (English filtered to the dictionary), sorted into slurs and profanity, everyday and medical words left out (`scripts/offensive/everyday.txt`, `scripts/offensive/everyday-zh-Hans.txt`, `scripts/offensive/everyday-zh-Hant.txt`, and `scripts/offensive/everyday-ja.txt` after auditing `zh` and `ja` for non-profane words and confirming no political terms), `zh-Hant` converted via OpenCC `STCharacters.txt` (Apache-2.0), and hashed slurs added (`scripts/offensive/slurs.sha256`, `scripts/offensive/slurs-multilang.sha256`, Apache-2.0). |

## Simplified & Traditional Chinese language packs (optional Apple-hosted `.aar`; built by `scripts/build-language-packs.sh --lang zh-Hans|zh-Hant`)
All sources are strictly permissive and pinned by commit and SHA-256 in `scripts/build-language-packs.sh` and `scripts/fetch-dictionary.sh`. **Excluded:** `cc_cedict.txt` (CC BY-SA 4.0), `large_pinyin.txt`, and `zdic` / `zdic_*.txt` files are never downloaded or used.
| Item | Where | License | Notes |
|---|---|---|---|
| `allenai/c4` `zh` (`multilingual/c4-zh.tfrecord-00000-of-01024.json.gz`, commit `1588ec45…`, SHA-256 `b58e2bfa…`) | Offline corpus in `ThirdParty/LanguagePacks/cache/` (builds `lang-zh-hans.aar` and `lang-zh-hant.aar`) | ODC-By 1.0 (plus Common Crawl terms of use) | Global Chinese web text (Mainland, TW, HK, SG, diaspora). `zh-Hans` converts Traditional pages to Simplified via OpenCC; `zh-Hant` keeps native Traditional pages intact with 3× weight and converts Simplified pages via OpenCC S→T/TW. |
| BYVoid/OpenCC `TSCharacters.txt`, `TSPhrases.txt`, `STCharacters.txt`, `STPhrases.txt`, `TWPhrases.txt`, `TWVariants.txt`, `TWVariantsPhrases.txt` (commit `553a8971…`) | Offline pack builder & `fetch-offensive-words.sh`; license text copied to `Licenses/OpenCC-LICENSE.txt` (SHA-256 `b534e465…`) | Apache-2.0 | Bidirectional T↔S and Taiwan variant/phrase tables applied to `c4-zh`, seed dictionaries, and `OffensiveWords-zh-Hant.tsv`. |
| `mozillazg/pinyin-data` (`kMandarin_8105.txt`, `kMandarin.txt`, `kTGHZ2013.txt`, `kHanyuPinyin.txt`, `overwrite.txt`; commit `5294a278…`) | Offline pack builder; license text copied to `Licenses/PinyinData-LICENSE.txt` (SHA-256 `9c048697…`) | MIT / Unicode License v3 | Unihan-derived single-character readings and MIT overrides only. `cc_cedict.txt` and `zdic.txt` excluded. |
| `mozillazg/phrase-pinyin-data` (`pinyin.txt` only; commit `99b9fa87…`) | Offline pack builder; license text copied to `Licenses/PhrasePinyinData-LICENSE.txt` (SHA-256 `89ac55df…`) | MIT | Disambiguated phrase readings only. `large_pinyin.txt`, `cc_cedict.txt`, and `zdic_*.txt` excluded. |
| `fxsjy/jieba` (`jieba/dict.txt`; commit `67fa2e36…`) | Offline pack builder; license text copied to `Licenses/Jieba-LICENSE.txt` (SHA-256 `18ba0984…`) | MIT | Base Chinese segmentation vocabulary, augmented by statistical PMI phrase discovery from OpenCC-normalized `c4-zh`. |

## Japanese language pack (optional Apple-hosted `.aar`; built by `scripts/build-language-packs.sh --lang ja`)
All sources are strictly permissive and pinned by commit and SHA-256 in `scripts/build-language-packs.sh` and `scripts/fetch-dictionary.sh`.
| Item | Where | License | Notes |
|---|---|---|---|
| `allenai/c4` `ja` (`multilingual/c4-ja.tfrecord-00000-of-01024.json.gz`, commit `1588ec45…`, SHA-256 `fd25c276…`) | Offline corpus in `ThirdParty/LanguagePacks/cache/` (builds `lang-ja.aar`) | ODC-By 1.0 (plus Common Crawl terms of use) | Modern Japanese web text used for unigram frequency weighting, Katakana loanwords, and `CNG3` v4 bigram/trigram context probabilities. |
| `google/mozc` OSS dictionary (`src/data/dictionary_oss/dictionary00.txt`–`dictionary09.txt` and `connection_single_column.txt`, commit `83e3c2bc…`, all 11 SHA-256s pinned in `scripts/build-language-packs.sh`) | Offline pack builder; license texts copied to `Licenses/Mozc-LICENSE.txt` (SHA-256 `44cdd923…`) and `Licenses/Mozc-Dictionary-README.txt` (SHA-256 `6b1de66b…`) | BSD 3-Clause / IPAdic (NAIST, ICOT Free Software, Public Domain Okinawa Dictionary) | Kana-Kanji reading/surface/cost dictionary and quantized POS connection matrix (`ja.conn`) mapped to canonical Hepburn keys matching `JapaneseRomajiConverter.hiraganaToKey`. |

## Thai language pack (optional Apple-hosted `.aar`; built by `scripts/build-language-packs.sh --lang th`)
All sources are strictly permissive and pinned by commit and SHA-256 in `scripts/build-language-packs.sh` and `scripts/fetch-dictionary.sh`.
| Item | Where | License | Notes |
|---|---|---|---|
| `allenai/c4` `th` (`multilingual/c4-th.tfrecord-00000-of-01024.json.gz`, commit `1588ec45…`, SHA-256 `90b1c5f2…`) | Offline corpus in `ThirdParty/LanguagePacks/cache/` (builds `lang-th.aar`) | ODC-By 1.0 (plus Common Crawl terms of use) | Modern Thai web text segmented in two passes to estimate unigram weights, discover high-PMI compounds, and count `CNG3` v4 bigram/trigram context probabilities. |
| `unicode-org/icu` `thaidict.txt` (`icu4c/source/data/brkitr/dictionaries/thaidict.txt`, commit `37111b82…`, SHA-256 `3166abde…`) | Offline pack builder; license copied to `Licenses/ICU-LICENSE.txt` (SHA-256 `e0982766…`) | Unicode License v3 | Base Thai word-break dictionary (`26,383` entries) used for offline DP segmentation in `scripts/dictionary/build_thai_pack.py`. |

## Training data (gitignored, fetched by `training/fetch-training-data.sh`; never in the app)

| Item | Where | License | Notes |
|---|---|---|---|
| FUTO swipe dataset `futo-org/swipe.futo.org` (Hugging Face, revision `d71bf5fd…`): swipe-1 train/dev/test, swipe-2…5, `swipe-5/layouts/*.json` | `training/data/swipe.futo.org/` (license text alongside as `LICENSE`) | MIT (© 2025 FUTO) | Training and evaluation only. Large files checked against Hugging Face's SHA-256s, small ones against SHA-256s recorded on the first fetch (2026-11-12). Layout geometry for KASROZ / ClearFlow comes from here too (see "Planned"). Credit the dataset in Acknowledgements when our weights ship. Added 2026-11-12. |

## Used by the app but not in the repo
| Item | Where used | Terms | Notes |
|---|---|---|---|
| SF Symbols (`shift`, `shift.fill`, `capslock.fill`, `delete.left`, `globe`) | Keyboard key caps | Apple SF Symbols license (part of the Xcode/SDK agreement) | Loaded by name from the OS, not bundled. Allowed in apps on Apple platforms; not allowed in app icons or logos (we don't). |
| iOS SDK frameworks (UIKit, SwiftUI, CoreText, …) | Everywhere | Xcode and Apple SDKs Agreement | System frameworks, not redistributed. |

## Build and design tools (not distributed)
| Tool | License | Notes |
|---|---|---|
| SwiftFormat | MIT | Via `Brewfile` |
| SwiftLint | MIT | Via `Brewfile` |
| xcbeautify | MIT | Via `Brewfile` |
| Icon Composer / `ictool` | Xcode and Apple SDKs Agreement | Used to author and preview `AppIcon.icon` |
| PyJWT (with cryptography, cffi, pycparser) | MIT (PyJWT); Apache-2.0 or BSD (cryptography); MIT-0 / BSD (cffi, pycparser) | `scripts/asc.py` only (App Store Connect API), fetched by `uv run --with` at run time |
| uv | MIT or Apache-2.0 | Python environments for `training/` (`training/pyproject.toml`, `uv.lock`) |
| Python 3.12 | PSF License | `training/` only, installed by uv |
| PyTorch 2.14.1 (and its dependencies: filelock, fsspec, Jinja2, MarkupSafe, mpmath, networkx, sympy, typing-extensions, setuptools) | BSD 3-clause form (PyTorch); others MIT / BSD / PSF / Apache-2.0 | `training/` only; ROCm build plus `triton-rocm` (MIT) on Linux |
| NumPy | BSD 3-clause | `training/` only |
| coremltools 9 (and its dependencies: protobuf, PyYAML, pyaml, tqdm, attrs, cattrs, sympy, packaging) | BSD 3-clause (Apple); others BSD / MIT / Apache-2.0 / MPL-2.0 (tqdm) | `training/` only: Core ML export (`cursive_train.export_coreml`); nothing of it ships in the app |
| C4 (`allenai/c4` `en`, 64 shards pinned in `training/c4-shards.txt`) | ODC-By 1.0 (Allen Institute for AI); text from Common Crawl, under its terms of use | Counts for the n-gram context model; the built table ships in the keyboard (see the C4 row above) |
| Tatoeba English sentences (`downloads.tatoeba.org/exports/per_language/eng/eng_sentences.tsv.bz2`, export of 2026-11-07, SHA-256 pinned in `training/cursive_train/ngrams.py`) | CC BY 2.0 FR (some sentences also CC0; the Tanaka Corpus part is public domain) | `training/` only: an experimental conversational source for the n-gram context model; not bundled. If a table built with it ships: attribution to Tatoeba with a link and the license, in About. |
| Enron Mobile Email Dataset (Vertanen & Kristensson, MobileHCI 2011; keithv.com/software/enronmobile, `enronmobile.zip` SHA-256 pinned in `training/fetch-conversational-eval.sh`) | None stated (sentences from the public Enron email corpus) | `training/` only: test text for `cursive_train.conversation_eval`; never trained on, never in the app (user OK, 2026-11-26). |
| Taskmaster-1 self-dialogs (Google, github.com/google-research-datasets/Taskmaster, `TM-1-2019/self-dialogs.json`, SHA-256 pinned in `training/fetch-conversational-eval.sh`) | CC BY 4.0 (Byrne et al., Google LLC) | `training/` only: test text for `cursive_train.conversation_eval`; not trained on, not in the app. |
| Vertanen & Kristensson mobile-text language model, 64K words, 3-gram, small (`lm_mobile_word_3gram_small.arpa.gz`, Michigan Tech Digital Commons `mobiletext/2`, SHA-256 checked by `training/fetch-conversational-eval.sh`; downloaded by hand, the host refuses scripts) | CC BY 4.0 | `training/` only: a comparison model in `cursive_train.conversation_eval`; not in the app. |
| Hugging Face `transformers` and OpenAI's GPT-2 small weights (`gpt2`), run with `uv run --with transformers` | Apache-2.0; GPT-2 weights MIT | `training/` only: a reference model in `cursive_train.conversation_eval`; not a project dependency, nothing ships. |
| pytest (with iniconfig, packaging, pluggy, Pygments) | MIT; packaging Apache-2.0 or BSD; Pygments BSD 2-clause | `training/` tests |

## Planned (not added yet)
Track these here when they land; details are in `docs/design-notes.md`.
| Item | License | Implications |
|---|---|---|
| FUTO `swipe-negatives` dataset (Hugging Face) | Apache-2.0 | For training only (optional decoder / scoring head); not shipped. Noted 2026-11-11. |
| Layout geometry `swipe-5/layouts/*.json` (part of `swipe.futo.org`) | MIT | Key positions for ClearFlow / KASROZ. ClearFlow's site says the layout is public domain, free for any keyboard (checked 2026-11-11); credit it anyway. KASROZ is FUTO's, published here under MIT. |
| FUTO `swipe-library` | GPL | **Avoid**; we write our own beam search. |
| Wiktionary data via Kaikki/wiktextract | CC BY-SA | **Allowed as a bundled data file** since 2026-11-12 (separate file, released CC BY-SA, attributed in-app, published unencrypted). Not used yet. Users may also import such lists from Files. |
| wordfreq data, OpenSubtitles frequency lists | CC BY-SA 4.0 | Ruled out 2026-11-10; **allowed as a bundled data file** since 2026-11-12 under the same conditions. Not used yet. |
| Leipzig Corpora Collection (older releases) | CC BY-NC | **Ruled out for bundling** (non-commercial), 2026-11-10. Newer Leipzig downloads are CC BY and are listed in `docs/dictionaries.md` only for optional user import from Files (never bundled). |
| Open American National Corpus (OANC) | End-user license (research-oriented, non-transferable, indemnity) | **Ruled out**, 2026-11-10: the site says "unrestricted", but the license shipped with the data is an LDC-style end-user agreement. |
| KeyboardKit (if used) | MIT | Ships in app; include notice. |

## When something ships in the app
If an item's license requires attribution in the distributed app (OFL if a font is bundled, BSD/MIT notices, FUTO model attribution, SCOWL, Google Books Ngram and C4 notices), it also needs an entry in the app's **About** screen: a row in `Cursive/Acknowledgements.swift`, its license text fetched by a script, and a `copy` line in the app target's "About: build info and license notices" build phase, which copies the texts into the bundle (and warns when one is missing).

## Keyboard layouts (letter arrangements, written into the code; added 2026-11-13)

| Layout | Source | Terms | Credit |
|---|---|---|---|
| KASROZ | FUTO, `swipe-5/layouts/kasroz.json` in the MIT swipe dataset (above) | MIT (dataset); no separate statement for the arrangement | "KASROZ layout by FUTO" in About |
| ClearFlow | `swipe-5/layouts/clearflow.json`; the layout's site | Public domain, free for any keyboard (its site) | In About |
| Dvorak | August Dvorak and William Dealey, 1936 (mobile form) | Long public; arrangements aren't copyrightable | In About |
| Colemak | Shai Coleman, colemak.com | Public domain | In About |
| Colemak-DH | Colemak Mod-DH, Steve P, colemakmods.github.io/mod-dh | Public domain (CC0) | In About (encouraged, not required) |
| Workman | OJ Bucao, github.com/workman-layout/Workman `LICENSE` | Free to use and implement; asks for attribution to OJ Bucao with workmanlayout.org; reserves the name "Workman" | "Workman keyboard layout originally proposed by OJ Bucao (workmanlayout.org)" in About |
| BÉPO | AFNOR NF Z71-300 / bepo.fr (mobile form) | Public standard; arrangements aren't copyrightable | In About |
| Neo 2 | neo-layout.org (mobile form) | Public layout; arrangements aren't copyrightable | In About |
| Nativo | Ari Caldeira, XKB `pt(nativo)` (mobile form) | Free to use; arrangements aren't copyrightable | In About |
