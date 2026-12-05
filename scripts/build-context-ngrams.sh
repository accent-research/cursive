#!/bin/sh
# Builds the keyboard's experimental n-gram context model, CursiveKeyboard/Lexicon/en-US.ngram
# (gitignored, like the lexicon), from C4 web text:
#   - C4 (allenai/c4 `en`, ODC-By 1.0, plus the Common Crawl terms of use for the underlying
#     text): the shards pinned by SHA-256 in training/c4-shards.txt, each downloaded, counted and deleted
#   - word ids shared with CursiveKeyboard/Lexicon/en-US.lexicon (format CNG3), so run this
#     again after scripts/fetch-dictionary.sh changes the dictionary; the keyboard ignores a
#     table built against another dictionary
# Settings chosen on swipe-1 dev (docs/training-plan.md, phase 6; 2026-11-12): 16 shards, pairs
# ≥ 3, triples ≥ 4, pruning 150, 4-bit scores: ~17 MB, ~11 MB compressed.
#
# Developer build step only: the app never downloads anything (see CLAUDE.md). Needs uv (the
# training/ environment) and curl. Counting takes ~20 min on an M1 (4 workers) and is cached in
# CURSIVE_NGRAM_COUNTS (default ~/.cache/cursive-ngram-counts, ~225 MB per shard).
#
# Usage: scripts/build-context-ngrams.sh [SHARDS [PRUNE]]
set -eu

SHARDS=${1:-16}
PRUNE=${2:-150}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LEXICON="$ROOT/CursiveKeyboard/Lexicon/en-US.lexicon"
OUT="$ROOT/CursiveKeyboard/Lexicon/en-US.ngram"
export CURSIVE_NGRAM_COUNTS="${CURSIVE_NGRAM_COUNTS:-$HOME/.cache/cursive-ngram-counts}"

[ -f "$LEXICON" ] || { echo "error: $LEXICON missing: run scripts/fetch-dictionary.sh first" >&2; exit 1; }
cd "$ROOT/training"
# C4 documents that overlap FUTO's evaluation sentences are left out of the counts, so those
# files must be here (pinned, ~0.9 GB; skipped when already present). Found by the first CI run
# on a fresh machine, 2026-11-28.
sh ./fetch-training-data.sh --eval | grep -v '^ok '
uv run python -m cursive_train.ngrams count --shards "$SHARDS" --workers "${WORKERS:-4}"
uv run python -m cursive_train.ngrams build --shards "$SHARDS" --min-bigram 3 --min-trigram 4 \
	--compact --bits 4 --prune "$PRUNE" --lexicon "$LEXICON" --out "$OUT"
echo "wrote $OUT"
