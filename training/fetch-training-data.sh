#!/bin/sh
# Fetches the swipe training data into training/data/ (gitignored). Kept out of git:
#   - futo-org/swipe.futo.org (Hugging Face dataset, MIT, © 2025 FUTO), pinned to one
#     commit: swipe-1 (train/dev/test at the dataset root), swipe-2…swipe-5 and the
#     swipe-5 key layouts (normalised key centres and radii)
#
# Training tool only: nothing here is part of the app build, and the app never downloads
# anything (see CLAUDE.md). Needs curl and shasum. ~6.8 GB; files already present with the
# right SHA-256 are skipped, so re-running after an interruption only fetches what's missing.
#
# Usage: training/fetch-training-data.sh [--small | --eval]
#   --small  everything except swipe-1's 5.2 GB train.jsonl (enough for the data checks
#            and a smoke test on dev)
#   --eval   only the evaluation sentences' files (dev, test, swipe-5; ~0.9 GB): what
#            scripts/build-context-ngrams.sh needs to keep them out of the n-gram counts
#
# License: MIT (dataset LICENSE is copied into training/data/swipe.futo.org/LICENSE).
# See LICENSES.md and docs/decisions.md (2026-11-12).
set -eu

DATASET="futo-org/swipe.futo.org"
REVISION="d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566" # dataset commit, 2026-06-25
BASE="https://huggingface.co/datasets/$DATASET/resolve/$REVISION"

# sha256 and path. Large files: Hugging Face's LFS hash. Small files (stored in git, so
# Hugging Face shows no SHA-256): recorded on the first fetch, 2026-11-12.
FILES="
60968505ce2909b45997d104b678eb42474d47174924338cd0fa652abe0fff60 LICENSE
a201a99869afbdffded1e4fe4c8fdbe54d8f5debef77043050ea0bde8c944d40 README.md
8d9d34ec1c12f564d02dcb69cf132ba19d45b75632a205af90d3a81290e24972 dev.jsonl
d4e42e34ced1cae925a5ec94672bdaf48b4532598a1e39d72884f9c7b588721e test.jsonl
c59beca97ba7014b3a882597208af115de0d38390960d1f91bb74153574dc967 swipe-2/swipe2.jsonl
6e9f6dde97553077352faba30b309e3d7f2f129c53ee82e4d28fe72c8743f95a swipe-3/swipe3.jsonl
255994e4c79c42ec28656e2cbc5573b39a6c07087bc80a5361ff82339f109ca5 swipe-4/swipe4.jsonl
92d7eb461df9575b830a815f8e9af80dde74f6860c3ff39459150c8c8f9406f3 swipe-5/README.md
08f1a805dbfc4348959f088ef9f829cbcb41f76af33d3235b4932cb65e215555 swipe-5/swipe5.jsonl
0d136d1a27aa7fde9df22d6f9ed1751f37eae6382a2cc4b8d689bad7d177c42c swipe-5/layouts/azerty.json
a93f7dfb229e10f5fa3730597eba9da52c25289961ebe2da81f9c9ee2e973bf9 swipe-5/layouts/clearflow.json
bb4639d518bb4f4b83b76b3cc59e43c0af6efa49965edfabcda46c6aa1502852 swipe-5/layouts/dvorak.json
5a6400efc0d18657511d1873faebf7f669ce54965001d82a25e5dd05a111e063 swipe-5/layouts/german.json
245717a87f6ae467e1211826203be056ad3e2ad23eb0680669b7c665b6a1c20d swipe-5/layouts/kasroz.json
8d2d46fa304be871a2effbd118fe35adddb32528f9006007091e48667fb60708 swipe-5/layouts/lithuanian_qwerty.json
1965ecd59c9e4bff89446bb56ff3a2d0070b16eeae4ce424ce08b06ed6864632 swipe-5/layouts/qwerty.json
60d9f519f632bb6c05aeca802f756469365623d1a0800a91ba08058783436e24 swipe-5/layouts/qwertz.json
d0a6398db624d285ddc8ba2c27142985bee9e83efc2f4ff9f23fdade588b5885 swipe-5/layouts/shavian.json
8ae5a1ad12e00d0a7b5d484977f00240fe7a52c2b06ecfbe4432cc8e77cc40a0 swipe-5/layouts/spanish.json
7954782112cf8797bdd1a1c4d8b19c3bbdf22b4f0355affac5da4e4fa640a7f7 swipe-5/layouts/toki_pona.json
"
TRAIN_FILE="6e12f113459857e08f235ad7007af5519e6b3f01e0fdaaff39b988827e588365 train.jsonl"

SMALL=0
case "${1:-}" in
"") ;;
--small) SMALL=1 ;;
--eval) SMALL=2 ;;
*)
	echo "usage: $0 [--small]" >&2
	exit 2
	;;
esac
[ "$SMALL" = 2 ] && FILES=$(echo "$FILES" | grep -E ' (LICENSE|dev\.jsonl|test\.jsonl|swipe-5/swipe5\.jsonl)$')
[ "$SMALL" != 0 ] || FILES="$FILES
$TRAIN_FILE"

HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/data/swipe.futo.org"
mkdir -p "$OUT"

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

echo "$FILES" | while read -r hash path; do
	[ -n "$path" ] || continue
	dest="$OUT/$path"
	if [ -f "$dest" ] && [ "$(sha "$dest")" = "$hash" ]; then
		echo "ok       $path"
		continue
	fi
	echo "fetching $path"
	mkdir -p "$(dirname "$dest")"
	curl -fL --retry 4 --retry-delay 5 -C - -o "$dest.part" "$BASE/$path" || {
		# a stale .part from a different revision can't be resumed: start over once
		rm -f "$dest.part"
		curl -fL --retry 4 --retry-delay 5 -o "$dest.part" "$BASE/$path"
	}
	got=$(sha "$dest.part")
	if [ "$got" != "$hash" ]; then
		echo "SHA-256 mismatch for $path: expected $hash, got $got" >&2
		rm -f "$dest.part"
		exit 1
	fi
	mv "$dest.part" "$dest"
done

echo "$REVISION" >"$OUT/REVISION"
echo "done: $OUT"
