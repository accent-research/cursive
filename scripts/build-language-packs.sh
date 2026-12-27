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
ALL_LANGS="en-GB en-CA en-AU es fr-FR fr-CA de pt it nl tr pl sv no da fi cs sk hu ro ca id vi ms ru kk uk bg be sr mk ky mn tg el hy ka sl lt lv et is sq eu gl cy ga mt af sw fil az uz ar he fa ur ko zh-Hans zh-Hant ja hi th"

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

LEXICON_SOURCES="$ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet.swift $ROOT/CursiveKeyboardKit/Lexicon/ScriptAlphabet+Tables.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconFormat.swift $ROOT/CursiveKeyboardKit/Lexicon/LexiconBuilder.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon.swift $ROOT/CursiveKeyboardKit/Lexicon/Lexicon+ReverseIndex.swift $TOOLS/BuildSimpleLexicon.swift"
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
        af) echo "c4-af-00000.json.gz|$C4_MULTI_BASE/c4-af.tfrecord-00000-of-00064.json.gz|a9222d9694768e4e3cc2e9fed8ce0367e380db46aa029374ea52bb7e6108b47c" ;;
        ar) echo "c4-ar-00000.json.gz|$C4_MULTI_BASE/c4-ar.tfrecord-00000-of-01024.json.gz|31fa473d51e076e9282b314308181afcff4da988239a7a4fe64d230c5970c72a" ;;
        az) echo "c4-az-00000.json.gz|$C4_MULTI_BASE/c4-az.tfrecord-00000-of-00256.json.gz|28211973e50df4854ae0a9830b22dd8307b13ebdba0e2831c56a34e97225c660" ;;
        be) echo "c4-be-00000.json.gz|$C4_MULTI_BASE/c4-be.tfrecord-00000-of-00128.json.gz|d42d71f2dbedb152c96f3a8944fb68b4d1ed2ec4a9c21dd609e313e3b9f4a2b5" ;;
        bg) echo "c4-bg-00000.json.gz|$C4_MULTI_BASE/c4-bg.tfrecord-00000-of-01024.json.gz|cfed6eb87f4d52e1d67b452f2debe33507012d72a3d4d6c4e2572a5e39c0ba55" ;;
        cy) echo "c4-cy-00000.json.gz|$C4_MULTI_BASE/c4-cy.tfrecord-00000-of-00256.json.gz|c01b2b8d46343302f9adca32f173f5275bb521831ce1c25fe58914906b6a6a8a" ;;
        el) echo "c4-el-00000.json.gz|$C4_MULTI_BASE/c4-el.tfrecord-00000-of-01024.json.gz|1ca2f0eff1f23b2c4c310c90d1892db4c7daaebef367aee575aecc3f08ee6215" ;;
        et) echo "c4-et-00000.json.gz|$C4_MULTI_BASE/c4-et.tfrecord-00000-of-00256.json.gz|1410032b023767e30dcb89a1f03cda3e44c379e71f20bf4db0f5dd7677bcb2b5" ;;
        eu) echo "c4-eu-00000.json.gz|$C4_MULTI_BASE/c4-eu.tfrecord-00000-of-00064.json.gz|41f94cbbebafe7f86ed470a41050d6f775821734b7f4c6d8ab30dec8edd2b216" ;;
        fa) echo "c4-fa-00000.json.gz|$C4_MULTI_BASE/c4-fa.tfrecord-00000-of-01024.json.gz|8dc00c5ffcd4f18c64a0085b2976b48857912f5ac0a424da9cecf3b7249672ea" ;;
        fil) echo "c4-fil-00000.json.gz|$C4_MULTI_BASE/c4-fil.tfrecord-00000-of-00064.json.gz|e0c8b2453fc2d7ca8a12313ae406a20bae317251761ac433c2b875c8116d5f76" ;;
        ga) echo "c4-ga-00000.json.gz|$C4_MULTI_BASE/c4-ga.tfrecord-00000-of-00016.json.gz|79fa25b6f85e27a3a8770dcd89d5629fd58906b47e666d715e29825c789c7ec4" ;;
        gl) echo "c4-gl-00000.json.gz|$C4_MULTI_BASE/c4-gl.tfrecord-00000-of-00128.json.gz|0b17fbacf41b9cb851cf97f3436a6c9b3bb64111147bd2bd3a416f101f906fa0" ;;
        hi) echo "c4-hi-00000.json.gz|$C4_MULTI_BASE/c4-hi.tfrecord-00000-of-01024.json.gz|1bdccc70e213f16afb9d1665dfbee1fe90aefed55b36044c4d358fbd37b6f658" ;;
        iw) echo "c4-iw-00000.json.gz|$C4_MULTI_BASE/c4-iw.tfrecord-00000-of-01024.json.gz|cdb2def8da7ef270fef8b0a36a468f889c1571758e1dd976c5dc86db39a8ee77" ;;
        hy) echo "c4-hy-00000.json.gz|$C4_MULTI_BASE/c4-hy.tfrecord-00000-of-00128.json.gz|dcf26fe53027bed48c9d29a80374a9ba10e02c920c597d2a93c4100e9c0cd8ea" ;;
        is) echo "c4-is-00000.json.gz|$C4_MULTI_BASE/c4-is.tfrecord-00000-of-00128.json.gz|716ab180d73834cec7ba7e0fb9914114f383dd1b628ac5e0fc780502fb851990" ;;
        ja) echo "c4-ja-00000.json.gz|$C4_MULTI_BASE/c4-ja.tfrecord-00000-of-01024.json.gz|fd25c2760018e5e5f336d132e68150c3e6f393a0b04efd7bd4d27da836580c6b" ;;
        ka) echo "c4-ka-00000.json.gz|$C4_MULTI_BASE/c4-ka.tfrecord-00000-of-00256.json.gz|6088154926f23a7aae3bd732d385a5ab36929933d6a7dab38b72aadca393d030" ;;
        kk) echo "c4-kk-00000.json.gz|$C4_MULTI_BASE/c4-kk.tfrecord-00000-of-00256.json.gz|26c292834eebfe9d9a22a6804a7c79d29b6fdb4b0c48f45cf6f60dad74745e52" ;;
        ko) echo "c4-ko-00000.json.gz|$C4_MULTI_BASE/c4-ko.tfrecord-00000-of-01024.json.gz|47d642be5f06bab43f33a9241551791d9ae8a76f8b93f936c20f6958a9c7de57" ;;
        ky) echo "c4-ky-00000.json.gz|$C4_MULTI_BASE/c4-ky.tfrecord-00000-of-00064.json.gz|63fe62bb4719815fbf077954d972ee8e052aaf0a925d42b9f65a17454aa32cbf" ;;
        lt) echo "c4-lt-00000.json.gz|$C4_MULTI_BASE/c4-lt.tfrecord-00000-of-00512.json.gz|e836e3f9fdf5113da9206fc22f156192815f4f349350f38b350acbcd9fe9a940" ;;
        lv) echo "c4-lv-00000.json.gz|$C4_MULTI_BASE/c4-lv.tfrecord-00000-of-00256.json.gz|952aa1fc29f9bbec62740c9d099c21868b9672ccc8ea8b0b5bcd056a5b136ebb" ;;
        mk) echo "c4-mk-00000.json.gz|$C4_MULTI_BASE/c4-mk.tfrecord-00000-of-00128.json.gz|2082d53b6f1d10dbc52f93bc1429cd9eea66eed6b513a9f704767cce587214ad" ;;
        mn) echo "c4-mn-00000.json.gz|$C4_MULTI_BASE/c4-mn.tfrecord-00000-of-00128.json.gz|0ee5abb6a5c592137a88eec0978669e9bccf96b62c779fbd76046a9ffd1fd596" ;;
        mt) echo "c4-mt-00000.json.gz|$C4_MULTI_BASE/c4-mt.tfrecord-00000-of-00128.json.gz|567c439d515a45da4947eea8c5d4466a6e2203be0ac0b0fcbbb6c5c5c11651cc" ;;
        ru) echo "c4-ru-00000.json.gz|$C4_MULTI_BASE/c4-ru.tfrecord-00000-of-04096.json.gz|37cea4fe38a2420df4bdd0620b707107a489f07d130613d2a86055ff894fbd46" ;;
        sl) echo "c4-sl-00000.json.gz|$C4_MULTI_BASE/c4-sl.tfrecord-00000-of-00256.json.gz|357c5b833393225e129145a979fa83fdf46a1e4600f8d221effe908cf20bcf67" ;;
        sq) echo "c4-sq-00000.json.gz|$C4_MULTI_BASE/c4-sq.tfrecord-00000-of-00128.json.gz|dff00c26368ceea6675374676211eb196e575ec4c3b68a8b2675fb8276f8d4e0" ;;
        sr) echo "c4-sr-00000.json.gz|$C4_MULTI_BASE/c4-sr.tfrecord-00000-of-00256.json.gz|2e3d295505af35856166dd1958b995a6f8a7d025c9dfef611dad13d2bb49f598" ;;
        sw) echo "c4-sw-00000.json.gz|$C4_MULTI_BASE/c4-sw.tfrecord-00000-of-00032.json.gz|523f2ee59144230dc9d37a3255478498635f829a8421fd2a8780a68e8b5b889a" ;;
        tg) echo "c4-tg-00000.json.gz|$C4_MULTI_BASE/c4-tg.tfrecord-00000-of-00064.json.gz|b4009d7eb7c33453a5c4251bba7cb388e09548b249caddd11b2e7400bdc8b686" ;;
        th) echo "c4-th-00000.json.gz|$C4_MULTI_BASE/c4-th.tfrecord-00000-of-01024.json.gz|90b1c5f2a3aded3be019e3fd310b8b0cc2786fc301e18895b28121b1d39a5704" ;;
        uk) echo "c4-uk-00000.json.gz|$C4_MULTI_BASE/c4-uk.tfrecord-00000-of-01024.json.gz|cab5315283806c96c699c67489e0b7574f7d324b40689e5aadc86ec115ab422a" ;;
        ur) echo "c4-ur-00000.json.gz|$C4_MULTI_BASE/c4-ur.tfrecord-00000-of-00128.json.gz|e874d202908e9cce0422d27a8f7e6e4a1bda8e83855e16704eee111160d39309" ;;
        uz) echo "c4-uz-00000.json.gz|$C4_MULTI_BASE/c4-uz.tfrecord-00000-of-00032.json.gz|63454856affaf5ba17e070f6aaeed45c0d403ef22bc753c47cbb5648be4e687f" ;;
        zh) echo "c4-zh-00000.json.gz|$C4_MULTI_BASE/c4-zh.tfrecord-00000-of-01024.json.gz|b58e2bfa1b5319623877a479525affdab7e0e01c26216a7bc2f6c02ec2cca027" ;;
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
        he) echo "iw" ;;
        zh-Hans|zh-Hant) echo "zh" ;;
        tr|pl|sv|no|da|fi|cs|sk|hu|ro|ca|id|vi|ms|ru|kk|uk|bg|be|sr|mk|ky|mn|tg|el|hy|ka|sl|lt|lv|et|is|sq|eu|gl|cy|ga|mt|af|sw|fil|az|uz|ar|fa|ur|ko|ja|hi|th) echo "$1" ;;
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
        --slurs "$ROOT/scripts/offensive/slurs.sha256" --offensive "$ROOT/ThirdParty/OffensiveWords/en" \
        --slang "$TOOLS/slang.txt"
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

