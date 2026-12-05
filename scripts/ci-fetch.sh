#!/bin/sh
# CI on the self-hosted runner (.github/workflows/ci.yml): puts the fetched data in the fresh
# checkout. The folders the fetch scripts fill are kept between runs in CURSIVE_CI_CACHE (default
# ~/cursive-ci/fetched): copied in (never symlinked: design-notes.md → Tooling), every fetch script
# run (each checks its pins and reuses what's there, so a run with nothing new takes a minute or
# two), then copied back (`--delete`, and only the pinned model release kept, so the cache doesn't grow
# as pins move). The first run streams the full ~8 GB like a fresh clone.
set -eu
cd "$(dirname "$0")/.."

CACHE=${CURSIVE_CI_CACHE:-$HOME/cursive-ci/fetched}
FOLDERS="CursiveKeyboard/Lexicon CursiveKeyboard/SwipeModels CursiveKeyboard/Emoji CursiveKeyboard/OffensiveWords
ThirdParty/Dictionary ThirdParty/Models ThirdParty/Emoji ThirdParty/OffensiveWords training/data/swipe.futo.org"

for f in $FOLDERS; do
    [ -d "$CACHE/$f" ] || continue
    mkdir -p "$f"
    rsync -a --delete "$CACHE/$f/" "$f/"
done

# Dictionary, offensive words, then both again: the dictionary reads LDNOOBW's list, the
# offensive-words build reads the dictionary (each second run is quick, or a no-op when nothing changed).
./scripts/fetch-dictionary.sh
./scripts/fetch-offensive-words.sh
./scripts/fetch-dictionary.sh
./scripts/fetch-offensive-words.sh
./scripts/fetch-models.sh
./scripts/build-context-ngrams.sh
./scripts/fetch-emoji.sh

# Only the pinned model release: older ones would pile up in the cache as the pins move.
release=$(sed -n 's/^RELEASE="\(.*\)"$/\1/p' scripts/fetch-models.sh)
for d in ThirdParty/Models/*/; do
    [ "$(basename "$d")" = "$release" ] || rm -rf "$d"
done

for f in $FOLDERS; do
    [ -d "$f" ] || continue
    mkdir -p "$CACHE/$f"
    rsync -a --delete "$f/" "$CACHE/$f/"
done
