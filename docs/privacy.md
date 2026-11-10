# Cursive privacy

**Short version:** Cursive never sends anything anywhere. The keyboard runs with **Allow Full Access off**, so iOS itself stops it from using the network. The app that comes with it contains no networking code at all: no analytics, no crash reporting, no ads, no third-party SDKs. Everything Cursive knows stays on your iPhone, and you can see, switch off or delete it.

This page is written for users and kept accurate for every release. Developers: if a change touches what is stored, where, or for how long, update this page in the same commit (see `CLAUDE.md`).

Last reviewed: 2026-11-10.

## What iOS guarantees

Third-party keyboards on iOS run in a restricted mode unless you turn on **Allow Full Access** in Settings. Cursive never asks for it and works fully without it. In this mode iOS prevents the keyboard from:

- using the network, so it can't send what you type anywhere, even if it wanted to;
- writing to storage it shares with the Cursive app, so what the keyboard records stays inside the keyboard.

In fields marked as passwords, iOS swaps in Apple's own keyboard, so Cursive never sees them.

## What Cursive reads while you type

To rank swipe candidates ("its" or "it's"?), the keyboard reads the words of the current sentence before the cursor. This happens in memory, for the swipe being decoded, and isn't stored.

## What Cursive stores

| What | Where | When | Contains | Backed up by iOS? | How to remove |
|---|---|---|---|---|---|
| **Settings** (key repeat, word delete, hold time, cursor speed) | Shared between the app and keyboard (the app writes, the keyboard reads) | Always | Your setting values only | Yes, like any app's settings | Reset in the app, or delete the app |
| **Swipe log** (developer and testing aid) | Inside the keyboard only | **Off by default.** Only while you turn it on (record button in the keyboard's top bar) | Each swipe's shape and timing, the date, and the words the keyboard offered for it, which includes the word you swiped | **No** (excluded from backups) | Turn it off to stop recording. A clear button and viewer aren't built yet; until then, deleting the app removes the log |
| **Decoder readout switch** (debugging) | Inside the keyboard only | When you long-press the record button | On/off only | Yes | Long-press again, or delete the app |

The swipe log is never written in sensitive fields (see below), stops growing at 5 MB, and is stored with iOS file protection.

### Planned (not built yet)

These are designed and will be documented in detail here when they ship:

- **Personal dictionary:** words you add on purpose (or import from a file in the Files app). Stored where the app and keyboard can both read it, and exportable from the app so you can move it to a new phone.
- **Learning:** the keyboard noting which words you use and which suggestions you pick, to rank them better. Words and counts only, never phrases or sentences.
  - A **Learning** switch to turn it off entirely, and **private mode** to pause it temporarily (which turns on by itself in sensitive fields).
  - **Delete learned data** wipes it immediately from the keyboard (or from the app, which asks the keyboard to wipe it the next time it opens).
  - Learned data stays inside the keyboard, and there is deliberately **no way to export it as a file**: a file of your typing habits is too easy to leak. To carry it to a new phone, an optional **Include learned data in device backups** setting (off by default) lets your encrypted iPhone backup bring it along.
  - Everything learned will be visible and editable in the keyboard's settings.

## Sensitive fields

Nothing is logged (and, once learning exists, nothing is learned) when the app you're typing in marks the field as sensitive: passwords (iOS uses its own keyboard there anyway), one-time codes, credit card numbers and security codes, usernames, email addresses, URLs, web-search fields, and number, phone and decimal keypads. iOS has no general "don't learn from this field" signal, so this relies on how the app labels its fields.

## The Cursive app

The app is where you change settings and try the keyboard. It contains no networking code: the project's build fails if networking APIs or web addresses appear in the source. iOS still shows a **Cellular Data** switch for every installed app; it's iOS's own control, not something Cursive uses or asked for. The "Try it" text box keeps nothing once you leave the app.

## Dictionaries and models

The word list, its frequencies and the swipe-recognition models (FUTO Swipe) are built into the app. Nothing is downloaded after you install it. Extra dictionaries will only ever come from files you choose in the Files app.

## Check it yourself

- **Settings → Privacy & Security → App Privacy Report** (turn it on and use Cursive for a while): Cursive should never appear with network activity.
- **Settings → General → Keyboard → Keyboards → Cursive:** Allow Full Access should be off. Cursive works the same either way, and never asks you to turn it on.
- Cursive's code is licensed under the Apache License 2.0. Once the source is published, anyone can read it, including the build check that forbids networking code.

## Deleting everything

Deleting the Cursive app removes the keyboard and everything it stored on the iPhone. Copies inside your existing iPhone backups follow those backups' own lifetime, and the swipe log is never in them.

## App Store

These notes keep the store listing consistent with the above.

- **App Privacy ("nutrition label"):** **Data Not Collected.** Apple counts data as collected only when it's sent off the device; Cursive sends nothing. Revisit this if anything ever changes, but the plan is that it never will.
- **Privacy policy URL** (required for every app): publish this page, or a copy of it, at a stable URL.
- **Privacy manifest** (`PrivacyInfo.xcprivacy`, required): not added yet. Before submitting, add one for the app and the keyboard that declares no tracking and no collected data, and lists the "required reason" APIs Cursive uses (for example `UserDefaults` for settings and file-metadata calls used when opening the bundled dictionary), with Apple's reason codes checked at that time. Check the bundled ExecuTorch libraries too.
- **Listing text (draft; the learning sentence describes planned features, so trim it if they haven't shipped):**

  > Cursive is a swipe keyboard that keeps what you type on your iPhone. It works with Full Access turned off, so iOS itself blocks it from the network, and the app has no analytics, ads or tracking. Learning is optional, visible, and can be wiped with one tap. Swipe recognition is powered by "FUTO Swipe" technology.
