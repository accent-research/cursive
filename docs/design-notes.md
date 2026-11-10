# Cursive — design notes (2026-11-09)

## Name
**Cursive** — swiping is handwriting on glass. Repo: private self-hosted GitLab for now (the remote URL lives only in local git config, not in the repo). Local checkout: `~/the folder sync/Documents/Projects/apple-dev/cursive`.

## Goal
Personal-use iOS swipe-to-text keyboard for an iPhone 14 Pro Max. Zero telemetry. Uncensored vocabulary (Apple's keyboard filters some words/combinations; that was a motivator).

## Decisions so far
- **Full Access stays OFF.** iOS then blocks network access for the keyboard extension and blocks writes to the shared App Group container. That gives an OS-enforced "keyboard can't phone home" guarantee. Accept losing haptics (custom haptics require Full Access).
- **Distribution:** enrolled in the paid Apple Developer Program (1-year provisioning instead of 7-day free sideload). Personal use only for now.
- **Swipe engine plan:**
  1. Start with FUTO Swipe models plus our own permissively licensed dictionary-constrained beam search (avoids FUTO's GPL `swipe-library`).
  2. Log the user's own swipes on-device from day one as a personal test set.
  3. Train our own encoder on FUTO's MIT-licensed 1M-swipe dataset plus synthetic swipes (smooth curves between key centers plus noise); switch once it matches FUTO on the personal test set. Then Cursive can be fully FOSS.
- **FUTO Swipe details:**
  - Models: encoder (~635K params, layout-agnostic, CTC), QWERTY decoder (~300K), context LM (~1.5M, ~6.25 MB). ExecuTorch `.pte` format → needs ExecuTorch runtime built for iOS. Architecture described in arXiv 2606.25247.
  - `swipe-library` (C++ inference + beam search): GPL. Models: FUTO Model Weights License (attribution required). Dataset: MIT.
  - Most residual swipe errors are out-of-vocabulary words → a personal dictionary is the biggest accuracy win.
  - Keyboard extensions have a tight memory limit; FUTO models are small enough.
- **Fallback engine idea:** simple SHARK2-style shape matcher over a word list (faster to build, lower accuracy).
- **UI scaffold option:** KeyboardKit (MIT; swipe/autocorrect are Pro-only, so we'd add our own).

## Learning feature design (conservative)
- Learn only words tapped from suggestions or seen N times; never learn tokens containing digits.
- Skip learning in sensitive fields (see private mode in `requirements.md`).
- Store in the extension's own container; `isExcludedFromBackup = true`; file protection `completeUntilFirstUserAuthentication`.
- Editor to view/delete/clear learned words; global "learn nothing" toggle; decay of unused words.
- No model fine-tuning; user dictionary + unigram/bigram frequency boosts only.

## License notes
- Apple Developer Program License Agreement §3.3: keyboard extensions must work without network access; keystroke logging must be disclosed and used only for keyboard function.
- Apple can revoke certificates at will; either party can terminate with 30 days' notice; $50 liability cap; developer indemnifies Apple.
- Xcode agreement §2.2.B: personal, non-commercial sideloading explicitly allowed; any breach terminates automatically; provisioning collects Apple Account, Mac hardware ID, device UDIDs.
- Avoid beta iOS on the daily phone (diagnostics collection + confidentiality terms).

- See `LICENSES.md` for the full inventory.
- **Great Vibes** font (SIL OFL 1.1, © 2010 The Great Vibes Pro Project Authors), added 2026-11-09 in `Design/Fonts/GreatVibes/` with its `OFL.txt`. Used only to generate the app icon's C as vector outlines; not shipped in the app.

## Verification ideas
- `rvictl -s <UDID>` on the Mac to mirror iPhone traffic; confirm zero traffic from the keyboard/container while typing.
- Settings → Privacy & Security → Analytics & Improvements → turn off "Share with App Developers".

## Next steps
1. ~~Xcode project: container app + Custom Keyboard Extension target, `RequestsOpenAccess = NO`.~~ Done 2026-11-09 (`Cursive.xcodeproj` at the repo root).
2. ~~Verify on device what the extension can read from the shared App Group container without Full Access.~~ Done 2026-11-09: read works, write doesn't. See the architecture section in `requirements.md`. Probe removed 2026-11-09.
3. ~~Settings path app → keyboard.~~ Done 2026-11-09 for key repeat: `Shared/KeyboardSettings.swift` (part of `CursiveKeyboardKit`) in the App Group defaults; app writes, keyboard reads in `viewWillAppear`. Add new settings (theme, etc.) as fields there.
4. Tap-only keyboard working on device (works in simulator 2026-11-09), with the in-keyboard settings panel skeleton.
5. Swipe path capture → FUTO models via ExecuTorch + our own beam search.
6. ~~Long-press behaviour.~~ Done 2026-11-09: word delete on held backspace, character pop-ups, space-bar cursor (see `requirements.md` → Long press).
7. Suggestions bar, spacing/punctuation/capitalization, personal dictionary, private mode, themes.

## Tooling
Claude Code on the Mac with Xcode's MCP bridge:
Configured in the repo's `.mcp.json` (Claude Code asks you to approve it on first run). Enable external agents in Xcode → Settings → Intelligence first.

Signing: the Team ID is `DEVELOPMENT_TEAM` in the project file, set the normal way (Xcode's Signing & Capabilities tab).

Code layout: `CursiveKeyboardKit` is an extension-safe framework (embedded in the app, linked by the keyboard) holding the keyboard's views, layout, touch handling, settings and timing (`CursiveKeyboardKit/` plus `Shared/`). The keyboard target keeps only `KeyboardViewController` (text-proxy logic) and `KeyboardInputView`. `Shared/` is also compiled straight into `CursiveUITests`. Public API is marked `public`; tests use `@testable import CursiveKeyboardKit`.

Tests: the **Cursive** scheme's test action runs only `CursiveTests` (seconds); the slow UI tests have their own **CursiveUITests** scheme (several minutes). Builds and device installs never run tests. Run the UI tests after touching touch handling, repeat timing or key geometry, and quit any copy of the app you launched by hand first (otherwise the first test fails to terminate it). `CursiveTests` (Swift Testing, hosted in the app) checks every setting at its extremes, storage round trips, the backspace timing math, and the keyboard's geometry (`KeyboardLayoutTests`: real `KeyboardView` laid out at 375/430 pt portrait and 812/932 pt landscape; keys in bounds and not overlapping, 123/#+= third row lined up with shift, key heights, pop-ups inside the headroom). `CursiveUITests` (XCTest) drives the real keyboard in the **iPhone 14 Pro Max** simulator and measures repeat rates, word delete, hold time and cursor speed against what the settings ask for; key positions are hard-coded for that screen, Cursive must be the selected keyboard, and the software keyboard must be showing. The app's debug-only `UITestHook` takes settings and text from launch arguments (`-CursiveUITest YES -keyRepeatRate 40 …`). Check the run destination before running UI tests: adding targets reset it to another simulator once. Measurements are logged as "Measured: …" activities and `CURSIVE-MEASURE` console lines.

Formatting/linting: `swiftformat .`, `swiftlint`; pipe builds through `xcbeautify`. Install with `brew bundle` (see `Brewfile`). Consider `brew analytics off` (Homebrew sends anonymous install analytics by default).
