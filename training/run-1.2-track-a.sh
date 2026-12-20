#!/bin/sh
# Unattended 1.2 Track A training & evaluation pipeline:
#   Stage 1: ContextLM with morphological/casing <unk> buckets + sentence-end token (Priority 6.3a)
#   Stage 2: Multi-layout SwipeEncoder with dwell-density & sin/cos turning kinematics (Priority 5.2)
# Sets CURSIVE_LM_VOCAB, CURSIVE_LM_DATA, CURSIVE_EVAL_DIR, BASELINE_ENCODER_CKPT when passed.
set -eu

export CURSIVE_LM_VOCAB="${CURSIVE_LM_VOCAB:-data/lm/vocab-morph.txt}"
export CURSIVE_LM_DATA="${CURSIVE_LM_DATA:-data/lm/tokens-morph}"
export CURSIVE_EVAL_DIR="${CURSIVE_EVAL_DIR:-data/eval}"
SETS="swipe1-dev swipe1-test kasroz clearflow"

echo "=== [1/7] Building morphological <unk> vocabulary ($CURSIVE_LM_VOCAB) ==="
if [ ! -f "$CURSIVE_LM_VOCAB" ]; then
	uv run python -m cursive_train.lm_data vocab --morph-unk
fi

echo "=== [2/7] Tokenizing 16 C4 shards with cased/morphological <unk> buckets ==="
uv run python -m cursive_train.lm_data tokenize --shards 16 --workers 4

echo "=== [3/7] Training Priority 6.3a ContextLM (lm-256x4-morph-end) ==="
uv run python -m cursive_train.lm_train configs/lm-256x4-morph-end.json
LM_CKPT=$(ls -t runs/lm-256x4-morph-end/*/best.pt | head -n 1)
echo "LM checkpoint: $LM_CKPT"

echo "=== [4/7] Evaluating ContextLM near-miss ranking & sentence ends ==="
uv run python -m cursive_train.lm_eval rank "$LM_CKPT"
uv run python -m cursive_train.lm_eval rank "$LM_CKPT" --int8
uv run python -m cursive_train.lm_eval ends "$LM_CKPT" --cases 3000

echo "=== [5/7] Preparing eval sets & evaluating LM in swipe context ==="
if [ ! -f "$CURSIVE_EVAL_DIR/swipe1-test/meta.json" ]; then
	uv run python -m cursive_train.evalset export $SETS
fi
if [ -n "${BASELINE_ENCODER_CKPT:-}" ] && [ -f "$BASELINE_ENCODER_CKPT" ] && [ ! -f "$CURSIVE_EVAL_DIR/swipe1-test/emissions-multilayout.f32" ]; then
	uv run python -m cursive_train.evalset emit "$BASELINE_ENCODER_CKPT" --name multilayout --sets $SETS
fi
if [ -f "$CURSIVE_EVAL_DIR/swipe1-test/emissions-multilayout.f32" ]; then
	uv run python -m cursive_train.lm_eval swipes "$LM_CKPT" --model multilayout --sets $SETS --int8 --workers 8
fi

echo "=== [6/7] Training Priority 5.2 SwipeEncoder (multilayout-kinematics-pause) ==="
uv run python -m cursive_train.train configs/multilayout-kinematics-pause.json
ENC_CKPT=$(ls -t runs/multilayout-kinematics-pause/*/best.pt | head -n 1)
echo "Encoder checkpoint: $ENC_CKPT"

echo "=== [7/7] Evaluating multilayout-kinematics-pause vs baseline ==="
uv run python -m cursive_train.beamsearch --model multilayout-kinematics-pause --checkpoint "$ENC_CKPT" --sets $SETS --workers 8
uv run python -m cursive_train.beamsearch --model multilayout-kinematics-pause --sets $SETS --ngram ../CursiveKeyboard/Lexicon/en-US.ngram --alpha 0.4 --workers 8
if [ -f "$CURSIVE_EVAL_DIR/swipe1-test/emissions-multilayout.f32" ]; then
	uv run python -m cursive_train.beamsearch --model multilayout --sets $SETS --workers 8
	uv run python -m cursive_train.beamsearch --model multilayout --sets $SETS --ngram ../CursiveKeyboard/Lexicon/en-US.ngram --alpha 0.4 --workers 8
fi
uv run python -m cursive_train.lm_eval swipes "$LM_CKPT" --model multilayout-kinematics-pause --sets $SETS --int8 --workers 8
echo "=== Track A 1.2 complete ==="