fetch_pinned_zh_file() {
    name="$1"
    url="$2"
    expected_sha="$3"
    dest="$CACHE_DIR/zh/$name"
    mkdir -p "$CACHE_DIR/zh"
    if [ -f "$dest" ]; then
        actual=$(sha256_of "$dest")
        if [ "$actual" = "$expected_sha" ]; then
            return 0
        fi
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
}

ensure_zh_sources() {
    OC="https://raw.githubusercontent.com/BYVoid/OpenCC/553a89715de7a5dabcd5706b8987179e7fe82eec"
    fetch_pinned_zh_file "TSCharacters.txt" "$OC/data/dictionary/TSCharacters.txt" "9ff46a7d30e5765375eb13d33f2b03a34d298913caf2b120380679f33ae1642d"
    fetch_pinned_zh_file "TSPhrases.txt" "$OC/data/dictionary/TSPhrases.txt" "1b1e60a3d50492bc088bcd4372152570b5f0ccbe2ded0b66c90b6b8eeb5f849f"
    fetch_pinned_zh_file "STCharacters.txt" "$OC/data/dictionary/STCharacters.txt" "12db6e837e7c68a3055360aa7cb49e80e23e0ea4704fdce78a7ccda3730b4016"
    fetch_pinned_zh_file "STPhrases.txt" "$OC/data/dictionary/STPhrases.txt" "581f03ac1d3059c83629178febe74acfa23c37a8d768ac5f54d8c84828577158"
    fetch_pinned_zh_file "TWPhrases.txt" "$OC/data/dictionary/TWPhrases.txt" "b075a7b59abda2a27e97c0c05d2d1614933eb0eebd4539b6e5770f96832156c9"
    fetch_pinned_zh_file "TWVariants.txt" "$OC/data/dictionary/TWVariants.txt" "245b94eb5842957e735dd44b7e7d4ff469a3643126cc8fa511adda5281e9cb86"
    fetch_pinned_zh_file "TWVariantsPhrases.txt" "$OC/data/dictionary/TWVariantsPhrases.txt" "ce4de3641c92911f8b879fc2c596950e98917583c4d302387c76c6c292521aeb"

    PD="https://raw.githubusercontent.com/mozillazg/pinyin-data/5294a278fbb187bd8fe966b7e83151e0416f22b3"
    fetch_pinned_zh_file "kMandarin_8105.txt" "$PD/kMandarin_8105.txt" "3538219db8ef4809e8de51c82655aedabacbc54f92acbe6a0e6925156f845f76"
    fetch_pinned_zh_file "kMandarin.txt" "$PD/kMandarin.txt" "643c38f4a533ac6f25d16390c3b09df41bac8e8f476da88cd18371fdb299198a"
    fetch_pinned_zh_file "kTGHZ2013.txt" "$PD/kTGHZ2013.txt" "83be5ecdfe0b8fcc1202ae45882a2f983c013db87ba68369d94a4dad775382bb"
    fetch_pinned_zh_file "kHanyuPinyin.txt" "$PD/kHanyuPinyin.txt" "edb91d53e81b158242ecc2ea779c70a4ae9391054300eafe7fa60d18ad237504"
    fetch_pinned_zh_file "pinyin-data-overwrite.txt" "$PD/overwrite.txt" "0315577104e148c60f8069d65a45b28f5bea6e83912efc576f64e043a3840e06"

    PPD="https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/99b9fa87503f6598c94dd7c083c170b71675410b"
    fetch_pinned_zh_file "phrase-pinyin.txt" "$PPD/pinyin.txt" "8dc18f4d07772759d8a96ca3a0882d5aa8b5db012fe654c71ed5e48a6a457aa8"

    JB="https://raw.githubusercontent.com/fxsjy/jieba/67fa2e36e72f69d9134b8a1037b83fbb070b9775"
    fetch_pinned_zh_file "jieba-dict.txt" "$JB/jieba/dict.txt" "7197c3211ddd98962b036cdf40324d1ea2bfaa12bd028e68faa70111a88e12a8"
}

