# Cursive — feature requirements (2026-11-09)

## Dictionaries
- Wide, permissively licensed base dictionary, including specialty terms/jargon and recent language. Bundled data must be App Store compatible: no share-alike (CC BY-SA) or non-commercial terms (decided 2026-11-10).
- **Base dictionary (chosen 2026-11-10):** SCOWL v2 / ESDB words (US spelling, sizes up to 80), weighted by Google Books Ngram v3 English 1-gram counts for 2000–2019 (CC BY 3.0); words with apostrophes (contractions, possessives) weighted from C4 web-text counts (ODC-By), because Google's corpora merge or split them. Built at development time by `scripts/fetch-dictionary.sh`; not in git.
- The bundled base dictionary is versioned with the app; user dictionaries come from Files.
- Candidate sources:
  - **SCOWL** (MIT-like): base word list in size tiers (35 small … 70 large, 80 huge, 95 "insane"). Includes some programmer slang. Updated rarely.
  - **Wiktionary via Kaikki/wiktextract** (CC BY-SA): broadest source for jargon, slang, and neologisms, with topic/register tags that can be used to build domain packs. Updated continuously. Share-alike, so it can't be bundled; fine as a user-imported dictionary from Files, since the app doesn't distribute it.
  - **Frequency/ranking data:** Google Books Ngram (CC BY 3.0, through 2019; chosen). Ruled out for bundling: wordfreq data and OpenSubtitles lists (CC BY-SA 4.0), Leipzig Corpora Collection (CC BY-NC), Open ANC (research-style end-user license despite the site's "unrestricted" wording). Recent words won't have good public frequency data, so rank them through personal usage.
  - **`UILexicon` (`requestSupplementaryLexicon`)**: the user's iOS text replacements and contact names, read on-device.
- Ship the base dictionary inside the app. Anything more comes from one option: a dictionary file the user imports from Files (long stretch; formats in `design-notes.md` → Next steps 10). No network fetch, to keep zero telemetry.

## Devices
- Support every iPhone and iPad that runs the current iOS/iPadOS release (roadmap, `design-notes.md` → Next steps 9). iPad needs its own layouts (full-size, floating, landscape, Stage Manager sizes).

## Privacy
- The user-facing statement lives in `docs/privacy.md` and must stay accurate (README and App Store listing are derived from it). App Store privacy label: Data Not Collected.

## Personal dictionary and learning
- Type a word and tap a button to register it. *(Built 2026-11-10 in the keyboard: after an unknown word, the bar shows Add “word”; long-press a learned word in the bar to forget it. Stored with learned data, marked as added. The panel's Learned words page can type them into the app's Personal dictionary → Add words, since the keyboard can't write the App Group.)*
- Learning and word weighting are allowed, but all learned data must be visible and editable by the user.
- **Two kinds of data, handled differently (decided 2026-11-10):**
  - *Personal dictionary* (words the user added deliberately, or imported from Files): written by the container app to the App Group, so it can be exported and imported as a file from Files.
    - **Built 2026-11-10:** app screen (Cursive → Personal dictionary): add (one or many words, typed or pasted), edit, swipe to delete, search, delete all, Import from Files and Export to Files. Stored as `personal-dictionary.txt` (UTF-8, one word per line) in the App Group, which is also the export format; the keyboard re-reads it when its modification date changes (checked on every key press, cursor move and field change, like `settings.plist`), so changes apply without switching keyboards. Up to 10,000 words. Personal words are swipeable at once, never on trial as typos, never offered for Add, never autocorrected, never pruned, and used even with learning off and in private mode (they're dictionary words, not learned ones). Import reads plain lists, frequency lists, AOSP/HeliBoard `.combined`, Hunspell `.dic`, Gboard exports, macOS text replacements and Wiktionary JSON Lines; it shows what it found and asks first, and keeps the most frequent words when a file is bigger than the room left. Sources and formats for users: `docs/dictionaries.md`.
    - Words added with the keyboard's Add “word” stay in the learned store (the keyboard can't write the App Group). To get them into the exportable dictionary, the keyboard panel's Learned words page has **Type my added words**, which types them, one per line, into the current field, meant for the app's Add words box. Once there, they stop being offered (they're in both places, which is harmless).
  - *Learned data* (usage counts and words picked up from typing): lives only in the keyboard's own container, which the app can't read and which can't leave the keyboard without Full Access. Keep it minimal: words and counts, no phrases or word sequences.
- **Learning toggle:** a setting in the shared settings (app writes, keyboard reads). Separate from private mode, which is the temporary pause (manual, or automatic in sensitive fields).
- **Delete learned data:** a confirmed button in the keyboard that wipes it immediately. The container app can also request it: it writes a wipe request to the App Group, and the keyboard carries it out the next time it opens (the app must say so).
- **No file export of learned data.** Backup/restore is an opt-in setting, "Include learned data in device backups" (off by default): when on, the store isn't excluded from iOS backups, so encrypted Finder/iCloud backups carry it to a new phone without a loose file ever existing.
- Picking a suggestion is the main learning signal (see Swipe → suggestions bar); it's recorded only with learning on and never in sensitive fields.
- **Built 2026-11-10:** `LearnedWords` store (keyboard Application Support/Learning, JSON, 5,000-word cap with batched pruning); a word is recorded when finished (space, return, punctuation, next swipe; weight 1) and a picked suggestion weighs 2; unknown words become swipe candidates at 2 uses (`newWordThreshold`) via a small learned lexicon searched next to the main one; learned counts boost ranking by 0.4·ln(1+uses). Learning on by default; off or private mode also stops using learned words. App: "Learn from my typing", "Include in device backups", "Delete learned data" (wipe request). Keyboard settings panel (sliders button in the top bar): private mode, a Learned words row (count, plus how many are waiting) opening its own page with the learned words, the "not swipeable yet" words, swipe-to-forget and delete all (two taps); swipe log on/off and clear (two taps).
- **Typo guard (2026-11-10, after the first device test):** a finished word waits until the next word is finished and is learned only if it's still there unchanged (or when the keyboard closes / the field is cleared by sending). New words one edit from a common word (frequency ≥ 150 of 255), or two neighbouring-key substitutions from one, are on trial: 4 uses within 24 hours of the first, else the trial restarts (the trial's start time is the only time stored, and it's dropped after a day). The panel lists "Not swipeable yet" words (seen once, or on trial) apart from learned words.
- **Private mode** button: pauses learning and stops using learned words (the built-in and personal dictionaries still apply). Since 2026-11-11 the automatic private mode in sensitive fields is the same mode (`isPrivateModeOn`): same rules, including no swipe log and no autocorrect, and it shows the same way (crossed-out eye; the panel switch shows on and can't be turned off in that field). Sensitive fields additionally hide predictions, tap-typing suggestions and recalled alternatives.
- Enter/exit private mode automatically when the field signals it's sensitive (`textContentType` one-time code, credit card, username, password, email; keyboardType number/email/URL/phone). iOS already forces the system keyboard in secure password fields. iOS has no equivalent of Android's "no personalized learning" flag, so detection is limited to field types.

## Themes
- Editable color scheme, with common presets plus a color picker to save custom profiles.
- Default presets include **dark background with yellow text** (user's favorite). Others to consider: Light, Dark, Solarized Light/Dark, high contrast, Gruvbox, Nord, Dracula.

## Key repeat
- Holding a repeating key (backspace now; possibly others later) repeats it.
- **Delay before repeat** and **repeat rate** are both user-adjustable in the container app's settings (the keyboard reads them from the App Group).
- Defaults should feel snappy, quicker than the system keyboard. Defaults: 0.2 s delay, 25 repeats/s (40 ms). Ranges: delay 0.1–1.0 s, rate 5–40/s. Tune on device.
- **Word delete:** after letters have repeated for a while, backspace deletes whole words at an accelerating rate. Toggle plus four sliders in the app: switch-over delay (default 1.0 s of letter repeat, 0.2–3.0 s), starting rate (5 words/s, 1–20), acceleration (+5 words/s each second, 0–30), top rate (15 words/s, 1–30; a top rate below the start rate is ignored). A word is trailing whitespace plus a run of letters/digits/apostrophes, or a run of punctuation. Apps report a varying window of text before the cursor and sometimes none mid-delete; word delete keeps its own record and compares the ends of texts (`BackspaceRepeat.wordDeleteBase`).

## Long press
- **Letters and symbols:** holding a key opens a pop-up of alternative characters (accents, typographic punctuation, currency); slide to pick, lift to insert. Only for a finger that lands on an otherwise untouched keyboard, so a pop-up never opens mid-typing or mid-swipe. The pop-up may cover the suggestions bar. Hold time is a slider: default 0.3 s, 0.15–1.0 s.
- **Space bar:** drag (or hold) to move the cursor left/right instead of typing a space; key labels fade while it's active. A small left/right arrow icon on the space bar shows this. Speed slider: 0.25×–4×, default 1× (one character per 9 pt of drag). No vertical movement: the text proxy has no layout info, and a hard-line-break version didn't work on the device.
- No repeat on letter keys.

## Swipe
- One finger that lands on a letter (letters layer, keyboard otherwise untouched) is a swipe once it has moved more than one key width from where it landed and is over another key. Shorter slides stay taps (the key you lift on types), so tapping is unchanged.
- While swiping, an amber trail (`#FFB333`, the icon's amber) follows the finger and fades over about 0.35 s.
- Swiped words are inserted with an automatic space before them when the previous character is a letter or digit, and follow shift / caps lock.
- Words come from the lexicon (apostrophes, accents and hyphens never need swiping: "dont" gives "don't"), ranked by how well the path fits, word frequency and the sentence so far (FUTO's context model).
- **Suggestions bar (2026-11-10, revised after device tests):** one bar above the keys, three slots.
  - *After a swipe:* best alternative · the inserted word (bold) · next alternative, cased like the inserted word; tapping an alternative replaces the word. This is also how apostrophe variants are picked, rather than a gesture. If the swipe had no alternatives, the bar shows next-word predictions instead. A backspace tap right after a swipe deletes the whole swiped word (and it isn't learned).
  - *Back into an earlier swipe:* the last 30 swipes and their alternatives are kept in memory while the keyboard is open (never stored); putting the cursor in, before or after one of those words shows its alternatives again, and picking one replaces the whole word and takes one use back from the wrong word.
  - *While tapping out a word* (switch "Suggest words while typing", default on): the typed word in the middle with two suggestions either side, completions and typo corrections (`TypingSuggestions`); tapping one replaces the word and adds a space.
  - *Automatic correction (2026-11-10)* (switch "Correct typos automatically", default off): on space or punctuation (`. , ! ? ; : ) "`), a tapped word no dictionary or learned word knows is replaced by its best correction when that one is clearly likeliest (`Autocorrection`: frequency less edit penalty, reranked by the context model, minimum score and margin). Only lowercase words or a sentence-start capital (not names, acronyms, mixed case), at least 3 letters. The bar then shows the original (left) and the correction (middle); tapping the original puts it back with the separator, and a backspace tap right after puts it back without the separator. An undone original isn't corrected again while the keyboard is open and is learned as a word at once (swipeable, no typo trial). Never in private mode, sensitive fields, or fields with `autocorrectionType = .no`. Return and swipes don't trigger it.
  - *After a word and a space* (switch "Predict the next word", default on): the context model's three likeliest next words (best in the middle); tapping one inserts it with a trailing space and counts as a picked suggestion. None in sensitive fields or at sentence starts (the model has no sentence-start predictions, and context words it doesn't know cut the context). Both switches exist because words shown on screen hint at what was typed.
  - *After a word swiping can't produce:* Add “word”, which makes it swipeable at once. Long-press any learned word in the bar to forget it.
  - The bar clears on other typing, return or a text change from elsewhere.
- **Decoder readout:** long-press the keyboard's settings button to swap the bar for the decoder's timing/memory readout (debugging; a keyboard-only setting).
- **Swipe logging:** optional, off by default, toggled with Log my swipes in the keyboard's settings panel, which also clears it. Logs the normalised path, timings and the decoder's candidates as JSON Lines in the keyboard's own container (`Application Support/SwipeLog/swipes.jsonl`, excluded from backup, capped at 5 MB). Never logs in sensitive fields (same rules as private mode). Purpose: a personal test set for the decoder. Viewing, exporting and clearing the log still need UI.

## Layout
- Height: 270 pt in portrait, 200 pt in landscape (both include the 40 pt suggestions bar). Row gaps tighten in landscape.
- On the 123 and #+= layers, the third row's #+=/123 and backspace keys line up with shift and backspace on the letters layer; the five punctuation keys widen to fill, like the system keyboard.

## Feedback
- **Sound:** the system keyboard click (`UIDevice.playInputClick`) on every key. It follows the iPhone's own setting (Settings → Sounds & Haptics → Keyboard Feedback → Sound); Cursive has no setting of its own, because a keyboard can't read or change that setting and has no volume control without Full Access.
- **Haptics:** none. They don't work in a keyboard extension without Full Access (device test 2026-11-09), and Full Access stays off.

## Dictation
- No custom implementation. On Face ID iPhones (including the 14 Pro Max), the system dictation mic sits below the keyboard and stays available with third-party keyboards. No public API lets a keyboard extension start system dictation, and extensions can't use the microphone at all, even with Full Access.

## Architecture constraint (verified on device 2026-11-09)
- **Device result (iPhone 14 Pro Max, iOS 27.2.1, Full Access off):** the keyboard *can read* the App Group container shared with the container app, both shared `UserDefaults` and files. It *cannot write* there (file write fails with `NSCocoaErrorDomain 513`, no permission). Writing to its own container works. Shared-defaults writes from the keyboard weren't tested; assume they don't persist.
- Data flows one way: **container app → keyboard.** Anything the keyboard produces (learned words, words added from the keyboard, swipe logs) stays in the keyboard's own container, which the app can't see.
- **Plan:**
  - Container app: onboarding, dictionary import from Files, theme editor, key-repeat and other settings, and editing the *base* personal dictionary. It writes these to the App Group; the keyboard reads them.
  - Keyboard: private-mode toggle, add-word button, and the viewer/editor for *learned* data (it's the only side that can see it). Keep an expandable in-keyboard settings panel for quick toggles.
  - Settings changed in the app take effect next time the keyboard loads (or re-read on `viewWillAppear`).
- Check that SwiftUI `ColorPicker` works in the container app (easy) and decide whether any colour editing is needed inside the keyboard.
