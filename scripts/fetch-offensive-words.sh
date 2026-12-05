#!/bin/sh
# Builds the word list for Learning → Offensive words (user, 2026-11-20). Kept out of git:
#   - LDNOOBW's English list ("List of Dirty, Naughty, Obscene, and Otherwise Bad Words",
#     Shutterstock, CC BY 4.0), pinned to a commit
# Output: CursiveKeyboard/OffensiveWords/OffensiveWords.tsv (scripts/offensive/build_offensive.py),
# from the list, the dictionary (run scripts/fetch-dictionary.sh first), our slur hashes
# (scripts/offensive/slurs.sha256) and everyday words left alone (scripts/offensive/everyday.txt);
# and the license text ThirdParty/OffensiveWords/LDNOOBW-LICENSE.txt for the app's About screen.
#
# Run after cloning and whenever a pin below changes, after scripts/fetch-dictionary.sh; then run that
# again (it leaves LDNOOBW's words out of the web words) and this once more. Developer build step only: the app
# never downloads anything (see CLAUDE.md). Needs curl, shasum and python3.
#
# License: CC BY 4.0 (attribution in About; our changes: only single words the dictionary has,
# in two levels, everyday words left out). See LICENSES.md and docs/decisions.md (2026-11-20).
set -eu
cd "$(dirname "$0")/.."

COMMIT="5faf2ba42d7b1c0977169ec3611df25a3c08eb13" # 2020-07-13, the latest on 2026-11-20
BASE="https://raw.githubusercontent.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words/$COMMIT"
# url sha256 file (recorded on the first fetch, 2026-11-20)
FILES="
$BASE/en af851ecef1d5f212caba17339b12ac39cc2fef7d78c74876f67237644fcee8bd en
$BASE/LICENSE 55bfbc1759943f7d19acfc68e35644b7fbe10cd8d39ab3551ce5ecff5dda9979 LDNOOBW-LICENSE.txt
"

DIR=ThirdParty/OffensiveWords
DICTIONARY=ThirdParty/Dictionary/en-US.tsv
[ -f "$DICTIONARY" ] || { echo "error: $DICTIONARY missing: run scripts/fetch-dictionary.sh first" >&2; exit 1; }
mkdir -p "$DIR" CursiveKeyboard/OffensiveWords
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
python3 scripts/offensive/build_offensive.py "$DIR/en" "$DICTIONARY" scripts/offensive/slurs.sha256 \
    scripts/offensive/everyday.txt CursiveKeyboard/OffensiveWords/OffensiveWords.tsv
