# Licenses and third-party material

The single list of everything in this repo, or used to build it, that isn't original Cursive code. Add a row **before** adding a dependency, model, word list, font or other asset (see the license rules in `CLAUDE.md`).

## Cursive itself
- **Code, docs and original artwork (including the app icon):** Apache License 2.0, see `LICENSE`. Third-party items below keep their own licenses.
- **Xcode template code:** `Cursive/CursiveApp.swift` started as an Xcode template stub. Apple places no restrictions on template-generated code.

## In the repo
| Item | Where | License | License text | Ships in app? | Added |
|---|---|---|---|---|---|
| Great Vibes font (© 2010 The Great Vibes Pro Project Authors) | `Design/Fonts/GreatVibes/` | SIL OFL 1.1 | `Design/Fonts/GreatVibes/OFL.txt` | No, only used to generate the icon | 2026-11-09 |
| App icon "C" outline (generated from Great Vibes) | `Cursive/AppIcon.icon/Assets/C.svg` | Apache-2.0 (Cursive's own). Artwork made with an OFL font isn't "Font Software" under the OFL, so the OFL doesn't apply to it. | — | Yes (icon) | 2026-11-09 |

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
| FUTO Swipe models (`.pte`) | FUTO Model Weights License | Attribution required; needs an in-app acknowledgements screen. Not FOSS, which is the reason for the plan to train our own encoder. |
| FUTO swipe dataset | MIT | For training only; not shipped. |
| FUTO `swipe-library` | GPL | **Avoid**; we write our own beam search. |
| ExecuTorch runtime | BSD-3-Clause | Ships in the app; include its notice in acknowledgements. |
| SCOWL word lists | MIT-like (SCOWL license) | Ships in dictionary packs; include notice. |
| Wiktionary data via Kaikki/wiktextract | CC BY-SA | **Ask first** (share-alike). Applies to derived word lists; attribution required. |
| Google Books Ngram / wordfreq / OpenSubtitles-derived frequencies | CC BY / varies | Check each source before use. |
| KeyboardKit (if used) | MIT | Ships in app; include notice. |

## When something ships in the app
If an item's license requires attribution in the distributed app (OFL if a font is bundled, BSD/MIT notices, FUTO model attribution, CC BY-SA), it also needs an entry in an in-app **Acknowledgements** screen. That screen doesn't exist yet; nothing shipped today requires one.
