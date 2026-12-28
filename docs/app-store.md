# App Store Connect and TestFlight

What Cursive needs in App Store Connect, ready to paste (2026-11-14). The privacy wording comes from `privacy.md`; keep the two in step.

## Publisher, website and email (2026-11-26)

- **Publisher and seller:** Accent Research LLC. The developer membership is being converted from an individual to an organization membership (requested in November 2026). To release `1.0` on the App Store before the conversion finishes without publishing personal EU Digital Services Act (DSA) trader contact details, EU/EEA storefronts (`29` territories) are deselected in App Store Connect (`availableInNewTerritories = false`) while the app ships under the personal account; re-enable EU/EEA storefronts once the LLC conversion completes and the EU trader details under developer.apple.com → Membership show the LLC's address, phone, and email. Also confirm Team ID (`NA7YBHWA2V`) and certificates/profiles are unchanged.
- **Website:** https://accentresearch.dev, a static site on Cloudflare (a Worker serving the `public/` folder of the separate public repo github.com/accent-research/accentresearch-site, pushed as the accent-research GitHub account). `www.accentresearch.dev` redirects there (301, path and query kept).
- **Pages for App Store Connect:**
  - Privacy policy URL: https://accentresearch.dev/cursive/privacy/ (a summary of `privacy.md`; update the site in the same change whenever `privacy.md` changes what is read, stored or backed up)
  - Support URL: https://accentresearch.dev/support/
  - Marketing URL: https://accentresearch.dev/cursive/
