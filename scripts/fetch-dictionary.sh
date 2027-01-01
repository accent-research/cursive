#!/bin/sh
# Builds the base English (US) word list with frequency weights. Kept out of git:
#   - SCOWL v2 / ESDB word lists (github.com/en-wl/wordlist, pinned commit), built with
#     SCOWL's own Python tooling (standard library + sqlite3)
#   - Google Books Ngram v3 English 1-grams (version 20200217), streamed and reduced to
#     word counts for 2000–2019; the ~6.5 GB of raw shards are never stored
#   - C4 (allenai/c4 `en`, pinned dataset commit), 4 of 1024 shards (~1.3 GB, ~500M
#     tokens), counted to weight contractions and possessives, which Google's corpora
#     merge ("don't" → "do not") or split ("it's" → "it 's"), and as the source of web words:
#     everyday words SCOWL lacks, filtered (build_wordlist.py, web_rows) and reviewed
# Output: ThirdParty/Dictionary/en-US.tsv (word, count, SCOWL size, source) plus the
# license notices, and the keyboard's compiled lexicon CursiveKeyboard/Lexicon/en-US.lexicon
# (a memory-mapped trie, see CursiveKeyboardKit/Lexicon/LexiconFormat.swift). The reduced Ngram and C4 counts are cached in ThirdParty/Dictionary/cache/,
# so later runs (e.g. after changing the SCOWL options) don't download them again.
#
# Run after cloning and whenever a pin below changes. Developer build step only: the
# app never downloads anything (see CLAUDE.md). Needs git, python3, curl and Xcode's swiftc.
#
# Licenses: SCOWL/ESDB (MIT-like, © Kevin Atkinson; sizes ≤ 80 and no Australian
# spelling, so only its first notice applies), Google Books Ngram (CC BY 3.0), C4 (ODC-By
# 1.0, plus the Common Crawl terms of use for the underlying text).
# See LICENSES.md and docs/decisions.md (2026-11-10).
set -eu

SCOWL_REPO="https://github.com/en-wl/wordlist"
SCOWL_COMMIT="1e5b7d3a72f47a71da5d28686c1dd4b397178485" # v2 branch, 2026-11-10
# word-list arguments: US spelling, variant level 1 (SCOWL's default dictionary settings)
SCOWL_SPELLING="A"
SCOWL_VARIANT="1"
SCOWL_SIZES="35 50 60 70 80"

# Lexicon contents: SCOWL sizes up to LEXICON_MAX_SIZE, plus size-80 words used at least
# LEXICON_EXTRA_MIN_COUNT times in 2000–2019 books (mostly common technical terms).
LEXICON_MAX_SIZE=70
LEXICON_EXTRA_SIZE=80
LEXICON_EXTRA_MIN_COUNT=50000

