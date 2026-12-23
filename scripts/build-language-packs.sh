#!/bin/sh
# Builds Wave-1 downloadable language packs (.lexicon, CNG3 v4 .ngram, and Apple-hosted on-demand
# Managed Background Assets .aar archives via `xcrun ba-package`).
#
# Permissively licensed sources only (no GPL, no CC BY-NC):
#   - Regional English (en-GB, en-CA, en-AU): SCOWL v2 (MIT-like) + cached Google Books Ngram
#     (CC BY 3.0) / C4 (ODC-By 1.0) counts.
#   - European Wave-1 (es, fr-FR, fr-CA, de, pt, it, nl): allenai/c4 multilingual shards (ODC-By 1.0,
#     plus Common Crawl terms of use), or local UTF-8/gzip corpora passed via --corpus-dir.
#
# Developer build step only: Cursive never downloads anything automatically; users opt in from
# Settings -> Languages.
#
# Usage:
#   scripts/build-language-packs.sh [--lang <id>] [--corpus-dir <dir>] [--skip-package]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TOOLS="$ROOT/scripts/dictionary"
OUT_ROOT="$ROOT/ThirdParty/LanguagePacks"
DIST_DIR="$OUT_ROOT/dist"
C4_COMMIT="1588ec454efa1a09f29cd18ddd04fe05fc8653a2"
C4_BASE="https://huggingface.co/datasets/allenai/c4/resolve/$C4_COMMIT/multilingual"
ALL_LANGS="en-GB en-CA en-AU es fr-FR fr-CA de pt it nl"

TARGET_LANGS="$ALL_LANGS"
CORPUS_DIR=""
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
        --skip-package)
            SKIP_PACKAGE=1
            shift
            ;;
        *)
            echo "usage: $0 [--lang <id>] [--corpus-dir <dir>] [--skip-package]" >&2
            exit 2
            ;;
    esac
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cursive-langpacks.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

LEXICON_SOURCES="$ROOT/CursiveKeyboardKit/Lexicon/LexiconFormat.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconBuilder.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon.swift $TOOLS/BuildSimpleLexicon.swift"
mkdir -p "$WORK/swift-cache" "$OUT_ROOT" "$DIST_DIR"
echo "Compiling BuildSimpleLexicon..."
TMPDIR="$WORK/swift-cache" CLANG_MODULE_CACHE_PATH="$WORK/swift-cache" \
    xcrun swiftc -O -parse-as-library -module-cache-path "$WORK/swift-cache" \
    $LEXICON_SOURCES -o "$WORK/build-simple-lexicon"

c4_prefix_for_lang() {
    case "$1" in
        es) echo "es" ;;
        fr-FR|fr-CA) echo "fr" ;;
        de) echo "de" ;;
        pt) echo "pt" ;;
        it) echo "it" ;;
        nl) echo "nl" ;;
        *) echo "" ;;
    esac
}

for lang in $TARGET_LANGS; do
    lang_out="$OUT_ROOT/$lang"
    mkdir -p "$lang_out"
    pack_id="lang-$(echo "$lang" | tr '[:upper:]' '[:lower:]')"
    pkg_args=""
    if [ "$SKIP_PACKAGE" -eq 0 ]; then
        pkg_args="--package-aar $DIST_DIR/$pack_id.aar"
    fi

    case "$lang" in
        en-GB|en-CA|en-AU)
            base_tsv="$ROOT/ThirdParty/Dictionary/en-US.tsv"
            if [ ! -f "$base_tsv" ]; then
                echo "error: $base_tsv missing; run scripts/fetch-dictionary.sh first" >&2
                exit 1
            fi
            # Optional prebuilt regional wordlist override in --corpus-dir/<lang>.tsv
            wordlist="$base_tsv"
            if [ -n "$CORPUS_DIR" ] && [ -f "$CORPUS_DIR/$lang.tsv" ]; then
                wordlist="$CORPUS_DIR/$lang.tsv"
            fi
            python3 "$TOOLS/build_multilang_pack.py" \
                --lang "$lang" \
                --wordlist "$wordlist" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
        *)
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
                prefix=$(c4_prefix_for_lang "$lang")
                corpus_file="$WORK/c4-$prefix-00000.json.gz"
                if [ ! -f "$corpus_file" ]; then
                    url="$C4_BASE/c4-$prefix.tfrecord-00000-of-01024.json.gz"
                    echo "Fetching $url..."
                    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" -o "$corpus_file"
                fi
            fi
            python3 "$TOOLS/build_multilang_pack.py" \
                --lang "$lang" \
                --corpus "$corpus_file" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
    esac
done
echo "Done. Built packs in $OUT_ROOT"
