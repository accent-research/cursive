#!/bin/sh
# Larger context models (2026-11-24, overnight), one after another on the training machine:
#   training/remote.sh job lm-sweep-large sh lm-sweep-large.sh
# Word ids from `lm_data tokenize` in CURSIVE_LM_DATA (default ~/cursive-lm-tokens here).
export CURSIVE_LM_DATA="${CURSIVE_LM_DATA:-$HOME/cursive-lm-tokens}"
for config in lm-256 lm-128x4 lm-256x4 lm-384; do
	echo "== $config"
	uv run python -m cursive_train.lm_train "configs/$config.json"
done
