# Cursive

A privacy-first swipe-to-text keyboard for iOS. Runs entirely on-device with Full Access off, so iOS itself prevents the keyboard from using the network.

Status: early development, in daily testing on an iPhone 14 Pro Max. Swipe typing (FUTO's on-device encoder, a 173k-word dictionary and a small context model), a suggestions bar with alternatives, completions and next-word predictions, optional automatic typo correction with a Cautious / Balanced / Eager strength, and learning with a typo guard all work on the device. See `docs/` for requirements, design notes and the decision log.

## Building
1. Fetch the swipe decoder's third-party binaries (ExecuTorch frameworks, the FUTO Swipe encoder and context model, and the license texts the About screen shows; about 21 MB, pinned by version and SHA-256, kept out of git): `./scripts/fetch-swipe-deps.sh`. Without them Xcode fails with "There is no XCFramework found at …/ThirdParty/ExecuTorch/…". If Xcode was already open, close and reopen the project afterwards; it caches the missing frameworks.
2. Build the base dictionary (SCOWL word list weighted by Google Books Ngram and C4 counts; kept out of git): `./scripts/fetch-dictionary.sh`. Needs `git`, `python3`, `curl` and Xcode (it compiles the keyboard's lexicon with `swiftc`). The first run streams about 8 GB and takes a while; the reduced counts are cached in `ThirdParty/Dictionary/cache/`, so later runs are quick.
3. Open `Cursive.xcodeproj` in Xcode (current release).
4. Device builds are signed with the maintainer's team (`DEVELOPMENT_TEAM` in the project). If you aren't the maintainer, pick your own team in Xcode's **Signing & Capabilities** tab, and change the bundle ID prefix and App Group (`net.willis936.*` and `group.net.willis936.cursive` are registered to the maintainer's team). Simulator builds work as is.
5. Run the `Cursive` scheme, then add the keyboard in Settings → General → Keyboard → Keyboards → Add New Keyboard. There's no Allow Full Access switch to change: Cursive doesn't ask for Full Access, so iOS doesn't offer one.

## Privacy
Cursive never sends anything anywhere. The keyboard never asks for Full Access, so iOS blocks it from the network, and the app contains no networking code, analytics, crash reporting or third-party SDKs (a build check enforces this). What it stores stays on the device: your settings, the words it learns from your typing (words and counts only; switchable, visible and editable in the keyboard, deletable in one tap, never exported as a file, out of backups unless you opt in), and, if you turn on "Adapt to my swiping" (off by default), the swipes whose words you kept, to tune swipe ranking to you (excluded from backups, deletable in one tap). Next-word predictions and suggestions while typing can each be switched off, since words shown on screen hint at what you wrote. Details, including what's stored where and how to check it yourself: [`docs/privacy.md`](docs/privacy.md).

## License
Apache License 2.0, see `LICENSE`. Third-party material (fonts, models, word lists) keeps its own license; see `LICENSES.md`.
