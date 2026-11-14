# Cursive

A privacy-first swipe-to-text keyboard for iOS. Runs entirely on-device with Full Access off, so iOS itself prevents the keyboard from using the network.

Status: early development, in daily testing on an iPhone 14 Pro Max. Swipe typing (Cursive's own on-device encoder, trained on FUTO's public swipe data, a 173k-word dictionary and an n-gram context model), a suggestions bar with alternatives, completions and next-word predictions, optional automatic typo correction with a Cautious / Balanced / Eager strength, learning with a typo guard, seven letter layouts (QWERTY, Dvorak, Colemak, Colemak-DH, Workman, and FUTO's KASROZ and ClearFlow grid), a math and science layer, left-handed and one-handed modes, and an adjustable height all work on the device. Runs on every supported iPhone and, in the simulator so far, on iPad (full-width or compact keys). See `docs/` for requirements, design notes and the decision log.

## Building
1. Build the base dictionary (SCOWL word list weighted by Google Books Ngram and C4 counts; kept out of git): `./scripts/fetch-dictionary.sh`. Needs `git`, `python3`, `curl` and Xcode (it compiles the keyboard's lexicon with `swiftc`). The first run streams about 8 GB and takes a while; the reduced counts are cached in `ThirdParty/Dictionary/cache/`, so later runs are quick.
2. Build the swipe models (kept out of git; see `training/README.md`): `./scripts/build-context-ngrams.sh` (the n-gram context model, from 16 pinned C4 shards, ~20 min) and `./scripts/export-cursive-encoder.sh <checkpoint>` (the swipe encoder, from a training run; trained weights aren't published yet).
3. Open `Cursive.xcodeproj` in Xcode (current release).
4. Device builds are signed with the maintainer's team (`DEVELOPMENT_TEAM` in the project). If you aren't the maintainer, pick your own team in Xcode's **Signing & Capabilities** tab, and change the bundle ID prefix and App Group (`net.willis936.*` and `group.net.willis936.cursive` are registered to the maintainer's team). Simulator builds work as is.
5. Run the `Cursive` scheme, then add the keyboard in Settings → General → Keyboard → Keyboards → Add New Keyboard. There's no Allow Full Access switch to change: Cursive doesn't ask for Full Access, so iOS doesn't offer one.

## Privacy
Cursive never sends anything anywhere. The keyboard never asks for Full Access, so iOS blocks it from the network, and the app contains no networking code, analytics, crash reporting or third-party SDKs (a build check enforces this). What it stores stays on the device: your settings, the words it learns from your typing (words and counts only; switchable, visible and editable in the keyboard, deletable in one tap, never exported as a file, out of backups unless you opt in), and, if you turn on "Adapt to my swiping" (off by default), the swipes whose words you kept, to tune swipe ranking to you (excluded from backups, deletable in one tap). Next-word predictions and suggestions while typing can each be switched off, since words shown on screen hint at what you wrote. Details, including what's stored where and how to check it yourself: [`docs/privacy.md`](docs/privacy.md).

## License
Apache License 2.0, see `LICENSE`. Third-party material (fonts, models, word lists) keeps its own license; see `LICENSES.md`.
