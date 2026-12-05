#!/bin/sh
# Real human touchscreen tap-typing traces for `cursive_train.noisy_typing_eval` (2026-11-29),
# pinned by Zenodo record and SHA-256, into training/data/noisy-typing/. Evaluation only: never
# trained on, never shipped in the app.
#   - Vertanen, K. & Kristensson, P. O., "A Dataset of Noisy Typing on QWERTY Keyboards"
#     (ACM IUI 2023; Zenodo record 24225302, JSON release).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/data/noisy-typing"
RECORD="24225302"
SHA256="286468f58cc2d91acda2955035db15ec06eb309ae40dce1af16ebdb24e7fa821"
JSON_SHA256="8f6a7f2eed0775b0d631f8f465f295254e1eebcfec3d1a0f734d9cdeeb15ff17"
KB_SHA256="a8c1155237c9292642216eb35ffc48e415514b65f3fb2e8a36681c436be951e6"
ARCHIVE="$OUT/vertanen_noisy_typing_json.zip"

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

if [ -f "$OUT/noisy_typing/json/noisy_typing.json" ] && [ -f "$OUT/noisy_typing/json/keyboards.json" ]; then
	if [ "$(sha "$OUT/noisy_typing/json/noisy_typing.json")" = "$JSON_SHA256" ] \
		&& [ "$(sha "$OUT/noisy_typing/json/keyboards.json")" = "$KB_SHA256" ]; then
		echo "ok       noisy-typing/ (Vertanen & Kristensson IUI 2023)"
		exit 0
	fi
fi

mkdir -p "$OUT"
if [ ! -f "$ARCHIVE" ] || [ "$(sha "$ARCHIVE")" != "$SHA256" ]; then
	echo "fetching Vertanen & Kristensson IUI 2023 noisy-typing JSON (Zenodo $RECORD)"
	curl -fL --retry 4 -o "$ARCHIVE.part" \
		"https://zenodo.org/records/$RECORD/files/noisy_typing_json.zip?download=1"
	got=$(sha "$ARCHIVE.part")
	if [ "$got" != "$SHA256" ]; then
		echo "SHA-256 mismatch: expected $SHA256, got $got" >&2
		rm -f "$ARCHIVE.part"
		exit 1
	fi
	mv "$ARCHIVE.part" "$ARCHIVE"
fi

unzip -qo "$ARCHIVE" -d "$OUT"
echo "ok       noisy-typing/ (unpacked)"