fetch_pinned_ja_file() {
    name="$1"
    url="$2"
    expected_sha="$3"
    dest="$CACHE_DIR/ja/$name"
    mkdir -p "$CACHE_DIR/ja"
    if [ -f "$dest" ]; then
        actual=$(sha256_of "$dest")
        if [ "$actual" = "$expected_sha" ]; then
            return 0
        fi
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
}

ensure_ja_sources() {
    MOZC="https://raw.githubusercontent.com/google/mozc/83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb/src/data/dictionary_oss"
    fetch_pinned_ja_file "dictionary00.txt" "$MOZC/dictionary00.txt" "5b81c3daccdb4cd61606d61f136ed1f553df64ffde3f3ebcb586e389fb298f83"
    fetch_pinned_ja_file "dictionary01.txt" "$MOZC/dictionary01.txt" "1cc98c17fb138adacfa380074519923b3509fa6b153eb2bb71ca0889e090c80a"
    fetch_pinned_ja_file "dictionary02.txt" "$MOZC/dictionary02.txt" "5541d559213a80dfd63c81b1e6976f20d5321342103cdb1e3b8aeb727fb4f99f"
    fetch_pinned_ja_file "dictionary03.txt" "$MOZC/dictionary03.txt" "2f40116c3fc09edea0989f2856f556a34d25f1cc239b56e7243e175c30290a8f"
    fetch_pinned_ja_file "dictionary04.txt" "$MOZC/dictionary04.txt" "1b08889c527afc3dad403f89452d1fc60187fed8131eb1101ffadb0ecb82bc9a"
    fetch_pinned_ja_file "dictionary05.txt" "$MOZC/dictionary05.txt" "614b4b8246173e68d80bfaae897dfb4990eac3ee9c8bb2eedc3c1f2a3d681d00"
    fetch_pinned_ja_file "dictionary06.txt" "$MOZC/dictionary06.txt" "f22dd6184e46e49ec302b42746626af3d4e0ecd269b3b96316e57343af777c34"
    fetch_pinned_ja_file "dictionary07.txt" "$MOZC/dictionary07.txt" "d05ecfb3d4e4ae721637dba56ff63057255ebb8e350b0e2996796df9323a5755"
    fetch_pinned_ja_file "dictionary08.txt" "$MOZC/dictionary08.txt" "b5446c22b68efed2f8b070abd8b127d352a74c21398e59ab40dbf5b4f8ae8906"
    fetch_pinned_ja_file "dictionary09.txt" "$MOZC/dictionary09.txt" "1258bf824c44186917a6501884f336b7c04aad1983e7d7e60573800ef39aa886"
    fetch_pinned_ja_file "connection_single_column.txt" "$MOZC/connection_single_column.txt" "07aa59453223ecbff74739b5219da7bfdc6a3691a6f8a13a56fc2d4d509432c5"
}

