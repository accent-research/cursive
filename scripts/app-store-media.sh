#!/bin/sh
# App Store screenshots and preview videos (docs/app-store.md -> Screenshots and preview).
# Makes dedicated simulators for the sizes App Store Connect asks for (6.9" and 6.3" iPhone,
# iPhone Duo, 13" iPad), installs Cursive, optionally seeds an offline language pack, makes
# Cursive the keyboard, then runs AppStoreMediaUITests.
#
#   scripts/app-store-media.sh [--locale <asc_locale>] [--out <dir>] [--packs-dir <dir>]
#                              [--site-dark] [--skip-build | --build-only] [iphone|iphone63|duo|ipad]...
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
DEFAULT_RUNTIME=$(xcrun simctl list runtimes available | sed -n 's/.* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*\)$/\1/p' | tail -1)
DEFAULT_DUO_RUNTIME=$(xcrun simctl list runtimes available | sed -n 's/.* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*-iPhone19-4\)$/\1/p' | tail -1)
RUNTIME=${CURSIVE_MEDIA_RUNTIME:-${DEFAULT_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}}
DUO_RUNTIME=${CURSIVE_DUO_RUNTIME:-${DEFAULT_DUO_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4}}
DD="$REPO/build/dd-media"

LOCALE="en-US"
LOCALE_EXPLICIT=0
OUT=""
PACKS_DIR=${CURSIVE_PACKS_DIR:-"$REPO/ThirdParty/LanguagePacks"}
SKIP_BUILD=0
BUILD_ONLY=0
SITE_DARK=0
THEMES_ONLY=0
PRIVACY_ONLY=0

while [ $# -gt 0 ]; do
	case "$1" in
	--locale)
		LOCALE=${2:?missing value for --locale}
		LOCALE_EXPLICIT=1
		shift 2
		;;
	--out)
		OUT=${2:?missing value for --out}
		shift 2
		;;
	--packs-dir)
		PACKS_DIR=${2:?missing value for --packs-dir}
		shift 2
		;;
	--site-dark)
		SITE_DARK=1
		shift
		;;
	--themes-only)
		THEMES_ONLY=1
		shift
		;;
	--privacy-only)
		PRIVACY_ONLY=1
		shift
		;;
	--skip-build)
		SKIP_BUILD=1
		shift
		;;
	--build-only)
		BUILD_ONLY=1
		shift
		;;
	--)
		shift
		break
		;;
	-*)
		echo "unknown option: $1" >&2
		exit 2
		;;
	*)
		break
		;;
	esac
done

if [ -z "$OUT" ]; then
	if [ "$LOCALE_EXPLICIT" = 1 ]; then
		OUT="$REPO/build/app-store/$LOCALE"
	else
		OUT="$REPO/build/app-store"
	fi
fi

# Map App Store Connect locale -> (pack language id, AppleLanguages entry, AppleLocale entry).
resolve_locale() {
	case "$1" in
	ar-SA) PACK_LANG="ar"; APPLE_LANG="ar-SA"; APPLE_LOCALE="ar_SA" ;;
	de-DE) PACK_LANG="de"; APPLE_LANG="de-DE"; APPLE_LOCALE="de_DE" ;;
	es-ES) PACK_LANG="es"; APPLE_LANG="es-ES"; APPLE_LOCALE="es_ES" ;;
	es-MX) PACK_LANG="es"; APPLE_LANG="es-MX"; APPLE_LOCALE="es_MX" ;;
	nl-NL) PACK_LANG="nl"; APPLE_LANG="nl-NL"; APPLE_LOCALE="nl_NL" ;;
	pt-BR) PACK_LANG="pt"; APPLE_LANG="pt-BR"; APPLE_LOCALE="pt_BR" ;;
	pt-PT) PACK_LANG="pt"; APPLE_LANG="pt-PT"; APPLE_LOCALE="pt_PT" ;;
	en-US|en-GB|en-CA|en-AU|fr-FR|fr-CA|zh-Hans|zh-Hant|\
	ca|cs|da|el|fi|he|hi|hu|id|it|ja|ko|ms|no|pl|ro|ru|sk|sv|th|tr|uk|vi)
		PACK_LANG="$1"
		APPLE_LANG="$1"
		APPLE_LOCALE=$(printf '%s' "$1" | tr '-' '_')
		;;
	*)
		echo "unsupported App Store Connect locale: $1" >&2
		exit 2
		;;
	esac
}