NGRAM_VERSION="20200217"
NGRAM_BASE="https://storage.googleapis.com/books/ngrams/books/$NGRAM_VERSION/eng"
NGRAM_FIRST_YEAR=2000
NGRAM_LAST_YEAR=2019
NGRAM_MIN_COUNT=20
# shard sha256 (of the .gz). Google publishes no checksums; these were recorded on the
# first fetch (2026-11-10) so later fetches can detect changed files.
NGRAM_SHARDS="
00000 d2568b44db1bf33e02b76373aa2861517332c84137ba3a8cee657441496c4b45
00001 ea4828275463479b5acdb055e5f5bea9f9cd518f9613dc3a2ebd84c5d3061e3c
00002 1ab1dba104d181b0aa883b0d7831cde48060c1e432204be19bb995c8efa34c1b
00003 c4a1d91fb7f29089e247450c768ac7f76b91b5225713ca36ab48fcd1da3e4e06
00004 799f6e9514c988b7655c9601a8f3abb912bf10741d4ab238a198231b664bd154
00005 e59cb5e596ba2a929dbf95fc1a44cb6d8559fc4c857a30e46ed8112ad6205b03
00006 e0d13c8664bf917a4cf40805a5191125f31275dc2a3d7f106dc132493b94753a
00007 1b9371bccc875ca5cb2ef48cd32e9b86bfe5270f4d3f83257a5d0b98a64c3bb8
00008 684d05885d5e00e60bc85cf03fe857fa4938d1f8e967b037677c5f28384214be
00009 b473a861daa57500f40b4b222b9fc58f9d2f1f64cba34525c28266b0265b22b2
00010 1815a46f1fa2d01c6cffc02a4590ab7601171e7762e668af17140df3c16eca58
00011 6438a13d25af6208ad628db5b0fe89a6705fb09960673f90fd8111fd174f1c6d
00012 39c80b9d2e2dc51d8dfc4f7870141d0b3a0082fdead87ae55f495a3bc79f2e1d
00013 7d4b084f854870d3776f5c9ba253c5690b0ad5f74b992a6e323c4676680d7c44
00014 6267febda571239df3aa1ecd20bfa0bb6126e6dbf78cb35e94a55e1a4a21df82
00015 48781c66f2211f3ad36c8785195c4b4c7926a1813c60b93e79807ce79ab0a7a7
00016 6c6af5ae894951e040b9c5f3417fc4765a92d0f28925d635eab25421a45b1410
00017 e3febf59da2f720cea6c633d7bbd5b96120b36ad205b5f58ace487e8920c6875
00018 7f2715ec65466efdba2ce2e399dff741268b58dfec4f1ab4b4820367cac65ae9
00019 98b48b4ca15846a5908d51f199fa6a80d5b937ed3d0edd7b4d09eda8b3bb7cdf
00020 e6ef1b0f26f1519cc3b9cc9d6aa3ea018b82e868785029aa581e3ff32f3a2092
00021 ebe0439514fc965ededccdeaf71c8ce8486855418a3e635c82aa5e31f9998804
00022 db63aa244891dc2fd00cb996341c7b3268a22fe7bc44d22e2e1805c3e162f85b
00023 76fb6a9a9301d8dc3ef4083602e0dea6f5a5f0457100f224fb6c3867ad98865d
"
NGRAM_PARALLEL=4

