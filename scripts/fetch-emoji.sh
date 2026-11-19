#!/bin/sh
# Builds the emoji picker's list (user, 2026-11-19). Kept out of git:
#   - Unicode emoji-test.txt, Emoji 16.0 (the emoji, their order, categories and skin tones;
#     16.0 is what iOS 26.0, the oldest supported release, draws)
#   - CLDR 46 English annotations, from unicode-org/cldr-json (names and search keywords;
#     CLDR 46 goes with Emoji 16.0)
# Output: CursiveKeyboard/Emoji/Emoji.tsv (see scripts/emoji/build_emoji.py), and the
# license text ThirdParty/Emoji/Unicode-LICENSE.txt for the app's About screen.
#
# Run after cloning and whenever a pin below changes. Developer build step only: the app
# never downloads anything (see CLAUDE.md). Needs curl, shasum and python3.
#
# License: Unicode License v3 (permissive; its notice must go with copies, which About does).
# See LICENSES.md and docs/decisions.md (2026-11-19).
set -eu
cd "$(dirname "$0")/.."

EMOJI_VERSION="16.0"
CLDR_TAG="46.0.0"
CLDR_BASE="https://raw.githubusercontent.com/unicode-org/cldr-json/$CLDR_TAG"
# url sha256 file (recorded on the first fetch, 2026-11-19)
FILES="
https://unicode.org/Public/emoji/$EMOJI_VERSION/emoji-test.txt 24f0c534e86cf142e2496953e8f0e46a3e702392911eddcd29c6cced85139697 emoji-test.txt
$CLDR_BASE/cldr-json/cldr-annotations-full/annotations/en/annotations.json 2405d3f2e4c5812a4faf93d965630246269e0177ce907d863c7d6bb197e957c1 annotations.json
$CLDR_BASE/cldr-json/cldr-annotations-derived-full/annotationsDerived/en/annotations.json 603b94176ee294ba2454a0c85a2835082ff4812cbeb5bb4e3ea78664f28ba16d annotationsDerived.json
$CLDR_BASE/LICENSE 220ba0e1c43b99530d2d5bdb892a99dca0989414f51ab695ecd90163eaa1ec3b Unicode-LICENSE.txt
"

DIR=ThirdParty/Emoji
mkdir -p "$DIR" CursiveKeyboard/Emoji
echo "$FILES" | while read -r url sha name; do
    [ -n "$url" ] || continue
    if [ ! -f "$DIR/$name" ]; then
        curl -sSfL -o "$DIR/$name.part" "$url"
        mv "$DIR/$name.part" "$DIR/$name"
    fi
    got=$(shasum -a 256 "$DIR/$name" | cut -d' ' -f1)
    if [ "$got" != "$sha" ]; then
        echo "error: $name has SHA-256 $got, expected $sha" >&2
        exit 1
    fi
done
python3 scripts/emoji/build_emoji.py "$DIR/emoji-test.txt" "$DIR/annotations.json" \
    "$DIR/annotationsDerived.json" CursiveKeyboard/Emoji/Emoji.tsv
