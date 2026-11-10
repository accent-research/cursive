#!/bin/sh
# Fetches the swipe decoder's third-party binaries, which are kept out of git:
#   - ExecuTorch prebuilt xcframeworks -> ThirdParty/ExecuTorch/
#   - FUTO Swipe encoder and context language model + vocabulary + license
#     -> CursiveKeyboard/SwipeModels/
#
# Run once after cloning (and again after changing a version below), before building.
# Everything is pinned to an exact version and SHA-256; a mismatch aborts without
# touching the existing files. This is a developer build step only: the app itself never
# downloads anything (see CLAUDE.md).
#
# Licenses: ExecuTorch, XNNPACK, pthreadpool, cpuinfo (BSD), KleidiAI (Apache-2.0),
# FUTO models (FUTO Model Weights License 1.0). See LICENSES.md.
set -eu

EXECUTORCH_VERSION="1.6.0"
EXECUTORCH_BASE="https://ossci-ios.s3.amazonaws.com/executorch"
# name sha256 (from the checksums in ExecuTorch's swiftpm-1.6.0 Package.swift)
EXECUTORCH_FRAMEWORKS="
executorch 2145548f7210d2e2e67f9517536659b39f1a3451269df550c1c2326ce5ca679a
backend_xnnpack fab4e8af45e8954f4e08c13cf000a208ba33adae974d5b26e1e99f03abecc08d
kernels_optimized 0ef3114ffe9bc37f4e34d65cc9e55df36fe0be96d558a3aec6f2f0a7bcdecaf7
kleidiai b99d9674770c4eb7183c971ed852838a4a9194c909bdb54b28272c4e402d25c3
threadpool df8087643fe7dcf2ee9aca9e25157102642eb214173240d28a92d5416ab23edd
"

FUTO_REVISION="315d42583233b71d75665d076cfa2f2c7c6f43ad" # huggingface.co/futo-org/futo-swipe
FUTO_BASE="https://huggingface.co/futo-org/futo-swipe/resolve/$FUTO_REVISION"
# source-path destination-name sha256
FUTO_FILES="
honorable_sturgeon/model_fp32.pte honorable_sturgeon_fp32.pte 725242bab5d14345e96ff214e8de2bfbc1f962c232d320df9c24cb82ffd1fbaf
LICENSE.md FUTO-Model-Weights-License.md ef6b4f6437efa0a2929de351b10c16a8c870b32e1c23054ac76af61531f5db21
chosen_planarian/context_lm.pte chosen_planarian_context_lm.pte 30aee96265c6f3831ea2536363796bc625b1fe4607e108edaadf936e82da3d3e
chosen_planarian/vocab.txt chosen_planarian_vocab.txt a7db66376783b5a23ee3d4a2aaa8f2499fd9b35f975e92bcb248664c2cf6ebd1
"

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ET_DIR="$ROOT/ThirdParty/ExecuTorch"
MODEL_DIR="$ROOT/CursiveKeyboard/SwipeModels"
ET_STAMP="executorch-$EXECUTORCH_VERSION"
FUTO_STAMP="futo-$FUTO_REVISION-$(echo "$FUTO_FILES" | shasum -a 256 | cut -c1-12)"
# Outside SwipeModels/, which Xcode bundles wholesale into the keyboard.
FUTO_STAMP_FILE="$ROOT/ThirdParty/futo-swipe.version"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cursive-deps.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

fetch() { # url output sha256
    echo "  $(basename "$2")"
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 -o "$2" "$1"
    actual=$(shasum -a 256 "$2" | cut -d' ' -f1)
    if [ "$actual" != "$3" ]; then
        echo "error: checksum mismatch for $1" >&2
        echo "  expected $3" >&2
        echo "  got      $actual" >&2
        exit 1
    fi
}

if [ "$(cat "$ET_DIR/.version" 2>/dev/null || true)" = "$ET_STAMP" ] && [ "${1:-}" != "--force" ]; then
    echo "ExecuTorch $EXECUTORCH_VERSION already present."
else
    echo "Fetching ExecuTorch $EXECUTORCH_VERSION…"
    mkdir -p "$WORK/et"
    echo "$EXECUTORCH_FRAMEWORKS" | while read -r name sha; do
        [ -n "$name" ] || continue
        fetch "$EXECUTORCH_BASE/$name-$EXECUTORCH_VERSION.zip" "$WORK/$name.zip" "$sha"
        unzip -q -o "$WORK/$name.zip" -d "$WORK/et"
    done
    rm -rf "$ET_DIR"
    mkdir -p "$ET_DIR"
    mv "$WORK"/et/*.xcframework "$ET_DIR/"
    echo "$ET_STAMP" >"$ET_DIR/.version"
fi

if [ "$(cat "$FUTO_STAMP_FILE" 2>/dev/null || true)" = "$FUTO_STAMP" ] && [ "${1:-}" != "--force" ]; then
    echo "FUTO Swipe model already present."
else
    echo "Fetching FUTO Swipe encoder (revision ${FUTO_REVISION%"${FUTO_REVISION#????????}"})…"
    mkdir -p "$WORK/futo"
    echo "$FUTO_FILES" | while read -r src dest sha; do
        [ -n "$src" ] || continue
        fetch "$FUTO_BASE/$src" "$WORK/futo/$dest" "$sha"
    done
    rm -rf "$MODEL_DIR"
    mkdir -p "$MODEL_DIR"
    mv "$WORK"/futo/* "$MODEL_DIR/"
    mkdir -p "$(dirname "$FUTO_STAMP_FILE")"
    echo "$FUTO_STAMP" >"$FUTO_STAMP_FILE"
fi

echo "Done."
