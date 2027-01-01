#!/bin/sh
# Builds the keyboard's bundled n-gram context model, CursiveKeyboard/Lexicon/en-US.ngram
# (gitignored, like the lexicon), from C4 web text:
#   - C4 (allenai/c4 `en`, ODC-By 1.0, plus the Common Crawl terms of use for the underlying
#     text): the 16 shards pinned by SHA-256 in training/c4-shards.txt (~2.08B tokens), each
#     downloaded, contamination-filtered against FUTO evaluation sentences, counted and deleted
#   - word ids shared with CursiveKeyboard/Lexicon/en-US.lexicon (format CNG3 v5: 6-bit Modified
#     Kneser-Ney 4-gram table with gamma-bounded backoff weights, matching the 63 optional packs),
#     so run this again after scripts/fetch-dictionary.sh changes the dictionary; the keyboard
#     ignores a table built against another dictionary
# Settings chosen on swipe-1 dev & c4-00063 (docs/decisions.md, 2027-01-01): 16 shards, pairs >= 3,
# triples >= 4, 4-grams >= 6, per-order pruning (215 / 265 / 365), kn_eta = 0.75, 6-bit scores and
# backoff codebooks: ~21.6 MB (~15.2 MB deflated).
#
# Developer build step only: the app never downloads anything (see CLAUDE.md). Needs uv (the
# training/ environment) and curl. Counts and merged CSR statistics are cached in
# CURSIVE_NGRAM_COUNTS (default ~/.cache/cursive-ngram-counts).
#
# Usage: scripts/build-context-ngrams.sh [SHARDS [PRUNE_BI [PRUNE_TRI [PRUNE_QUAD]]]]
set -eu

SHARDS=${1:-16}
PRUNE_BI=${2:-215}
PRUNE_TRI=${3:-265}
PRUNE_QUAD=${4:-365}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LEXICON="$ROOT/CursiveKeyboard/Lexicon/en-US.lexicon"
OUT="$ROOT/CursiveKeyboard/Lexicon/en-US.ngram"
export CURSIVE_NGRAM_COUNTS="${CURSIVE_NGRAM_COUNTS:-$HOME/.cache/cursive-ngram-counts}"

[ -f "$LEXICON" ] || { echo "error: $LEXICON missing: run scripts/fetch-dictionary.sh first" >&2; exit 1; }
cd "$ROOT/training"
# C4 documents that overlap FUTO's evaluation sentences are left out of the counts, so those
# files must be here (pinned, ~0.9 GB; skipped when already present). Found by the first CI run
# on a fresh machine, 2026-11-28.
sh ./fetch-training-data.sh --eval | grep -v '^ok ' || true
uv run python -m cursive_train.ngrams count-v5 --shards "$SHARDS" --workers "${WORKERS:-4}" --lexicon "$LEXICON"
uv run python -m cursive_train.ngrams build-v5 --shards "$SHARDS" \
	--min-bigram 3 --min-trigram 4 --min-fourgram 6 \
	--prune-bi "$PRUNE_BI" --prune-tri "$PRUNE_TRI" --prune-quad "$PRUNE_QUAD" \
	--kn-eta 0.75 --max-log-backoff 0.0 --bits 6 --backoff-bits 6 \
	--lexicon "$LEXICON" --out "$OUT"
echo "wrote $OUT"
