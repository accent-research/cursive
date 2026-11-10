# Cursive — feature requirements (2026-11-09)

## Dictionaries
- Wide, permissively licensed base dictionary, including specialty terms/jargon and recent language.
- Dictionaries are versioned packs the user selects: keep a pinned version, or move to a newer one as language evolves.
- Candidate sources:
  - **SCOWL** (MIT-like): base word list in size tiers (35 small … 70 large, 80 huge, 95 "insane"). Includes some programmer slang. Updated rarely.
  - **Wiktionary via Kaikki/wiktextract** (CC BY-SA): broadest source for jargon, slang, and neologisms, with topic/register tags that can be used to build domain packs. Updated continuously. Share-alike applies to the derived word list (data), not the app code.
  - **Frequency/ranking data:** Google Books Ngram (CC BY, through 2019), OpenSubtitles-derived lists, wordfreq (frozen; data only through 2021 because AI-generated text polluted later web data). Recent words won't have good public frequency data, so rank them through personal usage.
  - **`UILexicon` (`requestSupplementaryLexicon`)**: the user's iOS text replacements and contact names, read on-device.
- Ship packs inside app updates, or import via Files. No network fetch, to keep zero telemetry.

## Personal dictionary and learning
- Type a word and tap a button to register it.
- Learning and word weighting are allowed, but all learned data must be visible and editable by the user.
- **Private mode** button: pauses learning and uses only the built-in dictionary.
- Enter/exit private mode automatically when the field signals it's sensitive (`textContentType` one-time code, credit card, username, password, email; keyboardType number/email/URL/phone). iOS already forces the system keyboard in secure password fields. iOS has no equivalent of Android's "no personalized learning" flag, so detection is limited to field types.

## Themes
- Editable color scheme, with common presets plus a color picker to save custom profiles.
- Default presets include **dark background with yellow text** (user's favorite). Others to consider: Light, Dark, Solarized Light/Dark, high contrast, Gruvbox, Nord, Dracula.

## Key repeat
- Holding a repeating key (backspace now; possibly others later) repeats it.
- **Delay before repeat** and **repeat rate** are both user-adjustable in the container app's settings (the keyboard reads them from the App Group).
- Defaults should feel snappy, quicker than the system keyboard. Starting point: 0.3 s delay, 20 repeats/s (50 ms). Suggested ranges: delay 0.15–1.0 s, rate 5–30/s. Tune on device.

## Dictation
- No custom implementation. On Face ID iPhones (including the 14 Pro Max), the system dictation mic sits below the keyboard and stays available with third-party keyboards. No public API lets a keyboard extension start system dictation, and extensions can't use the microphone at all, even with Full Access.

## Architecture constraint (verified on device 2026-11-09)
- **Device result (iPhone 14 Pro Max, iOS 27.2.1, Full Access off):** the keyboard *can read* the App Group container shared with the container app, both shared `UserDefaults` and files. It *cannot write* there (file write fails with `NSCocoaErrorDomain 513`, no permission). Writing to its own container works. Shared-defaults writes from the keyboard weren't tested; assume they don't persist.
- Data flows one way: **container app → keyboard.** Anything the keyboard produces (learned words, words added from the keyboard, swipe logs) stays in the keyboard's own container, which the app can't see.
- **Plan:**
  - Container app: onboarding, dictionary-pack import, theme editor, key-repeat and other settings, and editing the *base* personal dictionary. It writes these to the App Group; the keyboard reads them.
  - Keyboard: private-mode toggle, add-word button, and the viewer/editor for *learned* data (it's the only side that can see it). Keep an expandable in-keyboard settings panel for quick toggles.
  - Settings changed in the app take effect next time the keyboard loads (or re-read on `viewWillAppear`).
- Check that SwiftUI `ColorPicker` works in the container app (easy) and decide whether any colour editing is needed inside the keyboard.
