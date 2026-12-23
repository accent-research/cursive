#!/bin/sh
# Builds Wave-1 downloadable language packs (.lexicon, CNG3 v4 .ngram, and Apple-hosted on-demand
# Managed Background Assets .aar archives via `xcrun ba-package`).
#
# Permissively licensed sources only (no GPL, no CC BY-NC):
#   - Regional English (en-GB, en-CA, en-AU): SCOWL v2 (MIT-like, spelling codes B/C/D, sizes <= 80;
#     includes Benjamin Titze's AU notice in bundled SCOWL-Copyright.txt) + cached Google Books
#     Ngram (CC BY 3.0) / C4 (ODC-By 1.0) counts + English C4 shard 00000 for CNG3 v4 n-grams.
#   - European Wave-1 (es, fr-FR, fr-CA, de, pt, it, nl): pinned allenai/c4 multilingual shards
#     (ODC-By 1.0, plus Common Crawl terms of use), or local UTF-8/gzip corpora via --corpus-dir.
#
# Developer build step only: Cursive never downloads anything automatically; users opt in from
# Settings -> Languages.
#
# Usage:
#   scripts/build-language-packs.sh [--lang <id>] [--corpus-dir <dir>] [--max-docs <n>] [--skip-package]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TOOLS="$ROOT/scripts/dictionary"
OUT_ROOT="$ROOT/ThirdParty/LanguagePacks"
DIST_DIR="$OUT_ROOT/dist"
CACHE_DIR="$OUT_ROOT/cache"

SCOWL_REPO="https://github.com/en-wl/wordlist"
SCOWL_COMMIT="1e5b7d3a72f47a71da5d28686c1dd4b397178485"
SCOWL_VARIANT="1"
SCOWL_SIZES="35 50 60 70 80"
LEXICON_MAX_SIZE=70
LEXICON_EXTRA_SIZE=80
LEXICON_EXTRA_MIN_COUNT=50000

C4_COMMIT="1588ec454efa1a09f29cd18ddd04fe05fc8653a2"
C4_EN_BASE="https://huggingface.co/datasets/allenai/c4/resolve/$C4_COMMIT/en"
C4_MULTI_BASE="https://huggingface.co/datasets/allenai/c4/resolve/$C4_COMMIT/multilingual"
ALL_LANGS="en-GB en-CA en-AU es fr-FR fr-CA de pt it nl tr pl sv no da fi cs sk hu ro ca id vi ms"

TARGET_LANGS="$ALL_LANGS"
CORPUS_DIR=""
MAX_DOCS="${MAX_DOCS:-80000}"
SKIP_PACKAGE=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --lang)
            TARGET_LANGS="$2"
            shift 2
            ;;
        --corpus-dir)
            CORPUS_DIR="$2"
            shift 2
            ;;
        --max-docs)
            MAX_DOCS="$2"
            shift 2
            ;;
        --skip-package)
            SKIP_PACKAGE=1
            shift
            ;;
        *)
            echo "usage: $0 [--lang <id>] [--corpus-dir <dir>] [--max-docs <n>] [--skip-package]" >&2
            exit 2
            ;;
    esac
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cursive-langpacks.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

LEXICON_SOURCES="$ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet.swift $ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet+Tables.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconFormat.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconBuilder.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon.swift $TOOLS/BuildSimpleLexicon.swift"
mkdir -p "$WORK/swift-cache" "$OUT_ROOT" "$DIST_DIR" "$CACHE_DIR"
echo "Compiling BuildSimpleLexicon..."
TMPDIR="$WORK/swift-cache" CLANG_MODULE_CACHE_PATH="$WORK/swift-cache" \
    xcrun swiftc -O -parse-as-library -module-cache-path "$WORK/swift-cache" \
    $LEXICON_SOURCES -o "$WORK/build-simple-lexicon"

sha256_of() {
    shasum -a 256 "$1" | awk '{print $1}'
}

fetch_pinned_shard() {
    name="$1"
    url="$2"
    expected_sha="$3"
    dest="$CACHE_DIR/$name"
    if [ -f "$dest" ]; then
        actual=$(sha256_of "$dest")
        if [ "$actual" = "$expected_sha" ]; then
            echo "$dest"
            return 0
        fi
        echo "warning: checksum mismatch for cached $dest; re-downloading..." >&2
        rm -f "$dest"
    fi
    echo "Fetching $url..." >&2
    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" -o "$dest.part"
    actual=$(sha256_of "$dest.part")
    if [ "$actual" != "$expected_sha" ]; then
        rm -f "$dest.part"
        echo "error: checksum mismatch for $url (expected $expected_sha, got $actual)" >&2
        exit 1
    fi
    mv "$dest.part" "$dest"
    echo "$dest"
}

