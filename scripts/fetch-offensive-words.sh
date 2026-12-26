#!/bin/sh
# Builds the word lists for Learning → Offensive words (user, 2026-11-20; expanded to 20
# LDNOOBW languages on 2026-12-24). Kept out of git:
#   - LDNOOBW lists ("List of Dirty, Naughty, Obscene, and Otherwise Bad Words",
#     Shutterstock, CC BY 4.0), pinned to a commit
# Output:
#   - CursiveKeyboard/OffensiveWords/OffensiveWords.tsv (English, filtered against en-US.tsv)
#   - CursiveKeyboard/OffensiveWords/OffensiveWords-<scope>.tsv (22 additional LDNOOBW scopes)
#   - ThirdParty/OffensiveWords/LDNOOBW-LICENSE.txt for the app's About screen
#
# Run after cloning and whenever a pin below changes, after scripts/fetch-dictionary.sh; then run that
# again (it leaves LDNOOBW's words out of the web words) and this once more. Developer build step only: the app
# never downloads anything (see CLAUDE.md). Needs curl, shasum and python3.
#
# License: CC BY 4.0 (attribution in About; our changes: only single words, English filtered to the
# dictionary, two levels, everyday words left out). See LICENSES.md and docs/decisions.md.
set -eu
cd "$(dirname "$0")/.."

COMMIT="5faf2ba42d7b1c0977169ec3611df25a3c08eb13" # 2020-07-13, the latest on 2026-11-20
BASE="https://raw.githubusercontent.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words/$COMMIT"
# url sha256 file (recorded on fetch, 2026-11-20 / 2026-12-24)
FILES="
$BASE/en af851ecef1d5f212caba17339b12ac39cc2fef7d78c74876f67237644fcee8bd en
$BASE/ar 23dbd9c55257bf2a4965f46664dc7eac04b61ff4eb3571e41f7e964c7c3ed96b ar
$BASE/cs 90706df86709bade1ca39cf9f9d9836409c674fc3bffcb7525bdd20e59b596bc cs
$BASE/da ddb46ab67e955d1a5f49c89c18497d23c3d8d6d2522f3740a5d7583f90e434c6 da
$BASE/de ebe44d7772897390e27f7bec412fdcdf0efc294e4db157f8487c4cd8d4fabd55 de
$BASE/es 073334261cc2e7c08339faefd2f19f9623e8240a0ac18fe2a26c368b897496ce es
$BASE/fa 85828629b90fd18a3f6f6efb1934c1294103c33d1c28c0653970adfa179169e9 fa
$BASE/fi 3e0b35b2533ba22fb526d882bea250ddfad907ee7548aacbe15db17e21034c62 fi
$BASE/fil fb4b43691b1249fee2eca1e66795daedda8e7366d42abcde6553dce611d23d99 fil
$BASE/fr 79763a705e08256b393952852bb63aa903f4485e0ef02f70735f5e50efff213c fr
$BASE/hi 83636e9b7a5260451e09e9e471f81dad9f082d107a82da77047e57d7856ed0cc hi
$BASE/hu a6943a971496f16e9a9d59ba6fde146d229699600e9636828d8d34ed9160aff5 hu
$BASE/it d413f41018d58aa79d2c4809d0161f29ffd5652c4dc34c5b7b9ade680ee5599a it
$BASE/ja f83c4d0843ea6474c17bf171edd72b616b3af403f8613f2cde1bd841faf6f316 ja
$BASE/ko 0dd4b74ffea6e3bb35d658e6d8262b53ee99281eaa48ecb515a2065bfcc7f69d ko
$BASE/nl 8298ba0cdc3ca9a1989c349b8ad0148e4504c2804f2f2fb6c2f52bfb39c5ae71 nl
$BASE/no e55b46bcec1ea288256924523a997d8d99e124c9aa3e61cbbbfaeca294f745b4 no
$BASE/pl 98cf824e3692255645c5a72d5913f26fd4f20930f725683b4c96bb312ca5d9b3 pl
$BASE/pt 05ef524b0bb7f83f87257f6ec4dabf70e16b8bb6930f769fb93deaf608ff196d pt
$BASE/ru 2598adabd2b761733d72a68d8ee4fcc1d2c38f2f85b6ff489985c6ce1d93bf75 ru
$BASE/sv 77f3f99a89bd3b2bde6a654741bacfcb3acca3f5c804af4d8d3fea11e09ea562 sv
$BASE/th 835036d87a3a67738e388cd6de92e3c995c186a1427b4e830fe7b85483c257e7 th
$BASE/tr 6c7ae03baee0f3fdc22eed169030567669005dad9a1923e0b571c4bd4f2f2ab5 tr
$BASE/zh a1d9aa037c8b039ef3b40148b3364ce2ca62ce4a955b7082a16ad99f6cbd1bc0 zh
$BASE/LICENSE 55bfbc1759943f7d19acfc68e35644b7fbe10cd8d39ab3551ce5ecff5dda9979 LDNOOBW-LICENSE.txt
https://raw.githubusercontent.com/BYVoid/OpenCC/553a89715de7a5dabcd5706b8987179e7fe82eec/data/dictionary/STCharacters.txt 12db6e837e7c68a3055360aa7cb49e80e23e0ea4704fdce78a7ccda3730b4016 STCharacters.txt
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

for scope in ar cs da de es fa fi fil fr hu it ko nl no pl pt ru sv tr; do
    python3 scripts/offensive/build_offensive.py --multilang "$scope" "$DIR/$scope" \
        scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-$scope.tsv"
done
python3 scripts/offensive/build_offensive.py --multilang zh-Hans "$DIR/zh" \
    scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-zh-Hans.tsv" \
    --everyday scripts/offensive/everyday-zh-Hans.txt
python3 scripts/offensive/build_offensive.py --multilang zh-Hant "$DIR/zh" \
    scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-zh-Hant.tsv" \
    --opencc-chars "$DIR/STCharacters.txt" --everyday scripts/offensive/everyday-zh-Hant.txt
python3 scripts/offensive/build_offensive.py --multilang ja "$DIR/ja" \
    scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-ja.tsv" \
    --everyday scripts/offensive/everyday-ja.txt
python3 scripts/offensive/build_offensive.py --multilang hi "$DIR/hi" \
    scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-hi.tsv" \
    --everyday scripts/offensive/everyday-hi.txt
python3 scripts/offensive/build_offensive.py --multilang th "$DIR/th" \
    scripts/offensive/slurs-multilang.sha256 "CursiveKeyboard/OffensiveWords/OffensiveWords-th.tsv" \
    --everyday scripts/offensive/everyday-th.txt