- **Email** (Google Workspace on the domain):
  - support@accentresearch.dev: user questions; the TestFlight feedback email and the App Store support contact
  - privacy@accentresearch.dev: privacy questions and requests (named in the privacy policy)
  - security@accentresearch.dev: security and privacy vulnerability reports (`SECURITY.md`; user, 2026-11-27)
  - admin@accentresearch.dev: the account mailbox (App Store Connect, Apple's organization verification, everything else)

## One-time setup (the developer, at appstoreconnect.apple.com)

1. **Bundle IDs.** `net.willis936.Cursive`, `net.willis936.Cursive.CursiveKeyboard`, and `net.willis936.Cursive.CursiveAssetDownloader` (all sharing App Group `group.net.willis936.cursive`) are registered under the team. Manual App Store export uses `"Cursive App Store"`, `"Cursive Keyboard App Store"`, and `"Cursive Asset Downloader App Store"`. Note that Apple's legacy App Groups endpoint rejects App Store Connect API keys, so attaching `group.net.willis936.cursive` to a new Bundle ID is done once via `developer.apple.com` (or Xcode signed into an Apple Account), after which `scripts/asc.py create-profile` can mint and verify the profiles.
2. **The app record.** App Store Connect → Apps → + → New App: platforms iOS (iPad comes with it), name (below), primary language English (U.S.), bundle ID `net.willis936.Cursive`, SKU (any private string, e.g. `cursive`), full access. The keyboard ships inside the app; it gets no record of its own.
3. **Upload a build:** `scripts/testflight.sh --upload` (archives a Release build, build number = commit count, signs and uploads with the App Store Connect API key in the gitignored `scripts/appstoreconnect.env`, else the Xcode account). Processing takes a few minutes to an hour; the build then appears under TestFlight.
4. **Internal testing** (the developer and App Store Connect users on the team, up to 100): add them to an internal group; no review.
5. **External testing** (anyone else, by email or public link, up to 10,000): create an external group, add the build, fill in the Test Information below. The first build of each version goes through a short beta review. Testers install the TestFlight app and use their own Apple ID; no developer mode, no device registration. To test broadly without collecting emails or UDIDs, enable a **public TestFlight link** (`https://testflight.apple.com/join/<code>`) on a dedicated external group (e.g. `Public Beta`, keeping `Friends & Family` invite-only) with an optional tester cap (up to 10,000 total); encoding that static URL as a QR code lets testers scan and install directly from the iOS Camera and automatically keeps serving newer approved builds attached to that group.

Builds expire 90 days after upload.

## Scripts

- `scripts/testflight.sh [--upload]`: archive and export or upload. The first upload went through Xcode's Organizer (2026-11-14: the App Manager key can't use cloud-managed distribution certificates; start Xcode from the Dock, not a terminal, or Homebrew's rsync breaks packaging).
- `scripts/build-language-packs.sh`: builds the 63 optional `.aar` Apple-hosted Managed Background Assets archives across 12 writing systems (`en-GB`, `en-CA`, `en-AU` from regional SCOWL `B`/`C`/`D` + English C4 shard `00000` + `slang.txt`; 37 Latin packs, 10 Cyrillic packs including `ru`/`kk`/`uk`, 3 LTR alphabetic packs `el`/`hy`/`ka`, 4 RTL abjad packs `ar`/`he`/`fa`/`ur`, Korean Hangul `ko`, Simplified & Traditional Chinese `zh-Hans`/`zh-Hant` via `build_chinese_pack.py`, Japanese `ja` via `build_japanese_pack.py`, Hindi Devanagari `hi` via `build_hindi_pack.py`, and Thai `th` via `build_thai_pack.py`).
- `scripts/asc.py builds | what-to-test <build> <text> | groups | profiles <name>... | create-profile <bundle_id> <name> [--development] | asset-packs <dist_dir> [--force] | share-beta <build> <group>... [--version <v>] | sync-testflight-localizations <json> [<build> [<v>]] | sync-store-localizations <json> [--version <v>]`: the App Store Connect API with the same key (`uv run --no-project --with 'pyjwt[crypto]' python scripts/asc.py …`). Inviting team users needs an Admin key or the website. Localized App Store & TestFlight metadata lives in `scripts/asc_localizations/1.2.1.json` (38 ASC locales).

## Test Information (TestFlight → Test Information)

- **Beta app description:**
  > Cursive is a privacy-first swipe keyboard. It works with Full Access turned off, so iOS itself keeps it off the network; it has no analytics, ads or tracking. After installing, add it in Settings → General → Keyboard → Keyboards → Add New Keyboard → Cursive, then switch to it with the globe key.
- **What to test** (per build; generated releases read `docs/release-notes/<version>.what-to-test.txt`):
  > New in 0.5: Cursive's own context model, which weighs each word by the sentence around it (swipes, corrections and next-word predictions should fit the sentence better); a typed word autocorrect left alone is fixed once the next word shows what it was (backspace right after puts it back); and Practice swiping in the Cursive app: timed levels on QWERTY, KASROZ and ClearFlow, with the keys lit on the keyboard. Also try swiping and tapping in everyday apps and the suggestions bar. Report anything that types the wrong thing, lags, or doesn't appear.
- **Feedback email:** support@accentresearch.dev.
- **Marketing URL:** https://accentresearch.dev/cursive/ (optional).
- **Privacy policy URL:** https://accentresearch.dev/cursive/privacy/ (required for external testing).
- **Sign-in required:** No.

## App Privacy

- **Data Not Collected.** Cursive sends nothing off the device (`privacy.md`).
- **Export compliance:** set in the build (`ITSAppUsesNonExemptEncryption` = NO): the app uses no encryption of its own, so App Store Connect doesn't ask per build.

## Listing (App Store `1.0`)

- **Price:** $2.99 USD one-time purchase (no subscription, no IAP). Never mention prices in App Store Connect description or screenshots (Guideline 2.3); state the price on the marketing site.
- **Availability:** 146 territories enabled; 29 EU/EEA territories temporarily deselected while on the personal developer account (`availableInNewTerritories = false`).
- **Name:** `Cursive Swipe` on `1.0` ("Cursive" was taken); **`Cursive Swipe Keyboard`** (`22/30` characters, staged on `1.1`). The name under the icon is still `Cursive`.
- **Subtitle (30 characters):** `Private, uncensored keyboard` on `1.0`; **`Private, offline, uncensored`** (`28/30` characters, staged on `1.1`).
- **Category:** Utilities (set in the build as `LSApplicationCategoryType`); secondary: Productivity.
- **Age rating:** 9+ (profanity "Infrequent/Mild": the dictionary keeps vulgar words at their real frequencies, unfiltered; everything else "None"). `decisions.md`, 2026-11-15.
- **Keywords (100 characters, staged on `1.2`):** `autocorrect,privacy,glide,typing,azerty,qwertz,dvorak,colemak,bepo,multilingual,dictionary,theme`
- **What's New in `1.2` (staged across `en-US`, `es-ES`, `fr-FR`, `de-DE`, `pt-PT`/`pt-BR`, `it`, `nl-NL`):**
  - `en-US`: Optional on-demand Apple-hosted language packs for 24 additional Latin-script languages (including Turkish, Polish, Nordic, Czech, Slovak, Hungarian, Romanian, Catalan, Indonesian, Vietnamese, Malay, Spanish, French, German, Portuguese, Italian, Dutch, and UK/CA/AU English) alongside bundled `en-US`, 21 regional and ergonomic layouts (`Türkçe Q`, `Türkçe F`, `AZERTY`, `BÉPO`, `QWERTZ`, `Neo 2`, `QWERTY (ÅÄÖ/ÅØÆ/ÅÆØ)`, `QWERTY (Ñ)`, `Dvorak (Ñ)`, `Nativo`, and more), Apple-template language punctuation (`¿`/`¡` on the `123` layer and via long-press on `V`/`B` on Spanish/Catalan letter layouts, AZERTY `'`, localized `.com` TLDs), Turkish `i`/`İ` and `ı`/`I` casing, UI localization in 7 languages with app and keyboard menus following the active language, proper-noun auto-capitalization, sloppy prefix completions, and full-hold backspace undo with drag-off swipe reinterpretation. Requires iOS/iPadOS 26.0+.
  - `es-ES`: Paquetes de idioma opcionales bajo demanda alojados por Apple para 24 idiomas adicionales (incluido turco, junto con `en-US` integrado), 21 disposiciones regionales y ergonómicas, acceso rápido a `¿`/`¡` pulsando `V`/`B` o desde `123`, interfaz y menús en 7 idiomas que siguen el idioma activo, mayúsculas automáticas en nombres propios, sugerencias ampliadas, deshacer borrado completo y espaciado mejorado. Requiere iOS/iPadOS 26.0+.
  - `fr-FR`: Packs de langue optionnels à la demande hébergés par Apple pour 24 langues supplémentaires (dont le turc, avec `en-US` inclus), 21 dispositions régionales et ergonomiques (`AZERTY` avec `'`, `BÉPO`…), interface et menus traduits en 7 langues suivant la langue active, majuscules automatiques des noms propres, complétions améliorées et annulation complète de suppression. Nécessite iOS/iPadOS 26.0+.
  - `de-DE`: Optionale, von Apple gehostete Sprachpakete auf Abruf für 24 weitere Sprachen (inkl. Türkisch, zuzüglich integriertem `en-US`), 21 regionale und ergonomische Belegungen (`QWERTZ`, `Neo 2`…), Benutzeroberfläche und Menüs in 7 Sprachen entsprechend der aktiven Sprache, automatische Großschreibung von Eigennamen, erweiterte Wortvorschläge und vollständiges Rückgängigmachen beim Löschen. Erfordert iOS/iPadOS 26.0+.
  - `pt-PT` / `pt-BR`: Pacotes de idioma opcionais sob demanda hospedados pela Apple para 24 idiomas adicionais (incluindo turco, além do `en-US` incluído), 21 layouts regionais e ergonômicos (`Nativo`…), interface e menus em 7 idiomas acompanhando o idioma ativo, maiúsculas automáticas em nomes próprios, sugestões ampliadas e desfazer exclusão completa. Requer iOS/iPadOS 26.0+.
  - `it`: Pacchetti lingua opzionali su richiesta ospitati da Apple per 24 lingue aggiuntive (incluso il turco, oltre a `en-US` incluso), 21 layout regionali ed ergonomici, interfaccia e menu localizzati in 7 lingue che seguono la lingua attiva, maiuscole automatiche per i nomi propri, completamenti migliorati e annullamento completo dell'eliminazione. Richiede iOS/iPadOS 26.0+.
  - `nl-NL`: Optionele, door Apple gehostete taalpakketten op aanvraag voor 24 extra talen (waaronder Turks, naast meegeleverd `en-US`), 21 regionale en ergonomische indelingen, interface en menu's in 7 talen die de actieve taal volgen, automatische hoofdletters voor eigennamen, uitgebreide woordsuggesties en volledig ongedaan maken van wissen. Vereist iOS/iPadOS 26.0+.
- **Description** (`1.0` live; `1.2` updates staged):
  > Cursive is a swipe keyboard that types what you mean. It never sends telemetry and it never tries to change your meaning. Your words are your own.
  >
  > Draw a word across the letters and Cursive types it. Tap-typing works too, with suggestions, next-word predictions, and user-controllable autocorrect that listens instead of overriding you (Balanced by default; Cautious, Balanced, Eager, or off).
  >
  > YOUR WORDS, UNDER YOUR CONTROL
  > • Every word in the ~173,000-word English dictionary stays swipeable at real-world frequencies, slang and swearing included. Nothing is blocked or removed.
  > • Swiping and autocorrect are built to recognize your words, not steer them—and every ranking setting is yours to control.
  > • Slurs lose close-call ties by default to prevent accidental slips; switch to Unfiltered, demote profanity too, or tune any individual word anytime.
  >
  > PRIVATE BY DESIGN
  > • Works with Full Access turned off, so iOS itself keeps the keyboard off the network.
  > • No analytics, ads, tracking, or custom servers. Optional additional language packs are hosted by Apple and downloaded only when you tap Download in Settings → Languages.
  > • Learning is optional and stays on your device. Private mode turns it off, and it's never used in password and other sensitive fields.
  > • Uses your Contacts names and iOS Text Replacements strictly in memory — never written to disk, still no Full Access.
  > • Open source under Apache 2.0 at github.com/accent-research/cursive — inspect every line of code and how the models are built.
  >
  > LANGUAGES & LAYOUTS
  > • Bundled English (US) offline, plus 24 optional on-demand Apple-hosted packs: English (UK, Canada, Australia), Spanish, French (France, Canada), German, Portuguese, Italian, Dutch, Turkish, Polish, Swedish, Norwegian, Danish, Finnish, Czech, Slovak, Hungarian, Romanian, Catalan, Indonesian, Vietnamese, and Malay.
  > • 21 regional and ergonomic layouts tailored to each language: QWERTY, QWERTY (Ñ), Türkçe Q, Türkçe F, QWERTY (ÅÄÖ/ÅØÆ/ÅÆØ), QWERTZ, QWERTZ (ÄÖÜ), AZERTY, BÉPO, Neo 2, Dvorak, Dvorak (DE), Dvorak (Ñ), Nativo, Colemak, Colemak-DH, Workman, plus KASROZ and ClearFlow with built-in practice levels.
  > • Localized app and keyboard interface in 7 languages: English, Spanish, French, German, Portuguese, Italian, and Dutch.
  >
  > SWIPING & AUTOCORRECT
  > • Two on-device Core ML neural networks — a swipe encoder and a sentence context model — paired with a 170,000+-word dictionary and n-gram table.
  > • Live preview while you swipe, plus swipe up above the top row to capitalize a word or insert a single capital letter.
  > • Autocorrect (on by default at Balanced; adjustable to Cautious, Eager, or off) uses tap positions, sentence context, and proper-noun capitalization, revises an earlier word once the next word clarifies it, and undoes any fix with one backspace so Cursive won't touch that word again.
  > • Full-hold backspace undo and seamless drag-off swipe reinterpretation, plus word-family prefix completions while typing.
  >
  > CUSTOMIZATION
  > • Add words with one tap, maintain a personal dictionary, or compile large word lists from Files as dictionary packs.
  > • See every built-in word, and suggest any of them less or turn them off.
  > • Themes for Light and Dark Mode, and your own color palettes.
  > • Adjustable key repeat, one-handed mode, VoiceOver and Dynamic Type support, sticky Shift and 123 keys, adjustable tap-vs-swipe threshold, and more.
  >
  > iPad
  > • Full-width, compact and split keyboards. On the split keyboard, both thumbs can swipe one word.
- **Promotional text** (changeable without review; live on `1.0` and staged on `1.2`): Open-source swipe-to-text keyboard in 25 languages that types what you mean. Nothing you type leaves your device: no Full Access, no keyboard network access, no tracking.
- **App Review Notes:**
  > Cursive is a third-party swipe and tap keyboard (iOS/iPadOS 26.0+) that works completely offline without Full Access (RequestsOpenAccess = NO). Because Cursive never requests Full Access, iOS intentionally does not show an "Allow Full Access" switch for it in Settings.
  >
  > To enable and test the keyboard:
  > 1. Open Settings → General → Keyboard → Keyboards → Add New Keyboard → Cursive.
  > 2. Open the Cursive app and tap the "Try it" text field (or any app with text input), then switch to Cursive using the globe key.
  > 3. Swipe across letters or tap-type; tap the sliders button on the right of the suggestions bar for keyboard settings (including the Language dropdown when multiple languages are installed), or use the main app for Languages (optional Apple-hosted Managed Background Assets language packs downloaded strictly on demand), themes, layouts, Personal dictionary, Dictionary packs, and swipe practice.
  >
  > No account or sign-in is required. The container app contains no custom servers or networking code; optional language packs are hosted solely by Apple via Managed Background Assets.
- **Support URL:** https://accentresearch.dev/support/ (required for the App Store, not TestFlight).

### Staged for `1.2.1`

Ready-to-apply `en-US` App Store Connect metadata (Guideline 2.3 compliant: no price mentions, no other platforms):

- **Keywords (`97/100` characters):** `autocorrect,privacy,glide,pinyin,zhuyin,japanese,hangul,hindi,thai,arabic,cyrillic,dvorak,colemak`
- **Promotional text (`168/170` characters):** `Open-source keyboard in 64 languages (Pinyin, Zhuyin, Japanese, Korean, Hindi, Thai, Arabic, Cyrillic & Latin). No Full Access, no keyboard network access, no tracking.`
- **What's New in `1.2.1` (`en-US`):**
  > Cursive 1.2.1 expands to 64 languages across 12 writing systems (39 new optional Apple-hosted language packs alongside bundled en-US and 24 existing packs), 48 keyboard layouts, and 60 UI localizations covering every supported language.
  >
  > NEW LANGUAGES & LAYOUTS
  > • Simplified & Traditional Chinese: Pinyin typing and swiping plus a 4-row Taiwan Zhuyin layout, built from balanced, permissively licensed sources.
  > • Japanese: Romaji QWERTY (tap and swipe) and a 4-row 12-key Kana flick layout with multi-bunsetsu conversion.
  > • Hindi: Phonetic Devanagari QWERTY (tap and swipe) and a 4-row InScript layout.
  > • Thai: 4-row Kedmanee layout with space-free word segmentation and completions.
  > • Tier-1 global expansion: 10 Cyrillic languages (including Russian and Kazakh), Greek, Armenian, Georgian, Arabic, Hebrew, Persian, Urdu, Korean Hangul (2-beolsik), and 16 additional Latin languages.
  >
  > LANGUAGE UX & UPDATES
  > • Single global language setting in Settings → Languages with alphabetical sorting, search, immediate UI translation across all 60 locales, and 25-language offensive-word lists.
  > • Automatic first-launch device language setup downloads your system language pack if available (additional packs remain tap-only).
  > • Automatic update checks for installed optional language packs when you open Cursive (or Settings → Languages), with an update prompt and 1-tap Update / Update all.
  >
  > SWIPING, AUTOCORRECT & POLISH
  > • Double-loop swipe-up ALL CAPS with an animated 3-mode tutorial, Row-1 knee detection, and smoother live swipe preview.
  > • Elastic word-boundary and heavy-tailed sloppy-tap autocorrect (fixing accidental space slips like "th e" and "an dthe" with one-backspace undo).
  > • Offline 1-tap Clean link action to strip tracking parameters from URLs, Hunspell .dic + .aff affix expansion for Dictionary Packs, Apple-matched 8-tab emoji categories, and expanded lowercase slang and acronym support.
- **Description (`1.2.1`):**
  > Cursive is a swipe keyboard that types what you mean. It never sends telemetry and it never tries to change your meaning. Your words are your own.
  >
  > Draw a word across the letters and Cursive types it. Tap-typing works too, with suggestions, next-word predictions, and user-controllable autocorrect that listens instead of overriding you (Balanced by default; Cautious, Balanced, Eager, or off).
  >
  > YOUR WORDS, UNDER YOUR CONTROL
  > • Every word in the ~173,000-word English dictionary stays swipeable at real-world frequencies, slang, acronyms, and swearing included. Nothing is blocked or removed.
  > • Swiping and autocorrect are built to recognize your words, not steer them—and every ranking setting is yours to control.
  > • Slurs lose close-call ties by default to prevent accidental slips; switch to Unfiltered, demote profanity too, or tune any individual word anytime.
  >
  > PRIVATE BY DESIGN
  > • Works with Full Access turned off, so iOS itself keeps the keyboard off the network.
  > • No analytics, ads, tracking, or custom servers. On first launch, Cursive downloads your device language pack if available; additional packs and updates download only when you tap Download, Update, or Update all.
  > • Learning is optional and stays on your device. Private mode turns it off, and it's never used in password and other sensitive fields.
  > • Uses your Contacts names and Text Replacements strictly in memory — never written to disk, still no Full Access.
  > • Open source under Apache 2.0 at github.com/accent-research/cursive — inspect every line of code and how the models are built.
  >
  > LANGUAGES & LAYOUTS
  > • Bundled English (US) offline, plus 63 optional on-demand Apple-hosted packs across 12 writing systems: Simplified and Traditional Chinese, Japanese, Korean, Hindi, Thai, Arabic, Hebrew, Persian, Urdu, Russian, Kazakh, Ukrainian, Greek, Armenian, Georgian, and 40 Latin-script languages including English (UK, Canada, Australia), Spanish, French, German, Portuguese, Italian, Dutch, Turkish, Polish, Nordic, Baltic, Celtic, and Southeast Asian languages.
  > • 48 regional and ergonomic layouts: QWERTY, QWERTZ, AZERTY, BÉPO, Neo 2, Dvorak, Nativo, Colemak, Colemak-DH, Workman, Zhuyin, 12-key Japanese Kana flick, Devanagari InScript, Thai Kedmanee, Korean 2-beolsik, Cyrillic, Kazakh, Armenian, Georgian, Hebrew, Arabic, Persian, Urdu, plus KASROZ and ClearFlow with built-in practice levels.
  > • Localized app and keyboard interface in 60 locales covering all 64 languages, plus 25-language offensive-word lists.
  >
  > SWIPING & AUTOCORRECT
  > • Two on-device Core ML neural networks — a swipe encoder and a sentence context model — paired with large dictionaries and n-gram tables.
  > • Live preview while you swipe, swipe up above the top row to capitalize a word or insert a single capital, or loop at the start for ALL CAPS.
  > • Autocorrect (Balanced by default; Cautious, Balanced, Eager, or off) uses tap positions, sentence context, elastic word-boundary recovery, and proper-noun capitalization, revising earlier words once the next clarifies them with one-backspace undo.
  > • Full-hold backspace undo, drag-off swipe reinterpretation, word-family prefix completions, and an offline 1-tap Clean link action to strip URL tracking parameters.
  >
  > CUSTOMIZATION
  > • Add words with one tap, maintain a personal dictionary, or compile large word lists from Files as dictionary packs (including Hunspell .dic + .aff affix expansion).
  > • See every built-in word, and suggest any of them less or turn them off.
  > • Apple-matched 8-tab emoji picker, Light and Dark themes with custom palettes, adjustable key repeat, one-handed mode, VoiceOver and Dynamic Type support, sticky Shift and 123 keys, and adjustable tap-vs-swipe threshold.
  >
  > iPad
  > • Full-width, compact and split keyboards. On the split keyboard, both thumbs can swipe one word.

## Screenshots and preview (made again for every release)

`scripts/app-store-media.sh` makes them on dedicated simulators ("Cursive Media iPhone 6.9", "Cursive Media iPhone 6.3", "Cursive Media iPhone Duo" on the Duo's own iOS runtime, folded (its outer screen; with it open, XCTest still shot the outer screen while the app ran on the inner one), "Cursive Media iPad 13", current iOS): Cursive typing "Cursive is your keyboard" in the app's Try it field with real swipes (`AppStoreMediaUITests`, touch paths through XCTest's event synthesis), the same swipe in Dark Mode (second in the list: the App Store has no separate dark-mode set; user, 2026-11-19; a run of its own with the simulator set dark by `simctl ui appearance dark`, since `XCUIDevice.appearance` stopped taking effect, 2026-11-24), then the Light Mode themes, the Built-in dictionary searched for "swipe", and About's privacy section. The iPad's keys are full width, not split (user, 2026-11-19), and its set ends with the keyboard shot in landscape, light and dark (the device turned after launch; touches converted to portrait points; the pixels turned upright by the script). The script first sets the iPad simulator to Full Screen Apps (`testFullScreenApps`): a new iPad simulator has windowed apps. Status bar 9:41, light appearance. Output in `build/app-store/<iphone|iphone63|duo|ipad>/`: six PNGs (1320 × 2868, 1206 × 2622, 1398 × 2034 for the Duo's outer screen, 2064 × 2752) and `preview.mp4`, the app preview (886 × 1920 or 1200 × 1600, 30 fps, 15–30 s; none for the Duo yet, its size isn't known) of "Cursive swipe is your keyboard. No telemetry. No censorship." being swiped at a brisk pace (625 pt/s, 0.15 s between words; user, 2026-11-19), the periods by double space; the test checks the typed text and the script records it again (up to three times) if a word came out wrong.

App Store Connect slots (`scripts/asc.py media <folder> <kind>`): `iphone` → 6.7"/6.9" (`APP_IPHONE_67`), `iphone63` → 6.1"/6.3" (`APP_IPHONE_61`; the slot App Store Connect's page opens on), `duo` → `APP_IPHONE_DUO`, `ipad` → 13" (`APP_IPAD_PRO_3GEN_129`). Other sizes are in View All Sizes in Media Manager.

Upload, after looking at them: `scripts/asc.py media build/app-store/<kind> <kind>` for each kind (replaces that size's screenshots and preview on the App Store version being prepared).

Apple's rules that apply (App Review Guidelines 2.3): screenshots show the app in use, not just title art; captions are fine; metadata is accurate, with no other platforms', competitors' or prices' mentions and no keyword stuffing. Keyboards (4.4.1) must work without Full Access and the network, and offer the next keyboard: Cursive does.

## Open

Launched `1.0` (`617`) on the App Store (`READY_FOR_SALE`, 2026-12-17, `releaseType = AFTER_APPROVAL`, Data Not Collected privacy label published, Paid Apps Agreement active, Content Rights confirmed) and `1.1` (`652`, `READY_FOR_SALE`, with all 7 Accessibility Nutrition Labels published across `IPHONE` and `IPAD`); `accentresearch.dev` links both the live App Store listing (`https://apps.apple.com/app/cursive-swipe/id6834829912`) and the public GitHub repository (`https://github.com/accent-research/cursive`).

- **Released `1.2` (`704`) on the App Store (`READY_FOR_SALE`):** Cut via `.github/workflows/release.yml` (`media=true`, refreshing all 26 screenshots and 3 preview videos across `iphone`, `iphone63`, `duo`, and `ipad`), published GitHub release `v1.2` (`Cursive-1.2-704.xcarchive.zip`) and `models-1.2`, and shipped alongside 24 `v1` Apple-hosted Managed Background Assets language packs (`reviewSubmission 2692a0ad-076c-48c9-ab56-731693f92989`). Retire `release/1.1` (and remove `release/1.0` once allowed past the `release/*` ruleset).
- **Submitted `1.2.1` (`781`) for App Store Review (`WAITING_FOR_REVIEW`, 2026-12-28):** Used existing `BETA_APPROVED` build `1.2.1 (781)` (`4bae5e6b-f397-4cc7-aeb5-00f5137048ae`, `origin/main` `e1c02b2`), shared with `Friends & Family` and `Public Beta`, tagged `v1.2.1`, and published GitHub release `v1.2.1` (notes only). Created `appStoreVersion` `236c3cd9-6135-4f69-9143-fb89a0d887f7` (`AFTER_APPROVAL`), synced `38/38` `appInfoLocalizations`, `38/38` `appStoreVersionLocalizations`, and `38/38` TestFlight app/build localizations, uploaded `23` complete 4-device localized media sets (`598` screenshots, `69` previews — all `COMPLETE`; remaining `15` locales targeted for `1.3`), and submitted `reviewSubmission a8363068-2209-472c-9740-5d27424029ca` (`43` items: `1` `appStoreVersion` + `42` `PREPARE_FOR_SUBMISSION` background asset packs — `39` new plus refreshed `en-GB`/`en-CA`/`en-AU` `v3`; `lang-ja` `v2`, `lang-zh-hant` `v2`).
- **Feature-complete in `1.2.1` (`main` now `1.3`):** **64 languages across 12 writing systems** (`63/63` optional Apple-hosted `.aar` packs `COMPLETE` on App Store Connect, including refreshed `en-GB`/`en-CA`/`en-AU` `v3` packs alongside `1.2`'s 21 other Latin `v1` packs), **48 keyboard layouts**, **60 UI locales** (covering all 64 languages), **25 offensive-word scopes**, **18 website locales** on `accentresearch.dev` (`126` pages), single global language setting with search, tap-only layout indicators, emoji Symbols heart icon, app-open update prompt and 1-tap Update / Update all, double-loop swipe-up `ALL CAPS` (+ 3-mode tutorial), §6.2 elastic word boundaries and heavy-tailed sloppy typing, offline `"Clean link"` action, C4 acronym/slang admission + `slang.txt`, `"It"` casing fix, Hunspell `.dic` + `.aff` affix expansion, velocity-minimum Row-1 swipe-up knee detection, lighter `32`-beam live swipe preview with zero-alloc trail rendering, §6.5 state-machine/async-overlay/form-factor fixes, and §6.6 English and soaked-learning-store hot-path optimizations.
- **After `Accent Research LLC` organization conversion completes:** Confirm LLC EU Digital Services Act trader contact details under `developer.apple.com → Membership`, re-enable the 29 EU/EEA storefronts in App Store Connect, and verify Team ID (`NA7YBHWA2V`) plus signing certificates/profiles on the CI machine.
