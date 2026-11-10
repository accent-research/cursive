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
- Xcode project created at `Cursive/Cursive.xcodeproj`: container app `Cursive` (SwiftUI) + keyboard extension `CursiveKeyboard` (UIKit). Bundle IDs `net.willis936.Cursive[.CursiveKeyboard]`, App Group `group.net.willis936.cursive`, iOS 27.2, iPhone only, Swift 6. `RequestsOpenAccess = NO`, `IsASCIICapable = YES`. Signing team not set yet (needed for device builds).
- Tap-only keyboard working in the simulator: QWERTY + 123 + #+= layers, shift / caps lock (double-tap), backspace repeat, auto-capitalization, double-space period, dark/yellow theme. The keyboard view does its own touch handling (nearest key wins), which is where swipe capture will go.
- Simulator finding: the App Group probe reads *and writes* the shared container with Full Access off. The simulator doesn't enforce the Full Access sandbox, so this doesn't answer the open question. **Still needs the device test.**
- Xcode previews can't render inside keyboard extensions ("Previews cannot be hosted inside com.apple.keyboard-service app extensions"). Test keyboard UI in the simulator, or move views into a shared framework later if previews matter.
- Simulator setup tip: add the keyboard in Settings → General → Keyboard → Keyboards → Add New Keyboard; on iOS 27 third-party keyboards are at the bottom of that list (or search "Cursive"). Writing `AppleKeyboards` via `defaults` didn't work.
- Flattened the layout: Xcode had nested the project in its own `Cursive/` folder. The repo root now holds `Cursive.xcodeproj`, `Cursive/` (app sources) and `CursiveKeyboard/` (extension sources). Shared schemes are committed in `Cursive.xcodeproj/xcshareddata/xcschemes/` because Xcode lost its auto-created app scheme after the move.
