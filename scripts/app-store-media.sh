#!/bin/sh
# App Store screenshots and preview videos (docs/app-store.md → Screenshots and preview).
# Makes dedicated simulators for the sizes App Store Connect asks for (6.9" and 6.3" iPhone, iPhone Duo, 13" iPad),
# installs Cursive, makes it the keyboard, then runs AppStoreMediaUITests: Cursive swiping in
# Apple's Messages. Output: build/app-store/<device>/*.png and preview.mp4.
#
#   scripts/app-store-media.sh [iphone|iphone63|duo|ipad]...   (default: all)
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
OUT="$REPO/build/app-store"
DEFAULT_RUNTIME=$(xcrun simctl list runtimes available | sed -n 's/.* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*\)$/\1/p' | tail -1)
DEFAULT_DUO_RUNTIME=$(xcrun simctl list runtimes available | sed -n 's/.* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*-iPhone19-4\)$/\1/p' | tail -1)
RUNTIME=${CURSIVE_MEDIA_RUNTIME:-${DEFAULT_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}}
DUO_RUNTIME=${CURSIVE_DUO_RUNTIME:-${DEFAULT_DUO_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4}}

device() { # name type → UDID, creating the simulator if needed
	udid=$(xcrun simctl list devices | grep "    $1 (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
	[ -n "$udid" ] || udid=$(xcrun simctl create "$1" "$2" "$RUNTIME")
	echo "$udid"
}

run() { # kind name type preview-size
	kind=$1 name=$2 type=$3 size=$4
	udid=$(device "$name" "$type")
	dir="$OUT/$kind"
	rm -rf "$dir" && mkdir -p "$dir"
	xcrun simctl boot "$udid" 2>/dev/null || true
	xcrun simctl bootstatus "$udid" -b >/dev/null
	xcrun simctl ui "$udid" appearance light
	# Apple's marketing status bar: 9:41, full battery and signal.
	xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
		--cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
	(cd "$REPO" && xcodebuild build -scheme Cursive -destination "id=$udid" -derivedDataPath build/dd-media -quiet)
	xcrun simctl install "$udid" "$REPO/build/dd-media/Build/Products/Debug-iphonesimulator/Cursive.app"
	sh "$HERE/prepare-ui-test-simulator.sh" "$udid" >/dev/null
	test=CursiveUITests/AppStoreMediaUITests
	# The iPad: full-screen apps, not windows (a no-op on iPhones).
	(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 xcodebuild test -scheme CursiveUITests -destination "id=$udid" \
		-derivedDataPath build/dd-media -only-testing:"$test/testFullScreenApps" -quiet) >/dev/null 2>&1 ||
		echo "couldn't set full-screen apps on $kind" >&2
	# Screenshots come back as test attachments.
	# Tried twice: the iPad run fails now and then on the first launch.
	for try in 1 2; do
		rm -rf "$dir/shots.xcresult"
		if (cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 xcodebuild test -scheme CursiveUITests -destination "id=$udid" \
			-derivedDataPath build/dd-media -resultBundlePath "$dir/shots.xcresult" -only-testing:"$test/testScreenshots" -quiet); then
			break
		fi
		[ "$try" = 2 ] && { echo "screenshots failed twice on $kind" >&2; exit 1; }
	done
	# The Dark Mode shots, with the simulator itself dark: XCUIDevice's appearance stopped taking
	# effect (2026-11-24, the dark shots came out light).
	xcrun simctl ui "$udid" appearance dark
	for try in 1 2; do
		rm -rf "$dir/dark.xcresult"
		if (cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 xcodebuild test -scheme CursiveUITests -destination "id=$udid" \
			-derivedDataPath build/dd-media -resultBundlePath "$dir/dark.xcresult" -only-testing:"$test/testDarkScreenshots" -quiet); then
			break
		fi
		[ "$try" = 2 ] && { echo "dark screenshots failed twice on $kind" >&2; exit 1; }
	done
	xcrun simctl ui "$udid" appearance light
	for bundle in shots dark; do
		xcrun xcresulttool export attachments --path "$dir/$bundle.xcresult" --output-path "$dir/attachments-$bundle" >/dev/null
	done
	python3 - "$dir" <<'PY'
import json, os, shutil, sys
d = sys.argv[1]
for bundle in ("shots", "dark"):
    folder = os.path.join(d, "attachments-" + bundle)
    for test in json.load(open(os.path.join(folder, "manifest.json"))):
        for a in test["attachments"]:
            name = a["suggestedHumanReadableName"].split("_")[0]
            shutil.copy(os.path.join(folder, a["exportedFileName"]), os.path.join(d, name + ".png"))
PY
	# Landscape shots come out with their pixels turned a quarter clockwise and an EXIF tag
	# (eXIf chunk) that some viewers apply and others don't: the pixels are turned upright
	# and the tag dropped, so every viewer shows them the same (2026-11-20).
	for png in "$dir"/*landscape*.png; do
		[ -e "$png" ] || continue
		# The tag first: with it, ffprobe reports the turned size, not the stored one (2026-11-21:
		# the stored pixels were already landscape, and turning them by the reported size put
		# them sideways).
		python3 "$HERE/media/strip_exif.py" "$png"
		dims=$(ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=p=0 "$png")
		if [ "${dims%,*}" -lt "${dims#*,}" ]; then
			ffmpeg -loglevel error -y -i "$png" -vf transpose=2 "$dir/upright.png" && mv "$dir/upright.png" "$png"
		fi
	done
	rm -rf "$dir"/attachments-* "$dir/shots.xcresult" "$dir/dark.xcresult"
	# No preview size: screenshots only (the Duo: App Preview's size for it isn't known yet).
	if [ -z "$size" ]; then
		xcrun simctl status_bar "$udid" clear
		xcrun simctl shutdown "$udid" 2>/dev/null || true
		xcrun simctl delete "$udid" 2>/dev/null || true # ~28 GB kept otherwise; made again next run (2026-11-22)
		xcrun simctl delete "$udid" 2>/dev/null || true
		echo "$kind: $(ls "$dir" | tr '\n' ' ')"
		return
	fi
	# The video: the screen recorded around the test's swipes, then cut to App Preview's size.
	# Built first, so the recording only waits for the app, not the compiler.
	(cd "$REPO" && xcodebuild build-for-testing -scheme CursiveUITests -destination "id=$udid" \
		-derivedDataPath build/dd-media -quiet)
	# Recorded again (up to three times) when the test fails: it checks the typed text.
	for try in 1 2 3; do
		xcrun simctl io "$udid" recordVideo --codec h264 --force "$dir/raw.mov" 2>/dev/null &
		recorder=$!
		sleep 2
		began=$(python3 -c 'import time; print(time.time())')
		ok=1
		(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 xcodebuild test-without-building -scheme CursiveUITests \
			-destination "id=$udid" -derivedDataPath build/dd-media -only-testing:"$test/testVideo") \
			>"$dir/video.log" 2>&1 || ok=0
		kill -INT "$recorder"
		wait "$recorder" || true
		[ "$ok" = 1 ] && break
		[ "$try" = 3 ] && { echo "the preview's text came out wrong three times on $kind" >&2; exit 1; }
	done
	start=$(grep -o 'CURSIVE_MEDIA_START [0-9.]*' "$dir/video.log" | head -1 | cut -d' ' -f2)
	end=$(grep -o 'CURSIVE_MEDIA_END [0-9.]*' "$dir/video.log" | head -1 | cut -d' ' -f2)
	skip=$(python3 -c "print(max(0.0, $start - $began - 0.3))")
	length=$(python3 -c "print(min(30.0, max(15.5, $end - $start + 2.0)))")
	# App Preview: 15–30 s, the device's preview size, 30 fps, H.264 High 4.0, and an audio track
	# (App Store Connect rejects a preview without one; this one is silent).
	ffmpeg -loglevel error -y -ss "$skip" -i "$dir/raw.mov" -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 \
		-vf "scale=$size:force_original_aspect_ratio=decrease,pad=$size:(ow-iw)/2:(oh-ih)/2,fps=30" \
		-t "$length" -c:v libx264 -pix_fmt yuv420p -profile:v high -level 4.0 -c:a aac -b:a 256k -shortest \
		"$dir/preview.mp4"
	rm "$dir/video.log"
	rm "$dir/raw.mov"
	xcrun simctl status_bar "$udid" clear
	# Left booted, the media simulators starved the test simulators (2026-11-20); kept, they
	# took ~28 GB (2026-11-22): deleted, and made again by the next run.
	xcrun simctl shutdown "$udid" 2>/dev/null || true
	xcrun simctl delete "$udid" 2>/dev/null || true # ~28 GB kept otherwise; made again next run (2026-11-22)
	xcrun simctl delete "$udid" 2>/dev/null || true
	echo "$kind: $(ls "$dir" | tr '\n' ' ')"
}

[ $# -gt 0 ] || set -- iphone iphone63 duo ipad
for kind in "$@"; do
	case $kind in
	iphone) run iphone "Cursive Media iPhone 6.9" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max 886:1920 ;;
	iphone63) run iphone63 "Cursive Media iPhone 6.3" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro 886:1920 ;;
	# The Duo runs only on its own build of iOS (the "-iPhone19-4" runtime). In a subshell: sh keeps
	# an assignment made before a function call, so the next kind got the Duo's runtime (2026-11-24).
	duo) (RUNTIME=$DUO_RUNTIME run duo "Cursive Media iPhone Duo" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo "") ;;
	ipad) run ipad "Cursive Media iPad 13" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB 1200:1600 ;;
	*) echo "usage: $0 [iphone|iphone63|duo|ipad]..." >&2; exit 2 ;;
	esac
done