if [ "$BUILD_ONLY" = 1 ]; then
	(cd "$REPO" && xcodebuild build-for-testing -scheme CursiveUITests \
		-destination "generic/platform=iOS Simulator" \
		-derivedDataPath "$DD" SWIFT_TREAT_WARNINGS_AS_ERRORS=YES -quiet)
	exit 0
fi

resolve_locale "$LOCALE"

if [ "$PACK_LANG" != "en-US" ] && [ ! -f "$PACKS_DIR/$PACK_LANG/$PACK_LANG.lexicon" ]; then
	echo "missing offline language pack lexicon: $PACKS_DIR/$PACK_LANG/$PACK_LANG.lexicon" >&2
	exit 1
fi

ACTIVE_UDID=""
cleanup_active_sim() {
	if [ -n "$ACTIVE_UDID" ]; then
		xcrun simctl status_bar "$ACTIVE_UDID" clear 2>/dev/null || true
		xcrun simctl shutdown "$ACTIVE_UDID" 2>/dev/null || true
		xcrun simctl delete "$ACTIVE_UDID" 2>/dev/null || true
		xcrun simctl delete "$ACTIVE_UDID" 2>/dev/null || true
		ACTIVE_UDID=""
	fi
}
trap cleanup_active_sim EXIT INT TERM

