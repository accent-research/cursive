#!/bin/sh
# The context model size sweep (2026-11-24), one run after another on the training machine:
#   training/remote.sh job lm-sweep sh lm-sweep.sh
# Word ids from `lm_data tokenize` in CURSIVE_LM_DATA (default ~/cursive-lm-tokens here).
export CURSIVE_LM_DATA="${CURSIVE_LM_DATA:-$HOME/cursive-lm-tokens}"
for config in lm-64 lm-32 lm-128; do
	echo "== $config"
	uv run python -m cursive_train.lm_train "configs/$config.json"
done
