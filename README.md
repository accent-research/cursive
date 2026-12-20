<img src="Design/Icon/icon.svg" width="96" height="96" alt="Cursive's app icon: a gold script C on a dark rounded square">

# Cursive

A privacy-first, uncensored swipe-to-text keyboard for iPhone and iPad. Runs entirely on-device with Full Access off, so iOS itself prevents the keyboard from using the network.

Available on the [App Store](https://apps.apple.com/app/cursive-swipe/id6834829912) for iPhone and iPad · [accentresearch.dev/cursive](https://accentresearch.dev/cursive/)

Cursive combines an on-device Core ML swipe encoder (trained on FUTO's public swipe data), an 11.6M-parameter neural sentence context model blended with an n-gram table, and a ~173k-word dictionary that keeps every word swipeable at real-world frequencies with no hidden blocklists (slurs lose close-call ties by default to prevent accidental neighbor slips, and you can switch to **Unfiltered**, demote profanity too, or adjust any individual word). It includes a live swipe preview, suggestions and next-word predictions, user-controllable 2D spatial and two-word retroactive autocorrect (on by default at **Balanced**; adjustable to **Cautious**, **Eager**, or **Off**) with one-backspace undo, on-device learning with a typo guard, in-memory Contacts and iOS Text Replacements (`UILexicon`), Personal dictionary and Files dictionary packs, seven letter layouts (QWERTY, Dvorak, Colemak, Colemak-DH, Workman, plus KASROZ and ClearFlow with built-in swipe practice), a math and science layer, left-handed and one-handed modes on iPhone, full-width/compact/split two-thumb swiping on iPad, and Light/Dark themes with Liquid Glass. See `docs/` for requirements, design notes, and the decision log.

## How it works

![How Cursive turns a swipe or typed word into text](docs/processing-chain.svg)

## Building
1. Build the base dictionary (SCOWL word list weighted by Google Books Ngram and C4 counts; kept out of git): `./scripts/fetch-dictionary.sh`. Needs `git`, `python3`, `curl` and Xcode (it compiles the keyboard's lexicon with `swiftc`). The first run streams about 8 GB and takes a while; the reduced counts are cached in `ThirdParty/Dictionary/cache/`, so later runs are quick. Then build the offensive-words list and the dictionary again, which leaves offensive words out of the web words: `./scripts/fetch-offensive-words.sh && ./scripts/fetch-dictionary.sh && ./scripts/fetch-offensive-words.sh` (quick: the counts are cached).
2. Install the trained models (Cursive's swipe encoder and neural context model, from the GitHub release files, checked against pinned SHA-256s): `./scripts/fetch-models.sh`. Then build the n-gram context model from 16 pinned C4 shards (~20 min): `./scripts/build-context-ngrams.sh`. The emoji list comes from `./scripts/fetch-emoji.sh`. To train the models yourself instead, see `training/README.md`.
3. Open `Cursive.xcodeproj` in Xcode (current release).
4. Device builds are signed with the maintainer's team (`DEVELOPMENT_TEAM` in the project). If you aren't the maintainer, pick your own team in Xcode's **Signing & Capabilities** tab, and change the bundle ID prefix and App Group (`net.willis936.*` and `group.net.willis936.cursive` are registered to the maintainer's team). Simulator builds work as is.
5. Run the `Cursive` scheme, then tap **Open Cursive in Settings → Keyboards** (or add it under Settings → General → Keyboard → Keyboards → Add New Keyboard). There's no Allow Full Access switch to change: Cursive doesn't ask for Full Access, so iOS doesn't offer one.

## Privacy
Cursive never sends anything anywhere. The keyboard never asks for Full Access, so iOS blocks it from the network, and the app contains no networking code, analytics, crash reporting or third-party SDKs (a build check enforces this). What it stores stays on the device: your settings, your personal dictionary and compiled dictionary packs, and the words it learns from your typing (words and counts only; switchable, visible and editable in the keyboard, deletable in one tap, never exported as a file, out of backups unless you opt in). Contacts names and iOS Text Replacements are read only in memory (`UILexicon`) and never written to disk. Swipes themselves aren't stored. Next-word predictions and suggestions while typing can each be switched off, since words shown on screen hint at what you wrote. Details, including what's stored where and how to check it yourself: [`docs/privacy.md`](docs/privacy.md).

## Contributing and security
Cursive is published by Accent Research LLC. Bug reports and ideas are welcome as GitHub issues; see [`CONTRIBUTING.md`](CONTRIBUTING.md) before sending a pull request. Report security or privacy problems privately, as described in [`SECURITY.md`](SECURITY.md).

## License
Apache License 2.0, see `LICENSE`. The trained model weights (release files) are Cursive's own, also Apache 2.0: the swipe encoder was trained on [FUTO's swipe dataset](https://huggingface.co/datasets/futo-org/swipe.futo.org) (MIT) and the context models on [C4](https://huggingface.co/datasets/allenai/c4) (ODC-By 1.0); see `NOTICE`. Third-party material (fonts, word lists, data) keeps its own license; see `LICENSES.md`.
