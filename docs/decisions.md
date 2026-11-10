# Decisions and findings log

Append-only. Newest at the bottom. One dated entry per decision or finding; link to code or docs where useful.

## 2026-11-09
- Name: **Cursive**.
- Full Access stays off; OS-enforced no-network guarantee for the keyboard.
- Enrolled in the paid Apple Developer Program; personal use only for now.
- Swipe engine: start with FUTO models + our own beam search; train our own encoder on FUTO's MIT dataset later.
- Requirements captured (`requirements.md`): versioned dictionary packs, personal dictionary with add-word button, visible/editable learning, private mode (manual + automatic for sensitive fields), editable themes with dark/yellow default, system dictation only.
- Settings UI likely lives inside the keyboard because the extension can't write to the shared container without Full Access. **Open question:** what can the extension read from the shared App Group container without Full Access? Test on device first.
- Mac dev tools: SwiftFormat, SwiftLint, xcbeautify (all MIT), installed via Homebrew and listed in `Brewfile` (`brew bundle`). Configs in `.swiftformat` and `.swiftlint.yml`. Use SwiftFormat, not Apple's bundled `swift format`, so the two don't fight.
- Xcode MCP bridge now connects.
