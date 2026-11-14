# App Store Connect and TestFlight

What Cursive needs in App Store Connect, ready to paste (2026-11-14). The privacy wording comes from `privacy.md`; keep the two in step.

## One-time setup (the developer, at appstoreconnect.apple.com)

1. **Bundle IDs.** Xcode's automatic signing has already registered `net.willis936.Cursive` and `net.willis936.Cursive.CursiveKeyboard` (and the App Group `group.net.willis936.cursive`) under the team when it first signed a device build. Check them under developer.apple.com → Certificates, Identifiers & Profiles → Identifiers; nothing to create by hand.
2. **The app record.** App Store Connect → Apps → + → New App: platforms iOS (iPad comes with it), name (below), primary language English (U.S.), bundle ID `net.willis936.Cursive`, SKU (any private string, e.g. `cursive`), full access. The keyboard ships inside the app; it gets no record of its own.
3. **Upload a build:** `scripts/testflight.sh --upload` (archives a Release build, build number = commit count, signs and uploads with the App Store Connect API key in the gitignored `scripts/appstoreconnect.env`, else the Xcode account). Processing takes a few minutes to an hour; the build then appears under TestFlight.
4. **Internal testing** (the developer and App Store Connect users on the team, up to 100): add them to an internal group; no review.
5. **External testing** (anyone else, by email or public link, up to 10,000): create an external group, add the build, fill in the Test Information below. The first build of each version goes through a short beta review. Testers install the TestFlight app and use their own Apple ID; no developer mode, no device registration.

Builds expire 90 days after upload.

## Scripts

- `scripts/testflight.sh [--upload]`: archive and export or upload. The first upload went through Xcode's Organizer (2026-11-14: the App Manager key can't use cloud-managed distribution certificates; start Xcode from the Dock, not a terminal, or Homebrew's rsync breaks packaging).
- `scripts/asc.py builds | what-to-test <build> <text> | groups`: the App Store Connect API with the same key (`uv run --no-project --with 'pyjwt[crypto]' python scripts/asc.py …`). Inviting team users needs an Admin key or the website.

## Test Information (TestFlight → Test Information)

- **Beta app description:**
  > Cursive is a privacy-first swipe keyboard. It works with Full Access turned off, so iOS itself keeps it off the network; it has no analytics, ads or tracking. After installing, add it in Settings → General → Keyboard → Keyboards → Add New Keyboard → Cursive, then switch to it with the globe key.
- **What to test** (per build; edit each time):
  > Swiping and tapping in everyday apps; the suggestions bar (live preview while swiping, corrections, next-word predictions); Settings in the Cursive app. On iPad: Keys → iPad keys (Full width, Compact, Split; on Split, try words with both thumbs). Report anything that types the wrong thing, lags, or doesn't appear.
- **Feedback email:** the developer's (entered in App Store Connect, not kept here).
- **Marketing URL:** optional.
- **Privacy policy URL:** required for external testing. Publish `privacy.md` at a stable public URL first (the repo is private; see the open item below).
- **Sign-in required:** No.

## App Privacy

- **Data Not Collected.** Cursive sends nothing off the device (`privacy.md`).
- **Export compliance:** set in the build (`ITSAppUsesNonExemptEncryption` = NO): the app uses no encryption of its own, so App Store Connect doesn't ask per build.

## Listing (for the App Store later; TestFlight doesn't need it)

- **Name:** Cursive Swipe (the app record, 2026-11-14; "Cursive" was taken). The name under the icon is still "Cursive".
- **Subtitle (30 characters):** Private swipe keyboard
- **Category:** Utilities (set in the build as `LSApplicationCategoryType`); secondary: Productivity.
- **Age rating:** 4+ (no objectionable content; the keyboard types whatever the user writes).
- **Keywords (100 characters):** swipe,keyboard,privacy,offline,glide,typing,dvorak,colemak,ipad,split,one-handed
- **Description:** start from the listing text in `privacy.md`, then the features in `requirements.md`.
- **Support URL:** required for the App Store (not TestFlight): a page or the public repo once it's public.

## Open

- **Hosting the privacy policy** (needed before external testing): the repo is private, so it needs a public page, e.g. GitLab or GitHub Pages, or a page on the developer's own site. The developer's choice.
