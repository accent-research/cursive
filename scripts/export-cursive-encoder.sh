#!/bin/sh
# Exports one of our trained swipe encoders to Core ML and installs it in the keyboard as
# CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage (gitignored; Xcode compiles it to
# CursiveEncoder.mlmodelc in the keyboard's bundle). Used by the experimental "Cursive swipe
# model" setting (docs/training-plan.md, phase 3).
#
# Our weights are trained from FUTO's MIT-licensed swipe data (training/; its MIT license is copied next to the model for About); they aren't in git
# but in GitHub release files (scripts/fetch-models.sh installs those without training). Needs uv (the
# training/ environment) and macOS.
#
# Usage: scripts/export-cursive-encoder.sh training/runs/<config>/<time>/best.pt [fp16|fp32]
set -eu

CHECKPOINT=${1:?usage: scripts/export-cursive-encoder.sh <checkpoint.pt> [fp16|fp32]}
PRECISION=${2:-fp16}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CHECKPOINT=$(cd "$(dirname "$CHECKPOINT")" && pwd)/$(basename "$CHECKPOINT")
cd "$ROOT/training"
uv run python -m cursive_train.export_coreml "$CHECKPOINT" --name cursive-encoder --precision "$PRECISION" --check 500
mkdir -p "$ROOT/CursiveKeyboard/SwipeModels"
rm -rf "$ROOT/CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage"
cp -R "data/models/cursive-encoder-$PRECISION.mlpackage" "$ROOT/CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage"
# The training data's license, shown in About (MIT, FUTO).
cp data/swipe.futo.org/LICENSE "$ROOT/CursiveKeyboard/SwipeModels/FUTO-Swipe-Dataset-LICENSE.txt"
echo "installed CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage from $CHECKPOINT ($PRECISION)"