shard_info_for_prefix() {
    case "$1" in
        en) echo "c4-en-00000.json.gz|$C4_EN_BASE/c4-train.00000-of-01024.json.gz|8ef8d75b0e045dec4aa5123a671b4564466b0707086a7ed1ba8721626dfffbc9" ;;
        es) echo "c4-es-00000.json.gz|$C4_MULTI_BASE/c4-es.tfrecord-00000-of-02048.json.gz|398b32b956a75e7251b2c19f5316de05002efc4f40d1bbcc0d389ce60e642a99" ;;
        fr) echo "c4-fr-00000.json.gz|$C4_MULTI_BASE/c4-fr.tfrecord-00000-of-02048.json.gz|a290916d27580f2d65365cfe34608bf40e9dda3e705df5e440e284e8313ae2f0" ;;
        de) echo "c4-de-00000.json.gz|$C4_MULTI_BASE/c4-de.tfrecord-00000-of-02048.json.gz|01beffd91afce935ebe42696e0cf378477e92ec142a8294aaf54a3f4d4bdb50c" ;;
        pt) echo "c4-pt-00000.json.gz|$C4_MULTI_BASE/c4-pt.tfrecord-00000-of-01024.json.gz|3259fbd91dd29ca29249b173aa60bcc697930e6ab52080e225b4629b5453e925" ;;
        it) echo "c4-it-00000.json.gz|$C4_MULTI_BASE/c4-it.tfrecord-00000-of-01024.json.gz|1b79f38c202b22e53ed1b4ce00ec3b3688dbe4135567db7f15719d3e4de6cdc0" ;;
        nl) echo "c4-nl-00000.json.gz|$C4_MULTI_BASE/c4-nl.tfrecord-00000-of-01024.json.gz|cdeb1f1d62a49565922ce7390cd8a4642ab981b6b5e8b27937c5b7e81f7c52d1" ;;
        tr) echo "c4-tr-00000.json.gz|$C4_MULTI_BASE/c4-tr.tfrecord-00000-of-01024.json.gz|c1e08fe8ebabd19e94651cb04dbef7a1e8c3beb69a6bb371e8fe6d606c5c476c" ;;
        pl) echo "c4-pl-00000.json.gz|$C4_MULTI_BASE/c4-pl.tfrecord-00000-of-01024.json.gz|d9174eaf389579ddfb8e583a8fa1d10a3600383508a5e57df6e23da238ba9e0d" ;;
        sv) echo "c4-sv-00000.json.gz|$C4_MULTI_BASE/c4-sv.tfrecord-00000-of-01024.json.gz|b0967647f518803537aa44e8701d13ac784493d910c026e7a88df9250d9807b8" ;;
        no) echo "c4-no-00000.json.gz|$C4_MULTI_BASE/c4-no.tfrecord-00000-of-01024.json.gz|2ff93cd0c25d93ca29f1cde0eda2200676c896a362f1a4de606748d684082522" ;;
        da) echo "c4-da-00000.json.gz|$C4_MULTI_BASE/c4-da.tfrecord-00000-of-01024.json.gz|82451e5f8b9ca0b498657a1d9f51a42cf539bdad48c7c93e13654e2954a7a09d" ;;
        fi) echo "c4-fi-00000.json.gz|$C4_MULTI_BASE/c4-fi.tfrecord-00000-of-01024.json.gz|43d5d52a526e7d84327edfba285b8eb3baa51a7a01d31fc68b6e36d7db9ae538" ;;
        cs) echo "c4-cs-00000.json.gz|$C4_MULTI_BASE/c4-cs.tfrecord-00000-of-01024.json.gz|7d5fb079a6b1cd7111f8bf2d20d3328face0ebc3230f1a21d99689eec48e4530" ;;
        sk) echo "c4-sk-00000.json.gz|$C4_MULTI_BASE/c4-sk.tfrecord-00000-of-00512.json.gz|f7abb6b322e9ce3e767df2c37efd22971de42bbb027c47abd821e515276d5754" ;;
        hu) echo "c4-hu-00000.json.gz|$C4_MULTI_BASE/c4-hu.tfrecord-00000-of-01024.json.gz|9ffe0588b0b3d0199538074a14eb67f4cbed424ba117d4e49e1e6e67a43249dc" ;;
        ro) echo "c4-ro-00000.json.gz|$C4_MULTI_BASE/c4-ro.tfrecord-00000-of-01024.json.gz|e51f16f757d10578c34e8499f7fedfbf2bae3cefea9b3d0e6f3d8a3fd065e362" ;;
        ca) echo "c4-ca-00000.json.gz|$C4_MULTI_BASE/c4-ca.tfrecord-00000-of-00512.json.gz|777ec460a84ea3b0f21570c0a07240df4a690e1e0be89631d44bb32978013b1e" ;;
        id) echo "c4-id-00000.json.gz|$C4_MULTI_BASE/c4-id.tfrecord-00000-of-01024.json.gz|4d564ade593184a46f5da652bc46156eac423384ae611e3af1b8ca50b3c2a284" ;;
        vi) echo "c4-vi-00000.json.gz|$C4_MULTI_BASE/c4-vi.tfrecord-00000-of-01024.json.gz|98e17b40ae10573ff3f1e39117902671296ff365924039093403ccf9941fb68f" ;;
        ms) echo "c4-ms-00000.json.gz|$C4_MULTI_BASE/c4-ms.tfrecord-00000-of-00512.json.gz|92be572b85ecdf45a718973a9fa6b1078898d6e27406b9e5c41256672c8b921a" ;;
        *) echo "" ;;
    esac
}