device() { # name type -> UDID, creating the simulator if needed
	udid=$(xcrun simctl list devices | grep "    $1 (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
	[ -n "$udid" ] || udid=$(xcrun simctl create "$1" "$2" "$RUNTIME")
	echo "$udid"
}

seed_language_pack() { # udid
	target_udid=$1
	[ "$PACK_LANG" = "en-US" ] && return 0
	src="$PACKS_DIR/$PACK_LANG"
	group_dir=$(xcrun simctl get_app_container "$target_udid" net.willis936.Cursive group.net.willis936.cursive)
	dst="$group_dir/LanguagePacks/$PACK_LANG"
	mkdir -p "$dst"
	cp "$src/$PACK_LANG.lexicon" "$dst/$PACK_LANG.lexicon"
	for ext in ngram conn pair; do
		if [ -f "$src/$PACK_LANG.$ext" ]; then
			cp "$src/$PACK_LANG.$ext" "$dst/$PACK_LANG.$ext"
		fi
	done
}

run_test() { # udid result_bundle_opt test_selector [log_path]
	test_udid=$1
	bundle_path=$2
	selector=$3
	if [ "$SKIP_BUILD" = 1 ]; then
		if [ -n "$bundle_path" ]; then
			(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 TEST_RUNNER_CURSIVE_MEDIA_LOCALE="$LOCALE" \
				xcodebuild test-without-building -scheme CursiveUITests -destination "id=$test_udid" \
				-derivedDataPath "$DD" -resultBundlePath "$bundle_path" -only-testing:"$selector" -quiet)
		else
			(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 TEST_RUNNER_CURSIVE_MEDIA_LOCALE="$LOCALE" \
				xcodebuild test-without-building -scheme CursiveUITests -destination "id=$test_udid" \
				-derivedDataPath "$DD" -only-testing:"$selector" -quiet)
		fi
	else
		if [ -n "$bundle_path" ]; then
			(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 TEST_RUNNER_CURSIVE_MEDIA_LOCALE="$LOCALE" \
				xcodebuild test -scheme CursiveUITests -destination "id=$test_udid" \
				-derivedDataPath "$DD" -resultBundlePath "$bundle_path" -only-testing:"$selector" -quiet)
		else
			(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 TEST_RUNNER_CURSIVE_MEDIA_LOCALE="$LOCALE" \
				xcodebuild test -scheme CursiveUITests -destination "id=$test_udid" \
				-derivedDataPath "$DD" -only-testing:"$selector" -quiet)
		fi
	fi
}

run() { # kind name type preview-size
	kind=$1 name=$2 type=$3 size=$4
	udid=$(device "$name" "$type")
	ACTIVE_UDID="$udid"
	dir="$OUT/$kind"
	if [ "$THEMES_ONLY" = 1 ] || [ "$PRIVACY_ONLY" = 1 ]; then
		mkdir -p "$dir"
	else
		rm -rf "$dir" && mkdir -p "$dir"
	fi
	xcrun simctl boot "$udid" 2>/dev/null || true
	xcrun simctl bootstatus "$udid" -b >/dev/null
	xcrun simctl ui "$udid" appearance light
	# Apple's marketing status bar: 9:41, full battery and signal.
	xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
		--cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
	if [ "$APPLE_LANG" = "en-US" ]; then
		xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "en-US"
	else
		xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "$APPLE_LANG" "en-US"
	fi
	xcrun simctl spawn "$udid" defaults write -g AppleLocale -string "$APPLE_LOCALE"
	if [ "$SKIP_BUILD" = 0 ]; then
		(cd "$REPO" && xcodebuild build-for-testing -scheme CursiveUITests -destination "id=$udid" \
			-derivedDataPath "$DD" SWIFT_TREAT_WARNINGS_AS_ERRORS=YES -quiet)
	fi
	app_path="$DD/Build/Products/Debug-iphonesimulator/Cursive.app"
	CURSIVE_APP="$app_path" sh "$HERE/prepare-ui-test-simulator.sh" "$udid" >/dev/null
	seed_language_pack "$udid"
	test=CursiveUITests/AppStoreMediaUITests
	# The iPad: full-screen apps, not windows (a no-op on iPhones).
	run_test "$udid" "" "$test/testFullScreenApps" >/dev/null 2>&1 ||
		echo "couldn't set full-screen apps on $kind ($LOCALE)" >&2
	if [ "$THEMES_ONLY" = 1 ] || [ "$PRIVACY_ONLY" = 1 ]; then
		if [ "$PRIVACY_ONLY" = 1 ]; then
			only_test="$test/testPrivacyOnly"
			only_dark_test="$test/testSiteDarkPrivacyOnly"
			only_label="privacy-only"
			only_file="5-privacy.png"
		else
			only_test="$test/testThemesOnly"
			only_dark_test="$test/testSiteDarkThemesOnly"
			only_label="themes-only"
			only_file="3-themes.png"
		fi
		for try in 1 2; do
			rm -rf "$dir/shots.xcresult"
			if run_test "$udid" "$dir/shots.xcresult" "$only_test"; then
				break
			fi
			[ "$try" = 2 ] && { echo "$only_label failed twice on $kind ($LOCALE)" >&2; exit 1; }
		done
		xcrun xcresulttool export attachments --path "$dir/shots.xcresult" --output-path "$dir/attachments-shots" >/dev/null
		python3 - "$dir" <<'PY'
import json, os, shutil, sys
d = sys.argv[1]
folder = os.path.join(d, "attachments-shots")
for test in json.load(open(os.path.join(folder, "manifest.json"))):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0]
        shutil.copy(os.path.join(folder, a["exportedFileName"]), os.path.join(d, name + ".png"))
PY
		if [ "$SITE_DARK" = 1 ] && [ "$kind" = "iphone" ]; then
			xcrun simctl ui "$udid" appearance dark
			for try in 1 2; do
				rm -rf "$dir/sitedark.xcresult"
				if run_test "$udid" "$dir/sitedark.xcresult" "$only_dark_test"; then
					break
				fi
				[ "$try" = 2 ] && { echo "site-dark $only_label failed twice on $kind ($LOCALE)" >&2; exit 1; }
			done
			xcrun xcresulttool export attachments --path "$dir/sitedark.xcresult" --output-path "$dir/attachments-sitedark" >/dev/null
			mkdir -p "$dir/site-dark"
			python3 - "$dir" <<'PY'
import json, os, shutil, sys
d = sys.argv[1]
folder = os.path.join(d, "attachments-sitedark")
for test in json.load(open(os.path.join(folder, "manifest.json"))):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0]
        shutil.copy(os.path.join(folder, a["exportedFileName"]), os.path.join(d, "site-dark", name + ".png"))
