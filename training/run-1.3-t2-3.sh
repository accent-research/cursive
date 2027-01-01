#!/bin/sh
# Unattended 1.3 English swipe training backlog:
#   Track 3A (T2.3b): Layout-invariant relative-geometry + forced-CTC candidate reranker
#   Track 3B (T2.3a): Joint CTC + training-only AuxSpectralAED encoder (wide_aspect_augment OFF)
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE"

export PYTHONUNBUFFERED=1
export CURSIVE_LM_VOCAB="${CURSIVE_LM_VOCAB:-$HERE/data/lm-morph/vocab-morph.txt}"
export CURSIVE_LM_DATA="${CURSIVE_LM_DATA:-$HERE/data/lm-morph/tokens}"
export CURSIVE_EVAL_DIR="${CURSIVE_EVAL_DIR:-$HERE/data/eval}"
SETS="swipe1-dev swipe1-test kasroz clearflow"
NGRAM="${CURSIVE_NGRAM:-$HERE/../CursiveKeyboard/Lexicon/en-US.ngram}"
WORKERS="${CURSIVE_WORKERS:-12}"
ENCODER_12="${CURSIVE_BASE_ENCODER:-$HERE/runs/multilayout-kinematics-pause/20261220T054214Z/best.pt}"
LM_CKPT="${CURSIVE_LM_CKPT:?CURSIVE_LM_CKPT must point to the winning 1.3 English ContextLM checkpoint}"

eval_encoder() {
    name=$1
    ckpt=$2
    echo "=== Evaluating $name ($ckpt) ==="
    uv run python -m cursive_train.evalset emit "$ckpt" --name "$name" --sets $SETS
    uv run python -m cursive_train.beamsearch --model "$name" --sets $SETS --swift-parity --workers "$WORKERS"
    uv run python -m cursive_train.beamsearch --model "$name" --sets $SETS --ngram "$NGRAM" --alpha 0.4 \
        --swift-parity --mcnemar multilayout-kinematics-pause --workers "$WORKERS"
    uv run python -m cursive_train.beamsearch --model "$name" --sets $SETS --ngram "$NGRAM" --alpha 0.4 \
        --swift-parity --mcnemar multilayout --workers "$WORKERS"
    uv run python -m cursive_train.lm_eval swipes "$LM_CKPT" --model "$name" --sets $SETS \
        --workers "$WORKERS" --swift-parity
}

echo "=== T2.3 started at $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
echo "Using base encoder: $ENCODER_12"
echo "Using ContextLM: $LM_CKPT"

echo "=== Track 3A (T2.3b): Mine train/eval relative-geometry features ==="
if [ ! -f "$HERE/data/rerank-rel/train-rel.npz" ]; then
    uv run python -m cursive_train.rerank_rel mine --encoder "$ENCODER_12" --ngram "$NGRAM" --workers "$WORKERS"
fi
if [ ! -f "$HERE/data/rerank-rel/eval-clearflow.npz" ]; then
    uv run python -m cursive_train.rerank_rel mine-eval --encoder "$ENCODER_12" --ngram "$NGRAM" --workers "$WORKERS"
fi

echo "=== Track 3A (T2.3b): Train RelativeReranker & evaluate held-out test sets ==="
uv run python -m cursive_train.rerank_rel train --encoder "$ENCODER_12" --lm "$LM_CKPT" --epochs 10 --workers "$WORKERS"

echo "=== Track 3B (T2.3a) Run 1: multilayout-kinematics-pause-aed-ft (35 epochs) ==="
uv run python -m cursive_train.train configs/multilayout-kinematics-pause-aed-ft.json
AED_FT_CKPT=$(ls -t "$HERE"/runs/multilayout-kinematics-pause-aed-ft/*/best.pt | head -n 1)
eval_encoder multilayout-kinematics-pause-aed-ft "$AED_FT_CKPT"

echo "=== Track 3B (T2.3a) Run 2: multilayout-pareto-12ch-nowide-30ep diagnostic ==="
uv run python -m cursive_train.train configs/multilayout-pareto-12ch-nowide-30ep.json
PARETO_DIAG_MANIFEST=$(ls -t "$HERE"/runs/multilayout-pareto-12ch-nowide-30ep/*/manifest.json | head -n 1)
GO_PARETO=$(uv run python - "$PARETO_DIAG_MANIFEST" "$HERE/runs/multilayout-kinematics-pause/20261220T054214Z/manifest.json" <<'PY'
import json, sys
p_doc = json.loads(open(sys.argv[1]).read())
b_doc = json.loads(open(sys.argv[2]).read())
p_ctc = min(e["val_ctc"] for e in p_doc["epochs"] if "val_ctc" in e)
p_g = max(e["val_greedy_top1"] for e in p_doc["epochs"] if "val_greedy_top1" in e)
b_ep30 = [e for e in b_doc["epochs"] if e.get("epoch") <= 30 and "val_ctc" in e]
b_ctc = min((e["val_ctc"] for e in b_ep30), default=1.95)
print(f"diag epoch<=30: pareto_nowide val_ctc={p_ctc:.4f} greedy={p_g:.4f} vs pause_12 ep<=30 val_ctc={b_ctc:.4f}", file=sys.stderr, flush=True)
print("yes" if p_ctc < min(1.95, b_ctc) else "no")
PY
)
echo "pareto-12ch-nowide diagnostic decision: $GO_PARETO"

if [ "$GO_PARETO" = "yes" ]; then
    echo "=== Track 3B (T2.3a) Run 3 (pareto): multilayout-pareto-12ch-nowide (120 epochs) ==="
    uv run python -m cursive_train.train configs/multilayout-pareto-12ch-nowide.json
    FULL_CKPT=$(ls -t "$HERE"/runs/multilayout-pareto-12ch-nowide/*/best.pt | head -n 1)
    eval_encoder multilayout-pareto-12ch-nowide "$FULL_CKPT"
else
    echo "=== Track 3B (T2.3a) Run 3 (dwell_sincos): multilayout-kinematics-pause-aed (120 epochs) ==="
    uv run python -m cursive_train.train configs/multilayout-kinematics-pause-aed.json
    FULL_CKPT=$(ls -t "$HERE"/runs/multilayout-kinematics-pause-aed/*/best.pt | head -n 1)
    eval_encoder multilayout-kinematics-pause-aed "$FULL_CKPT"
fi

echo "=== T2.3 completed at $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
