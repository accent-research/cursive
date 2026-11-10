# Cursive

Privacy-first swipe-to-text keyboard for iOS (personal use; iPhone 14 Pro Max).

Read these before planning work:
- `docs/requirements.md` — features and the Full Access architecture constraint
- `docs/design-notes.md` — decisions, swipe engine, licenses, next steps
- `docs/decisions.md` — dated log of decisions and findings (append-only)
- `LICENSES.md` — every third-party item and its license

## Hard rules
- The keyboard extension's `RequestsOpenAccess` stays `NO`. Never turn it on to make a feature work. If a feature seems to need Full Access, stop and ask.
- No networking code anywhere: no analytics, crash reporting, or third-party SDKs that phone home, in the extension or the container app.
- Dictionaries and models ship inside the app bundle or are imported from Files. Nothing is downloaded at runtime.
- Check the license before adding any dependency, model, word list, font, or other asset. Prefer MIT/BSD/Apache/OFL. Ask before adding GPL or CC BY-SA material. Record every third-party item in `LICENSES.md` (with its license text in the repo if it's committed), and note the decision in `docs/decisions.md`.
- Never learn words from fields flagged as sensitive (see private mode in `docs/requirements.md`).
- Keep personal and private details out of the repo: no Team ID (it lives in the gitignored `Config/Signing.local.xcconfig`), no private hostnames or network info. Never add `DEVELOPMENT_TEAM` to `project.xcproj`. Xcode re-adds it when signing settings are touched; a local pre-commit hook (`.git/hooks/pre-commit`, not versioned) blocks commits that add it, the Team ID, or private-network hostnames. If it fires, remove the line rather than bypassing.

## Working conventions
- Target the current release of iOS, not betas.
- Keyboard extensions have a tight memory limit. Profile on the real device early and often.
- Simulate on the iPhone 14 Pro Max simulator to match the real device.
- The Xcode MCP tools can't sign device builds (their background service doesn't see the Apple account). Build for the iPhone with `xcodebuild -scheme Cursive -destination 'id=<device>' -allowProvisioningUpdates build` and install with `xcrun devicectl device install app`.
- Use the Xcode MCP tools (configured in `.mcp.json`; enable external agents in Xcode → Settings → Intelligence) for builds, tests, previews, and `DocumentationSearch` for Apple API lookups.

## Shared context
This repo's `docs/` folder is the single source of truth for both coding sessions and planning chats.
- When a decision is made or something is learned (e.g. a device test result), add a dated entry to `docs/decisions.md`, and update `requirements.md` / `design-notes.md` if the plan changed.
- Keep entries short and self-contained so a session with no other context can pick them up.
