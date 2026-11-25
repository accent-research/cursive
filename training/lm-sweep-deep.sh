#!/bin/sh
# Deeper 256-wide context models (2026-11-25), one after another on the training machine:
#   training/remote.sh job lm-sweep-deep sh lm-sweep-deep.sh
# Word ids from `lm_data tokenize` in CURSIVE_LM_DATA (default ~/cursive-lm-tokens here).
export CURSIVE_LM_DATA="${CURSIVE_LM_DATA:-$HOME/cursive-lm-tokens}"
for config in lm-256x6 lm-256x8; do
	echo "== $config"
	uv run python -m cursive_train.lm_train "configs/$config.json"
done
