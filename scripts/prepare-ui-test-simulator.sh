#!/bin/sh
# Prepares a simulator for the UI tests (CursiveUITests): installs the Debug build of the app
# and makes Cursive the selected keyboard (with the system's English one second). Run after
# building the Cursive scheme for the simulator. Usage:
#   scripts/prepare-ui-test-simulator.sh "<simulator name or UDID>"
# It also keeps the software keyboard showing when the simulator reports a hardware keyboard
# (below); if it still doesn't show, toggle it with a text field focused.
set -eu
device=${1:?simulator name or UDID}
# The newest Debug build, or CURSIVE_APP (CI builds into its own derived data).
app=${CURSIVE_APP:-$(ls -dt "$HOME"/Library/Developer/Xcode/DerivedData/Cursive-*/Build/Products/Debug-iphonesimulator/Cursive.app | head -1)}
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
xcrun simctl install "$device" "$app"
xcrun simctl spawn "$device" defaults write -g AppleKeyboards -array \
    "net.willis936.Cursive.CursiveKeyboard" "en_US@sw=QWERTY;hw=Automatic"
# Without this a fresh iPad simulator ignores the list above and shows Apple's keyboard
# (Settings sets it when a keyboard is added by hand; 2026-11-14).
xcrun simctl spawn "$device" defaults write -g AppleKeyboardsExpanded -int 1
# Keep the on-screen keyboard up when the simulator reports a hardware keyboard: the iPad
# simulator does by default, and iPadOS then hides third-party keyboards altogether.
xcrun simctl spawn "$device" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool NO
# The keyboard list is read at boot.
xcrun simctl shutdown "$device"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b >/dev/null
echo "Ready: $device"