PY
			xcrun simctl ui "$udid" appearance light
		fi
		rm -rf "$dir"/attachments-* "$dir/shots.xcresult" "$dir/sitedark.xcresult"
		cleanup_active_sim
		echo "$LOCALE/$kind ($only_label): $only_file"
		return
	fi
	# Screenshots come back as test attachments.
	# Tried twice: the iPad run fails now and then on the first launch.
	for try in 1 2; do
		rm -rf "$dir/shots.xcresult"
		if run_test "$udid" "$dir/shots.xcresult" "$test/testScreenshots"; then
			break
		fi
		[ "$try" = 2 ] && { echo "screenshots failed twice on $kind ($LOCALE)" >&2; exit 1; }
	done
	# The Dark Mode shots, with the simulator itself dark: XCUIDevice's appearance stopped taking
	# effect (2026-11-24, the dark shots came out light).
	xcrun simctl ui "$udid" appearance dark
	for try in 1 2; do
		rm -rf "$dir/dark.xcresult"
		if run_test "$udid" "$dir/dark.xcresult" "$test/testDarkScreenshots"; then
			break
		fi
		[ "$try" = 2 ] && { echo "dark screenshots failed twice on $kind ($LOCALE)" >&2; exit 1; }
	done
	# Website-only dark settings pages live in site-dark/ so asc.py's *.png glob stays strictly
	# the 5 App Store Connect screenshots.
	if [ "$SITE_DARK" = 1 ] && [ "$kind" = "iphone" ]; then
		for try in 1 2; do
			rm -rf "$dir/sitedark.xcresult"
			if run_test "$udid" "$dir/sitedark.xcresult" "$test/testSiteDarkPages"; then
				break
			fi
			[ "$try" = 2 ] && { echo "site-dark screenshots failed twice on $kind ($LOCALE)" >&2; exit 1; }
		done
	fi
	xcrun simctl ui "$udid" appearance light
	for bundle in shots dark; do
		xcrun xcresulttool export attachments --path "$dir/$bundle.xcresult" --output-path "$dir/attachments-$bundle" >/dev/null
	done
	if [ "$SITE_DARK" = 1 ] && [ "$kind" = "iphone" ]; then
		xcrun xcresulttool export attachments --path "$dir/sitedark.xcresult" --output-path "$dir/attachments-sitedark" >/dev/null
		mkdir -p "$dir/site-dark"
	fi
	python3 - "$dir" "$SITE_DARK" "$kind" <<'PY'
import json, os, shutil, sys
d, site_dark, kind = sys.argv[1], sys.argv[2] == "1", sys.argv[3]
for bundle in ("shots", "dark"):
    folder = os.path.join(d, "attachments-" + bundle)
    for test in json.load(open(os.path.join(folder, "manifest.json"))):
        for a in test["attachments"]:
            name = a["suggestedHumanReadableName"].split("_")[0]
            shutil.copy(os.path.join(folder, a["exportedFileName"]), os.path.join(d, name + ".png"))
if site_dark and kind == "iphone":
    folder = os.path.join(d, "attachments-sitedark")
    for test in json.load(open(os.path.join(folder, "manifest.json"))):
        for a in test["attachments"]:
            name = a["suggestedHumanReadableName"].split("_")[0]
            shutil.copy(os.path.join(folder, a["exportedFileName"]), os.path.join(d, "site-dark", name + ".png"))
