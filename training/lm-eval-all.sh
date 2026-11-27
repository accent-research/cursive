#!/bin/sh
# Every evaluation of a context model checkpoint, at 16- and 8-bit weights, on the Mac
# (docs/training-plan.md → Neural context model for 0.5): ranking near misses, swipes in context
# (swipe-1 dev and test, ClearFlow, KASROZ), and autocorrect blended (the evaluation's context
# queries scored, then AutocorrectTuningTests.blendASecondContextModel on a simulator).
#
#   training/lm-eval-all.sh <queries.jsonl> <simulator id> runs/<config>/<time>/best.pt ...
#
# <queries.jsonl>: from AutocorrectTuningTests.dumpContextQueries (CURSIVE_AUTOCORRECT_DUMP).
set -eu
QUERIES=${1:?usage: lm-eval-all.sh <queries.jsonl> <simulator id> <checkpoint>...}
SIM=${2:?usage: lm-eval-all.sh <queries.jsonl> <simulator id> <checkpoint>...}
shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
for checkpoint in "$@"; do
	checkpoint=$(cd "$(dirname "$checkpoint")" && pwd)/$(basename "$checkpoint")
	for precision in fp16 int8; do
		flag=""
		[ "$precision" = int8 ] && flag="--int8"
		echo "== $checkpoint $precision"
		cd "$HERE"
		uv run python -m cursive_train.lm_eval rank "$checkpoint" $flag 2>&1 | grep "rank:"
		uv run python -m cursive_train.lm_eval swipes "$checkpoint" $flag \
			--sets swipe1-dev swipe1-test clearflow kasroz 2>&1 | grep "swipes"
		scores=$(mktemp)
		uv run python -m cursive_train.lm_eval queries "$checkpoint" "$QUERIES" "$scores" $flag >/dev/null
		cd "$ROOT"
		TEST_RUNNER_CURSIVE_AUTOCORRECT_TUNE="$ROOT/training/data/eval/autocorrect/c4-00063.tsv" \
			TEST_RUNNER_CURSIVE_AUTOCORRECT_BLEND="$scores" xcodebuild test -scheme Cursive \
			-destination "id=$SIM" -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Cursive-claude" \
			"-only-testing:CursiveTests/AutocorrectTuningTests/blendASecondContextModel()" 2>&1 |
			grep -E "BLEND.*balanced|error:" | sed 's/^.*BLEND/BLEND/'
		rm -f "$scores"
	done
done
