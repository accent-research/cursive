# Cursive

Privacy-first swipe-to-text keyboard for iOS (personal use; iPhone 14 Pro Max).

Read these before planning work:
- `docs/requirements.md` — features and the Full Access architecture constraint
- `docs/design-notes.md` — decisions, swipe engine, licenses, next steps
- `docs/decisions.md` — dated log of decisions and findings (append-only)
- `LICENSES.md` — every third-party item and its license
- `docs/training-plan.md` — training our own swipe models (`training/`, not part of the app build)
- `docs/dictionary-plan.md` — the plan for a better starting dictionary (C4, optionally wordfreq)
- **`LOCAL.md`** (gitignored, at the repo root): machine and workspace details kept out of git, such as how the folder is shared between machines and its pitfalls. Read it first if it exists; put such details there, not in the repo (user, 2026-11-14).
- **On the Linux training machine (RX 9070)**: read `training/README.md` → "Linux, RX 9070 (ROCm): setup checklist" first. The repo folder there is shared with the Mac (a synced folder): no git writes from that machine, and keep its Python environment outside the folder.
- `docs/privacy.md` (what's stored, the App Store label), `docs/app-store.md` (App Store Connect, TestFlight), `training/README.md` (training machines)

## Before acting (user, 2026-11-14: "there are important instructions in the documentation that must be followed")
The docs hold rules this file doesn't repeat. Read the section for an area before acting in it, not only before planning:
- **Version, release, tag, TestFlight upload:** `docs/design-notes.md` → Versioning, then `docs/app-store.md`. Follow them step by step.
- **Any area:** search `docs/decisions.md` for earlier decisions on it first; they stand until the user changes them.
- **Never change a documented rule or decision on your own** (versioning, licenses, privacy, UI rules, test conventions). If one looks unclear or wrong, say so and propose the change; change it only when the user agrees.
- **Outward actions** (TestFlight uploads, inviting testers, App Store Connect changes, GitHub releases, force pushes, making the repo public): confirm with the user each time unless they've asked for that exact action.
- **The user's iPhone** (user, 2026-11-24: "Do not ever take over my phone for prolonged periods without getting very explicit permission from me first with very clear boundaries on what is going on and a strict time box on it"): beyond a single install the user asked for, never run tests, benchmarks or repeated installs on it without asking first: what will run, what they'll see (each reinstall kills the keyboard), a strict time box, and how it's undone. A general request is not permission.
- **Simulators the user may be using** (the one shown in the simulator panel): don't run UI tests on them or reboot them without saying so; automated runs go to dedicated "Cursive …" simulators.
- **Tests:** a bug the user reports gets a test that reproduces it before the fix (`KeyboardBehaviorTests` and the harness for keyboard behaviour; `ReportedCornerCaseTests` for cases with no other home).
- **Worktrees:** copy the fetched folders (`CursiveKeyboard/Lexicon`, `CursiveKeyboard/SwipeModels`, `CursiveKeyboard/Emoji`, `CursiveKeyboard/OffensiveWords`, `ThirdParty/*`), never symlink them (`design-notes.md` → Tooling).
- **The training machine:** `training/remote.sh`; host names and users only in `~/.ssh/config` and the gitignored `training/remote.env`; `training/data/` and `training/runs/` sync between the machines on purpose, so don't move or delete them.

## Hard rules
- The keyboard extension's `RequestsOpenAccess` stays `NO`. Never turn it on to make a feature work. If a feature seems to need Full Access, stop and ask.
- No networking code anywhere: no analytics, crash reporting, or third-party SDKs that phone home, in the extension or the container app. SwiftLint enforces this with `no_networking_*` error rules in `.swiftlint.yml`, run on every Xcode build by a script phase on `CursiveKeyboardKit`; never disable or weaken them. The one exception (user decision 2026-11-11): `Cursive/ExternalLinks.swift` may hold web addresses of pages the user opens in Safari by tapping a link (the word-list sources); `no_url_literals` exempts that file only. Don't add other files to the exemption, and never load those addresses from code.
- Dictionaries and models ship inside the app bundle or are imported from Files. Nothing is downloaded at runtime.
- Third-party data and binaries stay out of git. Fetch them at development time with a script, pinned by version/commit and SHA-256: `scripts/fetch-dictionary.sh` (SCOWL word list, Google Books Ngram and C4 weights), `scripts/build-context-ngrams.sh` (the n-gram context model from pinned C4 shards), `scripts/fetch-emoji.sh` (Unicode emoji list and CLDR names), `scripts/fetch-offensive-words.sh` (LDNOOBW's list for Learning → Offensive words); `scripts/fetch-models.sh` (our own trained models, from the GitHub release files; or build them from a training checkpoint with `scripts/export-cursive-encoder.sh` / `export-cursive-context.sh`). Add any new source to a script like these, never as an app-side download.
- Plan for App Store release: anything bundled in the app must be compatible with App Store distribution. Check the license before adding any dependency, model, word list, font, or other asset. Prefer MIT/BSD/Apache/OFL/CC BY/public domain. No non-commercial (CC BY-NC) material anywhere in the app, and no share-alike or copyleft *code* (GPL, LGPL) or models trained on share-alike text. Share-alike *data files* (CC BY-SA word lists and frequencies, e.g. wordfreq, Wiktionary) may be bundled (user decision 2026-11-12) if they stay separate data files, never compiled into code, the file built from them is released under the same license, with attribution in the app, and published unencrypted with the open repo (the fetch script reproduces it). Ask before using other share-alike material anywhere (e.g. as a sample file for the Files import). Record every third-party item in `LICENSES.md` (with its license text in the repo if it's committed), and note the decision in `docs/decisions.md`.
- The user's own swipe samples (on the phone, or copied off it for tests or training) are personal data. Claude may copy them off the phone and analyse them, including reading individual swipes, only after asking the user in chat and getting a yes **each time** (say what will be looked at and why); permission doesn't carry over to later analyses or sessions. Without that, never read, print, grep or quote them, and only run scripts on them that print aggregate numbers (counts, accuracy, timings). Keep them out of the repo and delete copies when done.
- Never learn words from fields flagged as sensitive (see private mode in `docs/requirements.md`).
- Keep private network details out of the repo: no private hostnames, machine names (say "the training machine", "the Mac") or network info. Hardware models (the Mac, the GPU) may be named where research docs need them (user, 2026-11-14).
- The repo is private for now and will be made public later. Before it goes public, scrub personal information from the docs **and from all of git history** (rewrite with `git filter-repo`, like the 2026-11-11 license rewrite): go through every flagged item with the user, since they decide what stays. Until then, avoid adding personal details beyond what the docs need.
- The Team ID is committed: it's `DEVELOPMENT_TEAM` in `project.xcproj`, where Xcode puts it. Don't try to hide it.

- `docs/privacy.md` is the user-facing privacy statement (README, App Store listing, privacy policy). Any change to what is read, stored, backed up, or how it's deleted must update it in the same commit, and must keep the App Store label at "Data Not Collected".

## Working conventions
- Supported: iOS/iPadOS 18.0 and later (user, 2026-11-22; was 26.0). Build against the current release, not betas; guard newer APIs with `#available`. Before a release, run the unit tests on the simulator plan below; the iOS 18.0 runtime is the developer.apple.com download (Xcode can't fetch it).
- UI rules (user, 2026-11-13): a long list goes at the bottom of its page, with every button and row above it. Any button that resets settings or deletes user data asks for confirmation first (a dialog in the app; in the keyboard, which can't show alerts, a second tap on the armed row). Swipe-to-delete on a single list row is confirmation enough.
- Keyboard extensions have a tight memory limit. Profile on the real device early and often.
- Simulator plan (user, 2026-11-27; replaced "simulate on the iPhone 14 Pro Max"): the newest 6.9" and 6.3" iPhones ("Cursive iOS27 iPhone 18 Pro Max", "… iPhone 18 Pro"), the iPhone Duo ("Cursive iPhone Duo", its own runtime), one large iPad ("Cursive iOS27 iPad Pro 13") on the current iOS, the iPad mini on iOS 26 ("Cursive iOS26 iPad mini", iOS 26.5: small iPad and the iOS 26 line in one; user, 2026-11-27), and the iPhone SE on the oldest supported iOS ("Cursive iOS18.0 iPhone SE": small screen and iOS 18 in one; an iPhone Xs only if the SE can't run the oldest iOS). Unit and UI tests before a release run on all of them; CI runs the same set on the CI machine ("Cursive CI …"; `design-notes.md` → CI). The real device (a 14 Pro Max) is where its size is checked. Keep simulator storage light: no other simulators or runtimes without asking, and delete the ones the plan stops using.
- The Xcode MCP tools can't sign device builds (their background service doesn't see the Apple account). Build for the iPhone with `xcodebuild -scheme Cursive -destination 'id=<device>' -allowProvisioningUpdates build` and install with `xcrun devicectl device install app`.
- Use the Xcode MCP tools (configured in `.mcp.json`; enable external agents in Xcode → Settings → Intelligence) for builds, tests, previews, and `DocumentationSearch` for Apple API lookups.

## Shared context
This repo's `docs/` folder is the single source of truth for both coding sessions and planning chats.
- When a decision is made or something is learned (e.g. a device test result), add a dated entry to `docs/decisions.md`, and update `requirements.md` / `design-notes.md` if the plan changed.
- Keep entries short and self-contained so a session with no other context can pick them up.
