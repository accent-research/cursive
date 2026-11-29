#!/bin/sh
# Chronological per-author email text for `cursive_train.personalization_eval` (2026-11-28),
# pinned by commit and SHA-256, into training/data/personalization/. Evaluation only: never
# trained on, never shipped in the app.
#   - Enron Personalization Validation Set (Fowler et al., CHI 2015; released by Google Research,
#     45 dev authors + 44 test authors, chronological sent emails).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/data/personalization"
COMMIT="79e8a3be7b1cbe174b74c7fd75b6299107db462f"
SHA256="f945a2a55b49b268b5f96f245fb79619332b543688253202a56c878eb7ccedc8"
ARCHIVE="$HERE/data/enron-personalization-$COMMIT.tar.gz"

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

if [ -f "$OUT/text/dev/dev01.message.text.tsv" ] && [ -f "$OUT/text/test/tst01.message.text.tsv" ]; then
	echo "ok       personalization/ (45 dev + 44 test authors)"
	exit 0
fi

if [ ! -f "$ARCHIVE" ] || [ "$(sha "$ARCHIVE")" != "$SHA256" ]; then
	echo "fetching EnronPersonalizationValidation ($COMMIT)"
	curl -fL --retry 4 -o "$ARCHIVE.part" \
		"https://codeload.github.com/google-research-datasets/EnronPersonalizationValidation/tar.gz/$COMMIT"
	got=$(sha "$ARCHIVE.part")
	if [ "$got" != "$SHA256" ]; then
		echo "SHA-256 mismatch: expected $SHA256, got $got" >&2
		rm -f "$ARCHIVE.part"
		exit 1
	fi
	mv "$ARCHIVE.part" "$ARCHIVE"
fi

mkdir -p "$OUT"
tar -xzf "$ARCHIVE" -C "$OUT" --strip-components=1
rm -f "$ARCHIVE"
echo "ok       personalization/ (unpacked)"
