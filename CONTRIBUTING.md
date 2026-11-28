# Contributing

Thanks for your interest in Cursive. It's a small project, published by Accent Research, LLC and maintained by one person, so contributions are reviewed as time allows and may be declined if they don't fit the plan in `docs/`.

## Issues

Bug reports and ideas are welcome as GitHub issues. For a bug, say what you did, what you expected and what happened, with the iOS version, the device and the Cursive version (the app's About screen shows it). Please don't paste real text you've typed or your learned words: made-up examples are enough. Security and privacy problems go privately instead (GitHub's Report a vulnerability, or security@accentresearch.dev); see [`SECURITY.md`](SECURITY.md).

## Pull requests

Open an issue first for anything bigger than a small fix, so we can agree on the approach before you spend time on it. Then:

- Read `docs/requirements.md` and `docs/design-notes.md` for the area you're changing, and search `docs/decisions.md` for earlier decisions about it. They stand unless we agree to change them.
- Keep a pull request to one change, with a test for it: a reported bug gets a test that reproduces it (`KeyboardBehaviorTests` for keyboard behaviour). The unit tests (`Cursive` scheme) must pass; run the UI tests (`CursiveUITests` scheme) too if you changed what's on screen.
- The build runs SwiftLint; fix what it reports rather than disabling rules.

## Rules that aren't negotiable

These protect the privacy promise and keep Cursive releasable on the App Store:

- The keyboard never asks for Full Access (`RequestsOpenAccess` stays `NO`).
- No networking code anywhere: no analytics, crash reporting, or SDKs that phone home, in the keyboard or the app. The SwiftLint `no_networking_*` rules enforce this.
- Nothing is downloaded at run time. Dictionaries and models ship in the app bundle, built or fetched at development time by a script in `scripts/`, pinned by version and SHA-256. Third-party data and binaries never go into git.
- Licenses: anything bundled must allow App Store distribution. No non-commercial material, and no GPL/LGPL or other copyleft code. Record every third-party item in `LICENSES.md`.

## License

Cursive is licensed under the Apache License 2.0 (`LICENSE`). By sending a contribution you agree that it's licensed under the same terms (section 5 of the license), and that you have the right to contribute it.
