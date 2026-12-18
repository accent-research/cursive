#!/bin/bash
# Unit or UI tests on the simulator plan (CLAUDE.md), for the release workflow on the CI machine
# (.github/workflows/release.yml; 2026-11-28). Builds once, then tests on each simulator that exists.
#
#   SIMULATORS="Cursive CI iPhone 18 Pro Max,Cursive CI iPhone SE iOS18.0" scripts/ci-test.sh unit|ui
#
# unit: the Cursive scheme (CursiveTests), all simulators at once.
# ui:   the CursiveUITests scheme, one simulator after another and without parallel testing (the
#       documented way: they share the keyboard), each prepared by prepare-ui-test-simulator.sh.
# Swift warnings are errors in these builds, as in ci.yml (user, 2026-11-28: "so main stays tidy").
# Derived data in CURSIVE_DERIVED_DATA (default ~/cursive-ci/DerivedData); logs and result bundles in
# RUNNER_TEMP (or a temporary folder), so repeated runs don't grow the disk.
set -euo pipefail
cd "$(dirname "$0")/.."
kind=${1:?usage: scripts/ci-test.sh unit|ui}
dd=${CURSIVE_DERIVED_DATA:-$HOME/cursive-ci/DerivedData}
if [ -n "${RUNNER_TEMP:-}" ]; then tmp=$RUNNER_TEMP; own_tmp=0
else tmp=$(mktemp -d); own_tmp=1; fi
IFS=, read -ra wanted <<< "${SIMULATORS:?set SIMULATORS (comma-separated names)}"
sims=() ids=()
tidy() {
    local rc=$?
    shopt -s nullglob
    local id data
    for id in "${ids[@]+"${ids[@]}"}"; do
        xcrun simctl shutdown "$id" 2>/dev/null || true
        data="$HOME/Library/Developer/CoreSimulator/Devices/$id/data"
        rm -rf "$data/tmp/"* "$data/Library/Logs/"* \
            "$data/Library/Application Support/PRBPosterExtensionDataStore/"* \
            "$data/private/var/MobileAsset/"* \
            "$data/Library/Caches/com.apple.mobileassetd/"* \
            "$data/Containers/Data/Application/"*/tmp/* \
            "$data/Containers/Shared/AppGroup/"*/tmp/* 2>/dev/null || true
    done
    rm -rf "$dd/Logs"
    [ "$own_tmp" = 1 ] && [ "$rc" = 0 ] && rm -rf "$tmp" || true
}
trap tidy EXIT
for s in "${wanted[@]}"; do
    # By ID: xcodebuild's test-without-building didn't match these names (2026-11-28).
    udid=$(xcrun simctl list devices | grep "    $s (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
    if [ -n "$udid" ]; then sims+=("$s"); ids+=("$udid")
    else echo "::warning::simulator \"$s\" isn't on this machine; skipped"; fi
done
[ ${#sims[@]} -gt 0 ] || { echo "::error::none of the simulators exist"; exit 1; }

summary='Test run with|failed after|Executed [0-9]+ tests|TEST (BUILD|EXECUTE) (SUCCEEDED|FAILED)|error:'
case "$kind" in
unit)
    dest=()
    for id in "${ids[@]}"; do dest+=(-destination "id=$id"); done
    xcodebuild -project Cursive.xcodeproj -scheme Cursive -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$dd" SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build-for-testing 2>&1 | tee "$tmp/unit-build.log" | grep -E "$summary"
    # At most two simulators at once, as in ci.yml (memory).
    xcodebuild -project Cursive.xcodeproj -scheme Cursive -derivedDataPath "$dd" "${dest[@]}" \
        -maximum-concurrent-test-simulator-destinations 2 \
        -resultBundlePath "$tmp/unit.xcresult" test-without-building 2>&1 | tee "$tmp/unit.log" | grep -E "$summary"
    ;;
ui)
    xcodebuild -project Cursive.xcodeproj -scheme CursiveUITests -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$dd" SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build-for-testing 2>&1 | tee "$tmp/ui-build.log" | grep -E "$summary"
    export CURSIVE_APP="$dd/Build/Products/Debug-iphonesimulator/Cursive.app"
    # Every simulator runs even after one fails, so one night shows every failure (2026-12-01:
    # a failure on the Duo had stopped the run before the iPhone SE).
    failed=()
    for i in "${!sims[@]}"; do
        s=${sims[$i]} id=${ids[$i]}
        echo "== UI tests on $s"
        sh scripts/prepare-ui-test-simulator.sh "$id" >/dev/null
        if ! xcodebuild -project Cursive.xcodeproj -scheme CursiveUITests -derivedDataPath "$dd" \
            -destination "id=$id" -parallel-testing-enabled NO \
            -resultBundlePath "$tmp/ui-${s// /-}.xcresult" test-without-building 2>&1 \
            | tee "$tmp/ui-${s// /-}.log" | grep -E "$summary"
        then
            failed+=("$s")
        fi
        xcrun simctl shutdown "$id" 2>/dev/null || true
    done
    if [ ${#failed[@]} -gt 0 ]; then
        printf '::error::UI tests failed on: %s\n' "$(IFS=,; echo "${failed[*]}")"
        exit 1
    fi
    ;;
*) echo "usage: scripts/ci-test.sh unit|ui" >&2; exit 2 ;;
esac
