#!/bin/sh
# Performance and accuracy numbers from the swipes a development build collected on the phone
# (item 19's repeatable check; TEMPORARY, with the swipe collection of the 0.3 test builds).
#   scripts/measure-swipes.sh <device> --split         when each build's swipes start (`t`)
#   scripts/measure-swipes.sh <device> --after <t> [--before <t>]   the report for one build's swipes
# <device> is the phone's devicectl identifier (`xcrun devicectl list devices`), or set
# CURSIVE_DEVICE and leave it out. Copies the collection off the phone into a temporary folder,
# runs `cursive_train.collected` (aggregates only: counts, rates, timings, never words), and
# deletes the copy on exit, even on failure.
# The collected swipes are the user's personal data (CLAUDE.md): ask the user before each run,
# and log the results (not the file) in docs/decisions.md.
set -eu
cd "$(dirname "$0")/.."
device="${CURSIVE_DEVICE:-}"
case "${1:-}" in
"" | -*) ;;
*) device=$1; shift ;;
esac
[ -n "$device" ] || { echo "usage: $0 <device> [--split | --after <t> [--before <t>]] [--margin m]" >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/cursive-swipes.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
    --domain-identifier net.willis936.Cursive.CursiveKeyboard \
    --source "Library/Application Support/SwipeCollection/swipes.jsonl" \
    --destination "$work/swipes.jsonl" >/dev/null
cd training
uv run python -m cursive_train.collected "$work/swipes.jsonl" "$@"
