#!/bin/sh
# Times and measures context models of several sizes and precisions on a device or simulator
# (docs/training-plan.md → Neural context model for 0.5): exports random-weight copies
# (training/cursive_train/lm_bench.py) into CursiveTests/ContextBenchmark/ (gitignored), runs
# ContextModelBenchmarkTests there, prints its table, then removes the copies so ordinary test runs
# don't carry them. The phone must be unlocked. Needs uv (the training/ environment) and macOS.
# On the user's iPhone only with their explicit permission, scope and time box first (CLAUDE.md).
# On a phone in use: every run reinstalls the app, which kills the running keyboard (it looks like a
# crash; say so first), and leaves the test build installed with the copies inside it: afterwards
# delete the built Cursive.app in DerivedData, rebuild and install the normal build (never uninstall:
# that deletes the user's learned words).
#
# Usage: scripts/benchmark-context-models.sh <destination id> [shapes, e.g. 128x2 256x2 ...]
set -eu

DEVICE=${1:?usage: scripts/benchmark-context-models.sh <destination id> [shapes...]}
shift
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BENCH="$ROOT/CursiveTests/ContextBenchmark"
trap 'rm -rf "$BENCH" "${OUT:-}"' EXIT
cd "$ROOT/training"
if [ $# -gt 0 ]; then
	uv run python -m cursive_train.lm_bench --out "$BENCH" --shapes "$@"
else
	uv run python -m cursive_train.lm_bench --out "$BENCH"
fi
cd "$ROOT"
# Build once, then one test process per model (clean memory numbers).
xcodebuild build-for-testing -scheme Cursive -destination "id=$DEVICE" -allowProvisioningUpdates \
	-derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Cursive-claude" 2>&1 |
	grep -E "error:|BUILD|TEST BUILD" || true
OUT=$(mktemp)
header=""
for package in "$BENCH"/Bench*.mlpackage; do
	name=$(basename "$package" .mlpackage)
	TEST_RUNNER_CURSIVE_BENCH_MODEL=$name xcodebuild test-without-building -scheme Cursive -destination "id=$DEVICE" \
		-derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Cursive-claude" \
		"-only-testing:CursiveTests/ContextModelBenchmarkTests" 2>&1 |
		grep -E "BENCH|error:|TEST EXECUTE FAILED" | sed 's/^.*BENCH /BENCH /' > "$OUT" || true
	[ -n "$header" ] || { header=1; grep "BENCH model" "$OUT" || true; }
	grep -v "BENCH model" "$OUT" || true
done
