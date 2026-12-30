#!/bin/sh
# Installs Cursive's trained models in the keyboard (2026-12-20), from the files of a GitHub release:
#   - CursiveEncoder.mlpackage: the swipe encoder (training/configs/multilayout-kinematics-pause.json)
#   - CursiveContext.mlpackage, CursiveContext-vocab.txt, and CursiveContext-vocab.cvoc: the
#     conversational WiSE-FT (tau=0.35) morphological-unknown and sentence-end neural context model
#     (training/configs/lm-256x4-morph-end-chat.json), its word list, and its binary-packed mmap vocabulary
#   - CursiveReranker.mlpackage: the 206.5K-parameter candidate-relative fp32 swipe reranker
#     (training/cursive_train/rerank_rel.py)
#   - FUTO-Swipe-Dataset-LICENSE.txt: the license of the encoder's training data, shown in About
# into CursiveKeyboard/SwipeModels/ (gitignored). With --checkpoints it also fetches the PyTorch
# checkpoints they were exported from (for training; the app doesn't use them).
#
# The weights are Cursive's own, Apache-2.0 (NOTICE): the encoder trained on FUTO's swipe dataset
# (MIT), the context model on C4 (ODC-By 1.0). To build them yourself instead, see training/README.md
# and scripts/export-cursive-encoder.sh / export-cursive-context.sh / export-cursive-reranker.sh.
#
# Run after cloning and whenever the pins below change. Developer build step only: the app never
# downloads anything (see CLAUDE.md). Uses `gh release download` when gh is signed in (it also works
# while the repo is private), else curl. Needs shasum and unzip.
set -eu
cd "$(dirname "$0")/.."

REPO="accent-research/cursive"
RELEASE="models-1.3-beta1"
# sha256 file (uploaded 2026-12-30)
FILES="
eb18c2fb0a04b6607549693d3628ff9fd3f17bba26fee790f5dd96c26cdca28c CursiveEncoder.mlpackage.zip
a08a0d58462c33fc2144aba3d56639aa90225340d7ac442d4c33b11114eac2dd CursiveContext.mlpackage.zip
c084246ff8d93e12166e26f7d8f94dedfbe8d2c4a0e6247bc5479a50f48c9c8e CursiveContext-vocab.txt
d96eedeb2b05f85084e8af140d8feb46ba8cfb74fdf5dbba2d797d39f656bcf6 CursiveContext-vocab.cvoc
7a99aa6eb4183306a9a5e88d300a0a7b43d395666c0d01eef56fcad8eaac1b01 CursiveReranker.mlpackage.zip
60968505ce2909b45997d104b678eb42474d47174924338cd0fa652abe0fff60 FUTO-Swipe-Dataset-LICENSE.txt
"
CHECKPOINTS="
84b7ed28eaef5fb1905e46f1395a019f92fe9ff990c2c1f86bb2a8c8955aaf1a cursive-encoder-multilayout-kinematics-pause.pt
0d9a0b0b8403fa63a4d6c64dd66664be7e3fdb548c27b9e1b1c8932536a481a4 cursive-context-256x4-morph-end-chat-tau035.pt
023d36d790970e94675b2160bc8bef36b6bd61ff9701be7fc5f3f5baa1ede87e cursive-reranker-rel.pt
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
