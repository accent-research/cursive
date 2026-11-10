# Cursive

A privacy-first swipe-to-text keyboard for iOS. Runs entirely on-device with Full Access off, so iOS itself prevents the keyboard from using the network.

Status: early development. A tap-only keyboard runs on device; swipe typing is next. See `docs/` for requirements and design notes.

## Building
1. Open `Cursive.xcodeproj` in Xcode (current release).
2. Device builds are signed with the maintainer's team (`DEVELOPMENT_TEAM` in the project). If you aren't the maintainer, pick your own team in Xcode's **Signing & Capabilities** tab, and change the bundle ID prefix and App Group (`net.willis936.*` and `group.net.willis936.cursive` are registered to the maintainer's team). Simulator builds work as is.
3. Run the `Cursive` scheme, then add the keyboard in Settings → General → Keyboard → Keyboards → Add New Keyboard. Leave **Allow Full Access** off.

## License
Apache License 2.0, see `LICENSE`. Third-party material (fonts, models, word lists) keeps its own license; see `LICENSES.md`.