c4_prefix_for_lang() {
    case "$1" in
        en-GB|en-CA|en-AU) echo "en" ;;
        es) echo "es" ;;
        fr-FR|fr-CA) echo "fr" ;;
        de) echo "de" ;;
        pt) echo "pt" ;;
        it) echo "it" ;;
        nl) echo "nl" ;;
        tr|pl|sv|no|da|fi|cs|sk|hu|ro|ca|id|vi|ms) echo "$1" ;;
        *) echo "" ;;
    esac
}

scowl_code_for_lang() {
    case "$1" in
        en-GB) echo "B" ;;
        en-CA) echo "C" ;;
        en-AU) echo "D" ;;
        *) echo "" ;;
    esac
}

ensure_scowl_db() {
    scowl_dir="$CACHE_DIR/scowl"
    if [ ! -d "$scowl_dir/.git" ] || [ "$(git -C "$scowl_dir" rev-parse HEAD 2>/dev/null || true)" != "$SCOWL_COMMIT" ]; then
        rm -rf "$scowl_dir"
        echo "Fetching SCOWL v2 (commit ${SCOWL_COMMIT%"${SCOWL_COMMIT#????????}"})..." >&2
        git init -q "$scowl_dir"
        git -C "$scowl_dir" fetch -q --depth 1 "$SCOWL_REPO" "$SCOWL_COMMIT"
        git -C "$scowl_dir" checkout -q FETCH_HEAD
        if [ "$(git -C "$scowl_dir" rev-parse HEAD)" != "$SCOWL_COMMIT" ]; then
            echo "error: SCOWL commit mismatch" >&2
            exit 1
        fi
    fi
    if [ ! -f "$scowl_dir/scowl.db" ]; then
        echo "Creating SCOWL SQLite database..." >&2
        (cd "$scowl_dir" && python3 ./combine.py create-db scowl.db >/dev/null)
    fi
    if [ ! -f "$CACHE_DIR/other-95.txt" ]; then
        for sp in A B Z C D; do
            (cd "$scowl_dir" && python3 ./scowl --db scowl.db word-list 95 "$sp" 9 2>/dev/null)
        done | sort -u >"$CACHE_DIR/other-95.txt"
    fi
}

prepare_english_caches() {
    NGRAM_CACHE="$ROOT/ThirdParty/Dictionary/cache/ngram-eng-20200217-2000-2019-min20"
    C4_EN_CACHE="$ROOT/ThirdParty/Dictionary/cache/c4-en-1588ec45-min2-v2"
    if [ ! -d "$NGRAM_CACHE" ] || [ ! -d "$C4_EN_CACHE" ]; then
        echo "error: missing cached English counts ($NGRAM_CACHE / $C4_EN_CACHE); run scripts/fetch-dictionary.sh first" >&2
        exit 1
    fi
    if [ ! -f "$WORK/ngram-en.tsv" ]; then
        cat "$NGRAM_CACHE"/*.tsv >"$WORK/ngram-en.tsv"
        cat "$C4_EN_CACHE"/0000?.tsv >"$WORK/c4-en.tsv"
        cat "$C4_EN_CACHE"/0000?.context >"$WORK/c4-en-context.tsv"
    fi
}

build_regional_english_wordlist() {
    lang="$1"
    spelling=$(scowl_code_for_lang "$lang")
    out_tsv="$2"
    ensure_scowl_db
    prepare_english_caches
    lists_dir="$WORK/lists-$lang"
    mkdir -p "$lists_dir"
    scowl_dir="$CACHE_DIR/scowl"
    echo "Generating SCOWL word lists for $lang (spelling=$spelling, variant=$SCOWL_VARIANT)..." >&2
    for size in $SCOWL_SIZES 95; do
        (cd "$scowl_dir" && python3 ./scowl --db scowl.db word-list "$size" "$spelling" "$SCOWL_VARIANT" 2>/dev/null) >"$lists_dir/wl-$size.txt"
    done
    cp "$CACHE_DIR/other-95.txt" "$lists_dir/other-95.txt"
    python3 -I "$TOOLS/build_wordlist.py" "$lists_dir" "$WORK/ngram-en.tsv" "$WORK/c4-en.tsv" "$WORK/raw-$lang.tsv" \
        "$TOOLS/abbreviations.txt" --web "$WORK/c4-en-context.tsv" --exclusions "$TOOLS/web-exclusions.txt" \
        --slurs "$ROOT/scripts/offensive/slurs.sha256" --offensive "$ROOT/ThirdParty/OffensiveWords/en"
    python3 - "$WORK/raw-$lang.tsv" "$out_tsv" "$LEXICON_MAX_SIZE" "$LEXICON_EXTRA_SIZE" "$LEXICON_EXTRA_MIN_COUNT" <<'PY'
import sys
raw_path, out_path, max_size, extra_size, extra_min = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), float(sys.argv[5])
kept = []
with open(raw_path, encoding="utf-8") as src:
    for line in src:
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 3:
            continue
        word, count, size = parts[0], float(parts[1]), int(parts[2])
        source = parts[3] if len(parts) >= 4 else ""
        if size <= max_size or (size == extra_size and count >= extra_min) or source == "web":
            kept.append(f"{word}\t{int(max(1, round(count)))}\n")
with open(out_path, "w", encoding="utf-8") as dst:
    dst.writelines(kept)
print(f"  filtered {len(kept)} words into {out_path}", file=sys.stderr)
PY
}

for lang in $TARGET_LANGS; do
    lang_out="$OUT_ROOT/$lang"
    mkdir -p "$lang_out"
    pack_id="lang-$(echo "$lang" | tr '[:upper:]' '[:lower:]')"
    pkg_args=""
    if [ "$SKIP_PACKAGE" -eq 0 ]; then
        pkg_args="--package-aar $DIST_DIR/$pack_id.aar"
    fi

    prefix=$(c4_prefix_for_lang "$lang")
    info=$(shard_info_for_prefix "$prefix")
    shard_name=$(echo "$info" | cut -d'|' -f1)
    shard_url=$(echo "$info" | cut -d'|' -f2)
    shard_sha=$(echo "$info" | cut -d'|' -f3)

    corpus_file=""
    if [ -n "$CORPUS_DIR" ]; then
        for candidate in "$CORPUS_DIR/$lang.txt" "$CORPUS_DIR/$lang.txt.gz" "$CORPUS_DIR/$lang.json.gz"; do
            if [ -f "$candidate" ]; then
                corpus_file="$candidate"
                break
            fi
        done
    fi
    if [ -z "$corpus_file" ]; then
        corpus_file=$(fetch_pinned_shard "$shard_name" "$shard_url" "$shard_sha")
    fi

    case "$lang" in
        en-GB|en-CA|en-AU)
            wordlist="$WORK/wordlist-$lang.tsv"
            if [ -n "$CORPUS_DIR" ] && [ -f "$CORPUS_DIR/$lang.tsv" ]; then
                wordlist="$CORPUS_DIR/$lang.tsv"
            else
                build_regional_english_wordlist "$lang" "$wordlist"
            fi
            python3 "$TOOLS/build_multilang_pack.py" \
                --lang "$lang" \
                --wordlist "$wordlist" \
                --max-words 200000 \
                --corpus "$corpus_file" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
        *)
            python3 "$TOOLS/build_multilang_pack.py" \
                --lang "$lang" \
                --corpus "$corpus_file" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
    esac
done
echo "Done. Built packs in $OUT_ROOT"
