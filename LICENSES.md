# Licenses and third-party material

The single list of everything in this repo, or used to build it, that isn't original Cursive code. Add a row **before** adding a dependency, model, word list, font or other asset (see the license rules in `CLAUDE.md`).

## Cursive itself
- **Code, docs and original artwork (including the app icon):** Apache License 2.0, see `LICENSE` and `NOTICE`. Third-party items below keep their own licenses.
- **Xcode template code:** `Cursive/CursiveApp.swift` started as an Xcode template stub. Apple places no restrictions on template-generated code.

## In the repo
| Item | Where | License | License text | Ships in app? | Added |
|---|---|---|---|---|---|
| Great Vibes font (© 2010 The Great Vibes Pro Project Authors) | `Design/Fonts/GreatVibes/` | SIL OFL 1.1 | `Design/Fonts/GreatVibes/OFL.txt` | No, only used to generate the icon | 2026-11-09 |
| App icon "C" outline (generated from Great Vibes) | `Cursive/AppIcon.icon/Assets/C.svg` | Apache-2.0 (Cursive's own). Artwork made with an OFL font isn't "Font Software" under the OFL, so the OFL doesn't apply to it. | — | Yes (icon) | 2026-11-09 |

## Fetched at development time (gitignored, see `scripts/fetch-swipe-deps.sh`)
Not committed; the script downloads them pinned by version and SHA-256. First downloaded 2026-11-10 with the user's OK. Not shipped yet; before anything ships, add an in-app Acknowledgements screen with every notice below.
| Item | Where | License | Notes |
|---|---|---|---|
| FUTO Swipe encoder `honorable_sturgeon` (`model_fp32.pte`, Hugging Face `futo-org/futo-swipe`) | `CursiveKeyboard/SwipeModels/` (license text alongside as `FUTO-Model-Weights-License.md`) | FUTO Model Weights License 1.0 | Needs "powered by "FUTO Swipe" technology" shown in-app. |
| FUTO Swipe context language model `chosen_planarian` (`context_lm.pte` + `vocab.txt`, same repo and revision) | `CursiveKeyboard/SwipeModels/` as `chosen_planarian_context_lm.pte`, `chosen_planarian_vocab.txt` | FUTO Model Weights License 1.0 | Same attribution as the encoder. Added 2026-11-10. |
| ExecuTorch 1.6.0 runtime (`executorch`, `backend_xnnpack`, `kernels_optimized` xcframeworks) | `ThirdParty/ExecuTorch/` | BSD 3-clause form (© Meta and others) | Prebuilt binaries from the official SwiftPM package; no license files inside, so notices come from github.com/pytorch/executorch. |
| XNNPACK (inside `backend_xnnpack`) | same | BSD 3-clause form (© Facebook, Google) | |
| KleidiAI (`kleidiai` xcframework, Arm) | same | Apache-2.0 (some files BSD-3-Clause) | Apache-2.0: include the license and any NOTICE. |
| pthreadpool and cpuinfo (`threadpool` xcframework and inside the backend) | same | BSD 2-clause form (© Google, Facebook, Georgia Tech, M. Dukhan) | |

## Dictionary data (gitignored, built by `scripts/fetch-dictionary.sh`)
Not committed; the script fetches pinned sources and builds `ThirdParty/Dictionary/en-US.tsv` with the license notices next to it. First fetched 2026-11-10 with the user's OK. Not shipped yet; the bundled dictionary will need both notices in the Acknowledgements screen. Chosen for App Store compatibility: no share-alike or non-commercial terms.
| Item | Where | License | Notes |
|---|---|---|---|
| SCOWL v2 / English Speller Database (github.com/en-wl/wordlist, commit `1e5b7d3a…`) | Word list; notice as `ThirdParty/Dictionary/SCOWL-Copyright.txt` | MIT-like (© 2000–2026 Kevin Atkinson; sources mostly public domain) | Generated lists of size ≤ 80 without Australian spelling need only the first notice; sizes > 80 would add the UKACD notice, Australian spelling the AU notice. Built with SCOWL's own Python tooling at development time. |
| C4 (allenai/c4 on Hugging Face, `en` variant, revision `1588ec45…`, shards 00000–00003 of 1024) | Weights for words with apostrophes (counts scaled to Ngram units); notice as `ThirdParty/Dictionary/C4-NOTICE.txt` | ODC-By 1.0 (Allen Institute for AI); the underlying text is from Common Crawl, under its terms of use | Attribution required. Only word counts are kept; the ~1.3 GB of shards are streamed and verified against Hugging Face's SHA-256s, never stored. |
| Google Books Ngram Viewer dataset, version 20200217, English 1-grams | Word weights (counts 2000–2019); notice as `ThirdParty/Dictionary/GoogleBooksNgram-NOTICE.txt` | CC BY 3.0 Unported (© Google) | Attribution required, with an indication of changes. Raw shards (~6.5 GB) are streamed and reduced, never stored. Google publishes no checksums; the script pins SHA-256s recorded on first fetch. |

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

## Planned (not added yet)
Track these here when they land; details are in `docs/design-notes.md`.
| Item | License | Implications |
|---|---|---|
| FUTO Swipe models (`.pte`, Hugging Face `futo-org/futo-swipe`) | FUTO Model Weights License 1.0 | Must show "powered by "FUTO Swipe" technology" in-app; keep notices; pass the license on with derivatives. Models trained on FUTO model outputs are derivatives too, so our own encoder must not be distilled from it. Not FOSS, hence the plan to train our own. Checked 2026-11-10. |
| FUTO swipe dataset | MIT | For training only; not shipped. |
| FUTO `swipe-negatives` dataset (Hugging Face) | Apache-2.0 | For training only (optional decoder / scoring head); not shipped. Noted 2026-11-11. |
| Layout geometry `swipe-5/layouts/*.json` (part of `swipe.futo.org`) | MIT | Key positions for ClearFlow / KASROZ. ClearFlow's site says the layout is public domain, free for any keyboard (checked 2026-11-11); credit it anyway. KASROZ is FUTO's, published here under MIT. |
| FUTO `swipe-library` | GPL | **Avoid**; we write our own beam search. |
| ExecuTorch runtime | BSD-3-Clause | Ships in the app; include its notice in acknowledgements. |
| XNNPACK (via ExecuTorch's XNNPACK backend) | BSD 3-clause form (© Facebook, Google) | Ships in the app if that backend is used; include its notice. Check the ExecuTorch release for other bundled third-party code (pthreadpool, cpuinfo, flatbuffers, …) before shipping. |
| Wiktionary data via Kaikki/wiktextract | CC BY-SA | **Not bundled** (share-alike conflicts with App Store distribution). Users may import such lists themselves from Files; the app doesn't distribute them. |
| wordfreq data, OpenSubtitles frequency lists | CC BY-SA 4.0 | **Ruled out** for bundling (share-alike), 2026-11-10. |
| Leipzig Corpora Collection | CC BY-NC | **Ruled out** (non-commercial), 2026-11-10. |
| Open American National Corpus (OANC) | End-user license (research-oriented, non-transferable, indemnity) | **Ruled out**, 2026-11-10: the site says "unrestricted", but the license shipped with the data is an LDC-style end-user agreement. |
| KeyboardKit (if used) | MIT | Ships in app; include notice. |

## When something ships in the app
If an item's license requires attribution in the distributed app (OFL if a font is bundled, BSD/MIT notices, FUTO model attribution, SCOWL, Google Books Ngram and C4 notices), it also needs an entry in an in-app **Acknowledgements** screen. That screen doesn't exist yet; nothing shipped today requires one.
