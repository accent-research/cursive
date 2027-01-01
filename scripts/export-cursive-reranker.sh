#!/bin/sh
# Exports a trained candidate-relative swipe reranker (T2.3b; training/cursive_train/rerank_rel.py)
# to Core ML and installs it in the keyboard as CursiveKeyboard/SwipeModels/CursiveReranker.mlpackage
# (gitignored; Xcode compiles it to CursiveReranker.mlmodelc in the keyboard's bundle).
#
# Our weights are trained from FUTO's MIT-licensed swipe data (already credited in About).
# Usage: scripts/export-cursive-reranker.sh training/runs/rerank-rel/<time>/best.pt [fp16|fp32] [--eval-npz <path>]
set -eu

CHECKPOINT=${1:?usage: scripts/export-cursive-reranker.sh <checkpoint.pt> [fp16|fp32] [extra args...]}
PRECISION=${2:-fp16}
shift 2 || shift 1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CHECKPOINT=$(cd "$(dirname "$CHECKPOINT")" && pwd)/$(basename "$CHECKPOINT")
cd "$ROOT/training"
uv run python -m cursive_train.rerank_export "$CHECKPOINT" --name cursive-reranker --precision "$PRECISION" "$@"
mkdir -p "$ROOT/CursiveKeyboard/SwipeModels"
rm -rf "$ROOT/CursiveKeyboard/SwipeModels/CursiveReranker.mlpackage"
cp -R "data/models/cursive-reranker-$PRECISION.mlpackage" "$ROOT/CursiveKeyboard/SwipeModels/CursiveReranker.mlpackage"
echo "installed CursiveKeyboard/SwipeModels/CursiveReranker.mlpackage from $CHECKPOINT ($PRECISION)"