fetch_pinned_th_file() {
    name="$1"
    url="$2"
    expected_sha="$3"
    dest="$CACHE_DIR/th/$name"
    mkdir -p "$CACHE_DIR/th"
    if [ -f "$dest" ] && [ "$(sha256_of "$dest")" = "$expected_sha" ]; then
        return 0
    fi
    rm -f "$dest"
    echo "Fetching $url..." >&2
    curl --fail --silent --show-error --location --proto "=https" --tlsv1.2 "$url" -o "$dest.part"
    actual=$(sha256_of "$dest.part")
    if [ "$actual" != "$expected_sha" ]; then
        rm -f "$dest.part"
        echo "error: checksum mismatch for $url (expected $expected_sha, got $actual)" >&2
        exit 1
    fi
    mv "$dest.part" "$dest"
}

ensure_th_sources() {
    fetch_pinned_th_file "thaidict.txt" \
        "https://raw.githubusercontent.com/unicode-org/icu/37111b824325da8a7d0500c7073372d2d65c0334/icu4c/source/data/brkitr/dictionaries/thaidict.txt" \
        "3166abde40c0f44ab91c28f5ce96d7d1472cb7882e1c0bda0a72f8f69dba4274"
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
        th)
            ensure_th_sources
            python3 "$TOOLS/build_thai_pack.py" \
                --corpus "$corpus_file" \
                --thaidict "$CACHE_DIR/th/thaidict.txt" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
        hi)
            python3 "$TOOLS/build_hindi_pack.py" \
                --corpus "$corpus_file" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
        ja)
            ensure_ja_sources
            python3 "$TOOLS/build_japanese_pack.py" \
                --corpus "$corpus_file" \
                --mozc-dir "$CACHE_DIR/ja" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
        zh-Hans|zh-Hant)
            ensure_zh_sources
            python3 "$TOOLS/build_chinese_pack.py" \
                --variant "$lang" \
                --corpus "$corpus_file" \
                --zh-dir "$CACHE_DIR/zh" \
                --syllables-swift "$ROOT/CursiveKeyboardKit/Lexicon/PinyinComposer+Syllables.swift" \
                --max-docs "$MAX_DOCS" \
                --out-dir "$lang_out" \
                --lexicon-compiler "$WORK/build-simple-lexicon" \
                $pkg_args
            ;;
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
