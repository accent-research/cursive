# Security and privacy

Cursive's promise is that what you type stays on your device: the keyboard never asks for Full Access, so iOS blocks it from the network, and the app has no networking code. A way around that, a leak of typed or learned text, or anything else that weakens it is the most serious kind of bug here.

## Reporting a problem

Please report security and privacy problems privately, not in a public issue: use GitHub's **Report a vulnerability** button (this repository's Security tab), or email **security@accentresearch.dev**, with what you found, the iOS version and device, the Cursive version (the app's About screen shows it), and the steps to reproduce it if you have them. Leave out real text you've typed; made-up examples are enough.

We aim to reply within a week. Once a fix is out, the problem is described in the release notes, with credit if you'd like it.

## Supported versions

Only the latest release gets fixes.

## What's in scope

- The keyboard extension and the Cursive app, on iOS and iPadOS 18 and later.
- The build scripts in `scripts/` and the training code in `training/`, where a problem could change what goes into the app.

What Cursive stores and where is described in [`docs/privacy.md`](docs/privacy.md).
