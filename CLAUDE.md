# Cursive

Privacy-first swipe-to-text keyboard for iOS (personal use; iPhone 14 Pro Max).

Read these before planning work:
- `docs/requirements.md` — features and the Full Access architecture constraint
- `docs/design-notes.md` — decisions, swipe engine, licenses, next steps
- `docs/decisions.md` — dated log of decisions and findings (append-only)

## Hard rules
- The keyboard extension's `RequestsOpenAccess` stays `NO`. Never turn it on to make a feature work. If a feature seems to need Full Access, stop and ask.
- No networking code anywhere: no analytics, crash reporting, or third-party SDKs that phone home, in the extension or the container app.
- Dictionaries and models ship inside the app bundle or are imported from Files. Nothing is downloaded at runtime.
- Check the license before adding any dependency, model, or word list. Prefer MIT/BSD/Apache. Ask before adding GPL or CC BY-SA material, and record what was added in `docs/design-notes.md`.
- Never learn words from fields flagged as sensitive (see private mode in `docs/requirements.md`).

## Working conventions
- Target the current release of iOS, not betas.
- Keyboard extensions have a tight memory limit. Profile on the real device early and often.
- Use the Xcode MCP tools (configured in `.mcp.json`; enable external agents in Xcode → Settings → Intelligence) for builds, tests, previews, and `DocumentationSearch` for Apple API lookups.

## Shared context
This repo's `docs/` folder is the single source of truth for both coding sessions and planning chats.
- When a decision is made or something is learned (e.g. a device test result), add a dated entry to `docs/decisions.md`, and update `requirements.md` / `design-notes.md` if the plan changed.
- Keep entries short and self-contained so a session with no other context can pick them up.
