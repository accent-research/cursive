#!/bin/sh
# Installs Cursive's trained models in the keyboard (2026-11-27), from the files of a GitHub release:
#   - CursiveEncoder.mlpackage: the swipe encoder (training/configs/multilayout.json)
#   - CursiveContext.mlpackage and CursiveContext-vocab.txt: the neural context model
#     (training/configs/lm-256x4.json)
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
RELEASE="v0.5.1"
# sha256 file (uploaded 2026-11-27)
FILES="
a1b65131e628f82adee359a3dc0c59575d384c0980a08f0c9e1769128d36dab2 CursiveEncoder.mlpackage.zip
790a4cf5e664db4fac4d7217c3f1f4b6d14d7122d28c555d1535db51e783508f CursiveContext.mlpackage.zip
a28b160a0fbdaef6e9435a116ea18b8f664be1580bf135b1596b344acaef5f32 CursiveContext-vocab.txt
60968505ce2909b45997d104b678eb42474d47174924338cd0fa652abe0fff60 FUTO-Swipe-Dataset-LICENSE.txt
"
CHECKPOINTS="
efb989c1e61ff4a83fd6bec0d06e2f9d558e95cb35f9f78d49c5ecadad50e436 cursive-encoder-multilayout.pt
14a9670a8c7d8995b13c048d932732fd75376edf23e3e5b1dafd90cb96a0d34e cursive-context-256x4.pt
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