C4_COMMIT="1588ec454efa1a09f29cd18ddd04fe05fc8653a2" # huggingface.co/datasets/allenai/c4
C4_BASE="https://huggingface.co/datasets/allenai/c4/resolve/$C4_COMMIT/en"
C4_MIN_COUNT=2
# shard sha256 (Hugging Face's LFS hash for each file)
C4_SHARDS="
00000 8ef8d75b0e045dec4aa5123a671b4564466b0707086a7ed1ba8721626dfffbc9
00001 b945059cd1a343cabe311881b7840a6f0363f570e745a0eff0e687e266f6b55d
00002 2967dc7e587ced6ecb9ba617ad2d4c44901467969de5bf5b0f5a9e5b70555d75
00003 b79d9abef5741578929be0d59db9ca652a8276207ef18a944b7a5f11fef5beb6
"

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TOOLS="$ROOT/scripts/dictionary"
OUT_DIR="$ROOT/ThirdParty/Dictionary"
NGRAM_CACHE="$OUT_DIR/cache/ngram-eng-$NGRAM_VERSION-$NGRAM_FIRST_YEAR-$NGRAM_LAST_YEAR-min$NGRAM_MIN_COUNT"
# v2: with context counts for web words (c4_count.py)
C4_CACHE="$OUT_DIR/cache/c4-en-${C4_COMMIT%"${C4_COMMIT#????????}"}-min$C4_MIN_COUNT-v2"
C4_SHARD_LIST=$(echo "$C4_SHARDS" | awk 'NF {print $1}' | tr '\n' ' ')
LEXICON_DIR="$ROOT/CursiveKeyboard/Lexicon"
LEXICON_SOURCES="$ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet.swift $ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet+Tables.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconFormat.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconBuilder.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon+ReverseIndex.swift $TOOLS/BuildLexicon.swift"
# The LDNOOBW list (scripts/fetch-offensive-words.sh) is part of the stamp: it keeps offensive words out
# of the web words, and that script needs this dictionary first, so a fresh checkout builds this twice.
STAMP="lexicon-$LEXICON_MAX_SIZE-$LEXICON_EXTRA_SIZE-$LEXICON_EXTRA_MIN_COUNT-$(cat $LEXICON_SOURCES | shasum -a 256 | cut -c1-12) scowl-$SCOWL_COMMIT-$SCOWL_SPELLING$SCOWL_VARIANT-$(echo $SCOWL_SIZES | tr ' ' ,) ngram-$(basename "$NGRAM_CACHE") $(basename "$C4_CACHE")-$(echo $C4_SHARD_LIST | tr ' ' ,) $(cat "$TOOLS"/*.py "$TOOLS"/abbreviations.txt "$TOOLS"/web-exclusions.txt | shasum -a 256 | cut -c1-12) ldnoobw-$(cat "$ROOT/ThirdParty/OffensiveWords/en" 2>/dev/null | shasum -a 256 | cut -c1-12)"

# Pinned permissive licenses for optional language packs (Chinese Pinyin, Japanese Mozc).
fetch_pack_license() {
    name="$1"
    url="$2"
    expected_sha="$3"
    dest="$OUT_DIR/$name"
    mkdir -p "$OUT_DIR"
    if [ -f "$dest" ] && [ "$(shasum -a 256 "$dest" | awk '{print $1}')" = "$expected_sha" ]; then
        return 0
    fi
    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" -o "$dest.part"
    actual=$(shasum -a 256 "$dest.part" | awk '{print $1}')
    if [ "$actual" != "$expected_sha" ]; then
        rm -f "$dest.part"
        echo "error: checksum mismatch for $url (expected $expected_sha, got $actual)" >&2
        exit 1
    fi
    mv "$dest.part" "$dest"
}
fetch_pack_license "OpenCC-LICENSE.txt" \
    "https://raw.githubusercontent.com/BYVoid/OpenCC/553a89715de7a5dabcd5706b8987179e7fe82eec/LICENSE" \
    "b534e465949558eec2597b04f5092b5e161236a68dfbfd04d547592ac3964308"
fetch_pack_license "PinyinData-LICENSE.txt" \
    "https://raw.githubusercontent.com/mozillazg/pinyin-data/5294a278fbb187bd8fe966b7e83151e0416f22b3/LICENSE" \
    "9c048697be2502a16e8bcb282d5d465a07295b2def0ffb05a269c5d39dbe1586"
fetch_pack_license "PhrasePinyinData-LICENSE.txt" \
    "https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/99b9fa87503f6598c94dd7c083c170b71675410b/LICENSE" \
    "89ac55df747e4776088c3e77531ef61b973a1a59dd8e6a4548a58996da9a4f70"
fetch_pack_license "Jieba-LICENSE.txt" \
    "https://raw.githubusercontent.com/fxsjy/jieba/67fa2e36e72f69d9134b8a1037b83fbb070b9775/LICENSE" \
    "18ba0984839f85853b29fadaf992f7dba8fd0ca0fbeae34de2b8735222dc7a37"
fetch_pack_license "Mozc-LICENSE.txt" \
    "https://raw.githubusercontent.com/google/mozc/83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb/LICENSE" \
    "44cdd923b91ea9199293abecc2762c70c87dbf1e581c027a94c416368d1a648c"
fetch_pack_license "Mozc-Dictionary-README.txt" \
    "https://raw.githubusercontent.com/google/mozc/83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb/src/data/dictionary_oss/README.txt" \
    "6b1de66bc6fa30e0b45dc45b8c8f6c57bd78aff923c261a3efffac8eb86f7bac"
fetch_pack_license "ICU-LICENSE.txt" \
    "https://raw.githubusercontent.com/unicode-org/icu/37111b824325da8a7d0500c7073372d2d65c0334/LICENSE" \
    "e09827667e0bb3c808b2a463548ba814a5e6249b67353234d70c8dfc2bcc417d"

if [ "$(cat "$OUT_DIR/.version" 2>/dev/null || true)" = "$STAMP" ] && [ -f "$LEXICON_DIR/en-US.lexicon" ] &&
    [ "${1:-}" != "--force" ]; then
    echo "Dictionary already built."
    exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cursive-dict.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# --- Google Books Ngram: one shard at a time, streamed through the reducer -----------
mkdir -p "$NGRAM_CACHE"
echo "Reducing Google Books Ngram $NGRAM_VERSION English 1-grams (cached shards are skipped)…"
echo "$NGRAM_SHARDS" | while read -r shard sha; do
    [ -n "$shard" ] || continue
    [ -f "$NGRAM_CACHE/$shard.tsv" ] && continue
    echo "$shard $sha"
done | (
    export NGRAM_CACHE NGRAM_BASE TOOLS NGRAM_FIRST_YEAR NGRAM_LAST_YEAR NGRAM_MIN_COUNT
    # Each "shard sha" line becomes $1 $2 of the inner sh; exit 255 stops xargs.
    xargs -P "$NGRAM_PARALLEL" -L 1 sh -c '
    shard=$1 pinned=$2
    url="$NGRAM_BASE/1-$shard-of-00024.gz"
    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" |
        python3 -I "$TOOLS/ngram_reduce.py" "$NGRAM_FIRST_YEAR" "$NGRAM_LAST_YEAR" "$NGRAM_MIN_COUNT" \
            "$NGRAM_CACHE/$shard.part" "$NGRAM_CACHE/$shard.sha" 2>/dev/null || exit 255
    actual=$(cat "$NGRAM_CACHE/$shard.sha")
    if [ "$pinned" != "-" ] && [ "$actual" != "$pinned" ]; then
        echo "error: checksum mismatch for $url" >&2
        echo "  expected $pinned" >&2
        echo "  got      $actual" >&2
        rm -f "$NGRAM_CACHE/$shard.part"
        exit 255
    fi
    [ "$pinned" = "-" ] && echo "  warning: shard $shard is not pinned; sha256 $actual" >&2
    mv "$NGRAM_CACHE/$shard.part" "$NGRAM_CACHE/$shard.tsv"
    echo "  shard $shard done"
' _
) || { echo "error: Ngram reduction failed" >&2; exit 1; }

# --- C4: a few shards, streamed through the counter ----------------------------------
mkdir -p "$C4_CACHE"
echo "Counting C4 shards (cached shards are skipped)…"
echo "$C4_SHARDS" | while read -r shard sha; do
    [ -n "$shard" ] || continue
    [ -f "$C4_CACHE/$shard.tsv" ] && continue
    echo "$shard $sha"
done | (
    export C4_CACHE C4_BASE TOOLS C4_MIN_COUNT
    xargs -P 4 -L 1 sh -c '
    shard=$1 pinned=$2
    url="$C4_BASE/c4-train.$shard-of-01024.json.gz"
    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" |
        python3 -I "$TOOLS/c4_count.py" "$C4_MIN_COUNT" "$C4_CACHE/$shard.part" "$C4_CACHE/$shard.sha" \
            "$C4_CACHE/$shard.context.part" 2>/dev/null || exit 255
    actual=$(cat "$C4_CACHE/$shard.sha")
    if [ "$actual" != "$pinned" ]; then
        echo "error: checksum mismatch for $url" >&2
        echo "  expected $pinned" >&2
        echo "  got      $actual" >&2
        rm -f "$C4_CACHE/$shard.part"
        exit 255
    fi
    mv "$C4_CACHE/$shard.context.part" "$C4_CACHE/$shard.context"
    mv "$C4_CACHE/$shard.part" "$C4_CACHE/$shard.tsv"
    echo "  shard $shard done"
' _
) || { echo "error: C4 counting failed" >&2; exit 1; }

# --- SCOWL: pinned commit, built with its own tooling ---------------------------------
echo "Building SCOWL word lists (commit ${SCOWL_COMMIT%"${SCOWL_COMMIT#????????}"})…"
git init -q "$WORK/scowl"
git -C "$WORK/scowl" fetch -q --depth 1 "$SCOWL_REPO" "$SCOWL_COMMIT"
git -C "$WORK/scowl" checkout -q FETCH_HEAD
[ "$(git -C "$WORK/scowl" rev-parse HEAD)" = "$SCOWL_COMMIT" ] || { echo "error: SCOWL commit mismatch" >&2; exit 1; }
# Not run with -I: SCOWL's scripts import their own libscowl package from the checkout.
(cd "$WORK/scowl" && python3 ./combine.py create-db scowl.db >/dev/null)
mkdir -p "$WORK/lists"
for size in $SCOWL_SIZES; do
    (cd "$WORK/scowl" && python3 ./scowl --db scowl.db word-list "$size" "$SCOWL_SPELLING" "$SCOWL_VARIANT" 2>/dev/null) >"$WORK/lists/wl-$size.txt"
    echo "  size $size: $(wc -l <"$WORK/lists/wl-$size.txt" | tr -d ' ') words"
done
# For web words: what SCOWL knows beyond the lexicon (size 95, US; and every spelling and variant).
(cd "$WORK/scowl" && python3 ./scowl --db scowl.db word-list 95 "$SCOWL_SPELLING" "$SCOWL_VARIANT" 2>/dev/null) >"$WORK/lists/wl-95.txt"
for spelling in A B Z C D; do
    (cd "$WORK/scowl" && python3 ./scowl --db scowl.db word-list 95 "$spelling" 9 2>/dev/null)
done | sort -u >"$WORK/lists/other-95.txt"

# --- Join -------------------------------------------------------------------------------
cat "$NGRAM_CACHE"/*.tsv >"$WORK/ngram.tsv"
for shard in $C4_SHARD_LIST; do cat "$C4_CACHE/$shard.tsv"; done >"$WORK/c4.tsv"
for shard in $C4_SHARD_LIST; do cat "$C4_CACHE/$shard.context"; done >"$WORK/c4-context.tsv"
# Web words (user, 2026-11-22): the review file lists them and the rejected candidates.
python3 -I "$TOOLS/build_wordlist.py" "$WORK/lists" "$WORK/ngram.tsv" "$WORK/c4.tsv" "$WORK/en-US.tsv" \
    "$TOOLS/abbreviations.txt" --web "$WORK/c4-context.tsv" --exclusions "$TOOLS/web-exclusions.txt" \
    --slurs "$ROOT/scripts/offensive/slurs.sha256" --offensive "$ROOT/ThirdParty/OffensiveWords/en" \
    --slang "$TOOLS/slang.txt" --review "$OUT_DIR/web-review.tsv"

mv "$WORK/en-US.tsv" "$OUT_DIR/en-US.tsv"
cp "$WORK/scowl/Copyright" "$OUT_DIR/SCOWL-Copyright.txt"
cat >"$OUT_DIR/GoogleBooksNgram-NOTICE.txt" <<EOF
Word frequencies derived from the Google Books Ngram Viewer dataset, version
$NGRAM_VERSION (English 1-grams, years ${NGRAM_FIRST_YEAR}–${NGRAM_LAST_YEAR}), © Google,
licensed under the Creative Commons Attribution 3.0 Unported License
(creativecommons.org/licenses/by/3.0/). Changes: counts summed over those years,
matched to SCOWL words, case-folded, and reduced to a frequency per word.
EOF
cat >"$OUT_DIR/C4-NOTICE.txt" <<NOTICE
Weights for words with apostrophes (contractions and possessives), the hyphenated words
("built-in", "t-shirt") with their weights, and everyday words the SCOWL lists lack
("spacebar", "unfollow") with their weights, are derived from word counts in C4 (allenai/c4, "en" variant, Hugging Face revision $C4_COMMIT,
shards ${C4_SHARD_LIST}of 1024), made available by the Allen Institute for AI under
the Open Data Commons Attribution License (ODC-By) v1.0
(opendatacommons.org/licenses/by/1-0/). The underlying text is from Common Crawl
(commoncrawl.org) and subject to the Common Crawl terms of use.
NOTICE
cat >"$OUT_DIR/FineWeb-NOTICE.txt" <<NOTICE
Regional English (en-GB, en-CA, en-AU) and multilingual optional language pack
context models (n-gram tables and per-language neural context models) are derived
from FineWeb (HuggingFaceFW/fineweb, revision 9bb295ddab0e05d785b879661af7260fed5140fc)
and FineWeb-2 (HuggingFaceFW/fineweb-2, revision af9c13333eb981300149d5ca60a8e9d659b276b9),
made available by Hugging Face under the Open Data Commons Attribution License (ODC-By)
v1.0 (opendatacommons.org/licenses/by/1-0/). The underlying text is from Common Crawl
(commoncrawl.org) and subject to the Common Crawl terms of use.
NOTICE
# --- Lexicon: compiled with the app's own format code ------------------------------------
echo "Compiling the lexicon…"
# Module caches inside the work dir, so this also runs in sandboxed shells.
mkdir -p "$WORK/swift-cache"
TMPDIR="$WORK/swift-cache" CLANG_MODULE_CACHE_PATH="$WORK/swift-cache" \
    xcrun swiftc -O -parse-as-library -module-cache-path "$WORK/swift-cache" $LEXICON_SOURCES -o "$WORK/build-lexicon"
"$WORK/build-lexicon" "$OUT_DIR/en-US.tsv" "$WORK/en-US.lexicon" \
    "$LEXICON_MAX_SIZE" "$LEXICON_EXTRA_SIZE" "$LEXICON_EXTRA_MIN_COUNT"
mkdir -p "$LEXICON_DIR"
mv "$WORK/en-US.lexicon" "$LEXICON_DIR/en-US.lexicon"

echo "$STAMP" >"$OUT_DIR/.version"
echo "Done: $OUT_DIR/en-US.tsv ($(wc -l <"$OUT_DIR/en-US.tsv" | tr -d ' ') words)."
