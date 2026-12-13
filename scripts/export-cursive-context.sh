#!/bin/sh
# Exports a trained neural context model (0.5; training/cursive_train/lm_train.py) to Core ML and
# installs it in the keyboard as CursiveKeyboard/SwipeModels/CursiveContext.mlpackage with its word
# list CursiveContext-vocab.txt and binary-packed CursiveContext-vocab.cvoc (all gitignored; Xcode
# compiles the model to CursiveContext.mlmodelc in the keyboard's bundle). The keyboard blends it with
# the n-gram table when it's there (`BlendedContextModel`). Trained on the pinned C4 shards (ODC-By,
# already credited in About). Needs uv (the training/ environment) and macOS.
#
# Usage: scripts/export-cursive-context.sh training/runs/<config>/<time>/best.pt [fp16|int8|fp32]
set -eu

CHECKPOINT=${1:?usage: scripts/export-cursive-context.sh <checkpoint.pt> [fp16|int8|fp32]}
PRECISION=${2:-fp16}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CHECKPOINT=$(cd "$(dirname "$CHECKPOINT")" && pwd)/$(basename "$CHECKPOINT")
cd "$ROOT/training"
uv run python -m cursive_train.lm_export "$CHECKPOINT" --name cursive-context --precision "$PRECISION" --check 500
mkdir -p "$ROOT/CursiveKeyboard/SwipeModels"
rm -rf "$ROOT/CursiveKeyboard/SwipeModels/CursiveContext.mlpackage"
cp -R "data/models/cursive-context-$PRECISION.mlpackage" "$ROOT/CursiveKeyboard/SwipeModels/CursiveContext.mlpackage"
cp data/lm/vocab.txt "$ROOT/CursiveKeyboard/SwipeModels/CursiveContext-vocab.txt"
uv run python -c "from pathlib import Path; from cursive_train.lm_export import pack_cvoc; pack_cvoc(Path('data/lm/vocab.txt'), Path('$ROOT/CursiveKeyboard/SwipeModels/CursiveContext-vocab.cvoc'))"
echo "installed CursiveKeyboard/SwipeModels/CursiveContext.mlpackage (+ .cvoc) from $CHECKPOINT ($PRECISION)"