PY
	# Landscape shots come out with their pixels turned a quarter clockwise and an EXIF tag
	# (eXIf chunk) that some viewers apply and others don't: the pixels are turned upright
	# and the tag dropped, so every viewer shows them the same (2026-11-20).
	for png in "$dir"/*landscape*.png; do
		[ -e "$png" ] || continue
		# The tag first: with it, ffprobe reports the turned size, not the stored one (2026-11-21).
		python3 "$HERE/media/strip_exif.py" "$png"
		dims=$(ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=p=0 "$png")
		if [ "${dims%,*}" -lt "${dims#*,}" ]; then
			ffmpeg -loglevel error -y -i "$png" -vf transpose=2 "$dir/upright.png" && mv "$dir/upright.png" "$png"
		fi
	done
	rm -rf "$dir"/attachments-* "$dir/shots.xcresult" "$dir/dark.xcresult" "$dir/sitedark.xcresult"
	# No preview size: screenshots only (the Duo: App Preview's size for it isn't known yet).
	if [ -z "$size" ]; then
		cleanup_active_sim
		echo "$LOCALE/$kind: $(ls "$dir" | tr '\n' ' ')"
		return
	fi
	# The video: the screen recorded around the test's typing/swipes, then cut to App Preview's size.
	for try in 1 2 3; do
		began=$(python3 -c 'import time; print(time.time())')
		xcrun simctl io "$udid" recordVideo --codec h264 --force "$dir/raw.mov" 2>/dev/null &
		recorder=$!
		sleep 2
		ok=1
		(cd "$REPO" && TEST_RUNNER_CURSIVE_MEDIA=1 TEST_RUNNER_CURSIVE_MEDIA_LOCALE="$LOCALE" \
			xcodebuild test-without-building -scheme CursiveUITests \
			-destination "id=$udid" -derivedDataPath "$DD" -only-testing:"$test/testVideo") \
			>"$dir/video.log" 2>&1 || ok=0
		kill -INT "$recorder"
		wait "$recorder" || true
		[ "$ok" = 1 ] && break
		[ "$try" = 3 ] && { echo "the preview's text came out wrong three times on $kind ($LOCALE)" >&2; exit 1; }
	done
	start=$(grep -o 'CURSIVE_MEDIA_START [0-9.]*' "$dir/video.log" | head -1 | cut -d' ' -f2)
	end=$(grep -o 'CURSIVE_MEDIA_END [0-9.]*' "$dir/video.log" | head -1 | cut -d' ' -f2)
	skip=$(python3 -c "print(max(0.0, $start - $began - 0.5))")
	length=$(python3 -c "print(min(30.0, max(15.5, $end - $start + 2.0)))")
	# App Preview: 15-30 s, the device's preview size, 30 fps, H.264 High 4.0, and an audio track
	# (App Store Connect rejects a preview without one; this one is silent).
	ffmpeg -loglevel error -y -ss "$skip" -i "$dir/raw.mov" -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 \
		-vf "scale=$size:force_original_aspect_ratio=decrease,pad=$size:(ow-iw)/2:(oh-ih)/2,fps=30" \
		-t "$length" -c:v libx264 -pix_fmt yuv420p -profile:v high -level 4.0 -c:a aac -b:a 256k -shortest \
		"$dir/preview.mp4"
	rm "$dir/video.log"
	rm "$dir/raw.mov"
	cleanup_active_sim
	echo "$LOCALE/$kind: $(ls "$dir" | tr '\n' ' ')"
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
	*) echo "usage: $0 [--locale <asc_locale>] [--out <dir>] [--packs-dir <dir>] [--site-dark] [--skip-build|--build-only] [iphone|iphone63|duo|ipad]..." >&2; exit 2 ;;
	esac
done