#!/bin/sh
# Prepares a simulator for the UI tests (CursiveUITests): installs the Debug build of the app
# and makes Cursive the selected keyboard (with the system's English one second). Run after
# building the Cursive scheme for the simulator. Usage:
#   scripts/prepare-ui-test-simulator.sh "<simulator name or UDID>"
# The software keyboard must also be showing (Simulator → I/O → Keyboard → Toggle Software
# Keyboard, with a text field focused) if the simulator treats the Mac's keyboard as hardware.
set -eu
device=${1:?simulator name or UDID}
app=$(ls -dt "$HOME"/Library/Developer/Xcode/DerivedData/Cursive-*/Build/Products/Debug-iphonesimulator/Cursive.app | head -1) # newest build
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
xcrun simctl install "$device" "$app"
xcrun simctl spawn "$device" defaults write -g AppleKeyboards -array \
    "net.willis936.Cursive.CursiveKeyboard" "en_US@sw=QWERTY;hw=Automatic"
# The keyboard list is read at boot.
xcrun simctl shutdown "$device"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b >/dev/null
echo "Ready: $device"
