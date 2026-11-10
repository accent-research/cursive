# Cursive

A privacy-first swipe-to-text keyboard for iOS. Runs entirely on-device with Full Access off, so iOS itself prevents the keyboard from using the network.

Status: early development. A tap-only keyboard runs on device; swipe typing is next. See `docs/` for requirements and design notes.

## Building
1. Open `Cursive.xcodeproj` in Xcode (current release).
2. For device builds, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and set `DEVELOPMENT_TEAM` to your Apple Developer Team ID (developer.apple.com → Account → Membership details). That file is gitignored, so your Team ID never lands in the repo. Simulator builds work without it.
3. Don't choose a team in Xcode's **Signing & Capabilities** tab: Xcode would write it into the project file. Change `Signing.local.xcconfig` instead.
4. You'll also need your own bundle ID prefix and App Group if you aren't the maintainer (`net.willis936.*` and `group.net.willis936.cursive` are registered to the maintainer's team).
5. Run the `Cursive` scheme, then add the keyboard in Settings → General → Keyboard → Keyboards → Add New Keyboard. Leave **Allow Full Access** off.

## License
Apache License 2.0, see `LICENSE`. Third-party material (fonts, models, word lists) keeps its own license; see `LICENSES.md`.
