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

## Dictation
- No custom implementation. On Face ID iPhones (including the 14 Pro Max), the system dictation mic sits below the keyboard and stays available with third-party keyboards. No public API lets a keyboard extension start system dictation, and extensions can't use the microphone at all, even with Full Access.

## Architecture constraint (important — prototype early)
- With Full Access OFF, the keyboard extension cannot write to the App Group container shared with the container app, and can't use the pasteboard. So learned words written by the keyboard won't be visible to the container app.
- **Plan:** put the personal-dictionary editor, private-mode toggle, and theme editor *inside the keyboard* (an expandable settings panel). Data lives in the extension's own container.
- Use the container app for onboarding, dictionary-pack import, and read-only settings the extension can read. **Verify early on a device** what the extension can read from the shared container without Full Access.
- Check that SwiftUI `ColorPicker` works inside a keyboard extension; otherwise build a simple HSB picker.
