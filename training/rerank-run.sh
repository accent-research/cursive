#!/bin/sh
# The re-ranking decoder's first full run (docs/training-plan.md → Re-ranking decoder):
# mine training candidates, mine the evaluation sets in context, train and score.
set -e
uv run python -m cursive_train.rerank mine --source swipe1-train --fraction 0.3
uv run python -m cursive_train.rerank mine-eval --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
uv run python -m cursive_train.rerank train --mined swipe1-train-0.3.npz --epochs 4
