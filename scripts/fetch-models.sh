#!/bin/sh
# Installs Cursive's trained models in the keyboard (2026-12-20), from the files of a GitHub release:
#   - CursiveEncoder.mlpackage: the swipe encoder (training/configs/multilayout-kinematics-pause.json)
#   - CursiveContext.mlpackage, CursiveContext-vocab.txt, and CursiveContext-vocab.cvoc: the
#     morphological-unknown and sentence-end neural context model (training/configs/lm-256x4-morph-end.json), its word list, and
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
RELEASE="models-1.2-beta1"
# sha256 file (uploaded 2026-12-20)
FILES="
eb18c2fb0a04b6607549693d3628ff9fd3f17bba26fee790f5dd96c26cdca28c CursiveEncoder.mlpackage.zip
849d28f45dcd26e08359b58a58c282d7c90021df3104635db62028e5b0c1ae63 CursiveContext.mlpackage.zip
c084246ff8d93e12166e26f7d8f94dedfbe8d2c4a0e6247bc5479a50f48c9c8e CursiveContext-vocab.txt
d96eedeb2b05f85084e8af140d8feb46ba8cfb74fdf5dbba2d797d39f656bcf6 CursiveContext-vocab.cvoc
60968505ce2909b45997d104b678eb42474d47174924338cd0fa652abe0fff60 FUTO-Swipe-Dataset-LICENSE.txt
"
CHECKPOINTS="
84b7ed28eaef5fb1905e46f1395a019f92fe9ff990c2c1f86bb2a8c8955aaf1a cursive-encoder-multilayout-kinematics-pause.pt
1d716f3b534d99b266eccb711ed9f94f5253492101a6745070b170a9283b1d8f cursive-context-256x4-morph-end.pt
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
