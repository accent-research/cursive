#!/bin/sh
# Re-ranking decoder, multi-layout run (docs/training-plan.md → Re-ranking decoder):
# swipe-1 train's cache rebuilt with its prompt sentences (for the context scores), then
# candidates mined in context for training and for the evaluation sets, then training.
set -e
uv run python -m cursive_train.data swipe1-train
uv run python -m cursive_train.rerank mine --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
uv run python -m cursive_train.rerank mine-eval --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
uv run python -m cursive_train.rerank train --epochs 8
