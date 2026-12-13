#!/bin/sh
# Installs Cursive's trained models in the keyboard (2026-12-13), from the files of a GitHub release:
#   - CursiveEncoder.mlpackage: the swipe encoder (training/configs/multilayout.json)
#   - CursiveContext.mlpackage, CursiveContext-vocab.txt, and CursiveContext-vocab.cvoc: the
#     sentence-end neural context model (training/configs/lm-256x4-end.json), its word list, and
#     its binary-packed mmap vocabulary
#   - FUTO-Swipe-Dataset-LICENSE.txt: the license of the encoder's training data, shown in About
# into CursiveKeyboard/SwipeModels/ (gitignored). With --checkpoints it also fetches the PyTorch
# checkpoints they were exported from (for training; the app doesn't use them).
#
# The weights are Cursive's own, Apache-2.0 (NOTICE): the encoder trained on FUTO's swipe dataset
# (MIT), the context model on C4 (ODC-By 1.0). To build them yourself instead, see training/README.md
# and scripts/export-cursive-encoder.sh / export-cursive-context.sh.
#
# Run after cloning and whenever the pins below change. Developer build step only: the app never
# downloads anything (see CLAUDE.md). Uses `gh release download` when gh is signed in (it also works
# while the repo is private), else curl. Needs shasum and unzip.
set -eu
cd "$(dirname "$0")/.."

REPO="accent-research/cursive"
RELEASE="models-0.6"
# sha256 file (uploaded 2026-12-13)
FILES="
a1b65131e628f82adee359a3dc0c59575d384c0980a08f0c9e1769128d36dab2 CursiveEncoder.mlpackage.zip
12846fe11092746fe86039c069d354cb2a88d66f255d0b6121cabf66a585f923 CursiveContext.mlpackage.zip
a28b160a0fbdaef6e9435a116ea18b8f664be1580bf135b1596b344acaef5f32 CursiveContext-vocab.txt
dfc637c93edea119644587814f82f605ce879756084cb37bacfddcc3bb27f8cf CursiveContext-vocab.cvoc
60968505ce2909b45997d104b678eb42474d47174924338cd0fa652abe0fff60 FUTO-Swipe-Dataset-LICENSE.txt
"
CHECKPOINTS="
efb989c1e61ff4a83fd6bec0d06e2f9d558e95cb35f9f78d49c5ecadad50e436 cursive-encoder-multilayout.pt
c06d56630ecbeb9e3061c163791d908c837ff0de52da3fdc6b8d5230f20bf2d3 cursive-context-256x4-end.pt
"
[ "${1:-}" = "--checkpoints" ] && FILES="$FILES$CHECKPOINTS"

DIR=ThirdParty/Models/$RELEASE
OUT=CursiveKeyboard/SwipeModels
mkdir -p "$DIR" "$OUT"

fetch() {
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        gh release download "$RELEASE" -R "$REPO" -p "$1" -O "$DIR/$1.part" --clobber
    else
        curl -sSfL -o "$DIR/$1.part" "https://github.com/$REPO/releases/download/$RELEASE/$1"
    fi
    mv "$DIR/$1.part" "$DIR/$1"
}

echo "$FILES" | while read -r sha name; do
    [ -n "$sha" ] || continue
    [ -f "$DIR/$name" ] || fetch "$name"
    got=$(shasum -a 256 "$DIR/$name" | cut -d' ' -f1)
    if [ "$got" != "$sha" ]; then
        echo "error: $name has SHA-256 $got, expected $sha" >&2
        exit 1
    fi
    case "$name" in
    *.mlpackage.zip)
        rm -rf "$OUT/${name%.zip}"
        unzip -q "$DIR/$name" -d "$OUT"
        ;;
    *.pt) ;;
    *) cp "$DIR/$name" "$OUT/$name" ;;
    esac
done
echo "installed the $RELEASE models in $OUT"
[ "${1:-}" = "--checkpoints" ] && echo "checkpoints in $DIR"
true
