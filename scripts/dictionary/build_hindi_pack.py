#!/usr/bin/env python3
"""Builds the offline Hindi (`hi`) Devanagari phonetic-transliteration language pack.

Pure Python standard library (zero external pip dependencies). Uses only strictly
permissive, commit+SHA-256-pinned data:
  - allenai/c4 `hi` (`multilingual/c4-hi.tfrecord-00000-of-01024.json.gz`, ODC-By 1.0)

Output: hi.tsv (3-col `key\\tword\\tcount`), explicit-key CVLX v1 hi.lexicon,
compact CNG3 v4 hi.ngram, hi-manifest.json, and optional lang-hi.aar.
"""

from __future__ import annotations

import argparse
from collections import Counter
import gzip
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import unicodedata

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from build_multilang_pack import (  # noqa: E402
    ID_BITS,
    ID_BITS_2,
    ID_BITS_3,
    MAX_FOURGRAM_ENTRIES,
    MAX_TRIGRAM_ENTRIES,
    PRUNE_EVERY_DOCS,
    write_ba_manifest,
    write_cng3_v4,
    write_cng3_v5,
)
from hindi_pair_model import build_hindi_pair_model, extract_mined_pairs  # noqa: E402

SENTENCE_SPLIT_RE = re.compile(r"[।॥.!?\n\r;:]+")
DEVANAGARI_TOKEN_RE = re.compile(r"[\u0900-\u097F]+")
STRIP_NONWORD_RE = re.compile(r"[\u0964-\u0970]+")  # dandas, Devanagari digits ०-९, abbreviation sign ॰
KEY_ASCII_RE = re.compile(r"^[a-z]{1,28}$")
MAX_ENTRIES_PER_KEY = 255

# Exact mirror of CursiveKeyboardKit/Lexicon/DevanagariTransliterator.swift.
INDEPENDENT_VOWELS: dict[str, str] = {
    "अ": "a", "आ": "aa", "इ": "i", "ई": "i", "उ": "u", "ऊ": "u",
    "ऋ": "ri", "ए": "e", "ऐ": "ai", "ओ": "o", "औ": "au", "ऑ": "o", "ॲ": "a",
}

CONSONANTS: dict[str, str] = {
    "क": "k", "ख": "kh", "ग": "g", "घ": "gh", "ङ": "ng",
    "च": "ch", "छ": "chh", "ज": "j", "झ": "jh", "ञ": "ny",
    "ट": "t", "ठ": "th", "ड": "d", "ढ": "dh", "ण": "n",
    "त": "t", "थ": "th", "द": "d", "ध": "dh", "न": "n", "ऩ": "n",
    "प": "p", "फ": "ph", "ब": "b", "भ": "bh", "म": "m",
    "य": "y", "र": "r", "ऱ": "r", "ल": "l", "ळ": "l", "व": "v",
    "श": "sh", "ष": "sh", "स": "s", "ह": "h",
    "\u0958": "q", "\u0959": "kh", "\u095a": "g", "\u095b": "z",
    "\u095c": "d", "\u095d": "dh", "\u095e": "f", "\u095f": "y",
}

NUKTA_CONSONANTS: dict[str, str] = {
    "क": "q", "ख": "kh", "ग": "g", "ज": "z", "ड": "d", "ढ": "dh", "फ": "f", "य": "y",
}

MATRAS: dict[str, str] = {
    "\u093e": "a",  # ा
    "\u093f": "i",  # ि
    "\u0940": "i",  # ी
    "\u0941": "u",  # ु
    "\u0942": "u",  # ू
    "\u0943": "ri",  # ृ
    "\u0947": "e",  # े
    "\u0948": "ai",  # ै
    "\u094b": "o",  # ो
    "\u094c": "au",  # ौ
    "\u0949": "o",  # ॉ
    "\u0945": "a",  # ॅ
}

LABIAL_CONSONANTS = frozenset("पफबभम")
HALANT = "\u094d"
NUKTA = "\u093c"
ANUSVARA = "\u0902"
CHANDRABINDU = "\u0901"
VISARGA = "\u0903"


def devanagari_to_key(word: str) -> str:
    """Canonical lowercase ASCII `[a-z]+` phonetic key matching `DevanagariTransliterator.devanagariToKey`."""
    chars = list(word)
    consonant_count = sum(1 for ch in chars if ch in CONSONANTS)
    has_indep_vowel = any(ch in INDEPENDENT_VOWELS for ch in chars)
    seen_consonants = 0
    out: list[str] = []
    idx = 0
    length = len(chars)

    while idx < length:
        ch = chars[idx]
        if ch in INDEPENDENT_VOWELS:
            out.append(INDEPENDENT_VOWELS[ch])
            idx += 1
            continue
        if ch in CONSONANTS:
            seen_consonants += 1
            has_nukta = idx + 1 < length and chars[idx + 1] == NUKTA
            base = (NUKTA_CONSONANTS.get(ch) if has_nukta else None) or CONSONANTS[ch]
            out.append(base)
            idx += 2 if has_nukta else 1
            if idx < length:
                nxt = chars[idx]
                if nxt in MATRAS:
                    out.append(MATRAS[nxt])
                    idx += 1
                    continue
                if nxt == HALANT:
                    idx += 1
                    continue
            is_last = seen_consonants == consonant_count
            if not is_last or (consonant_count == 1 and not has_indep_vowel):
                out.append("a")
            continue
        if ch in (ANUSVARA, CHANDRABINDU):
            next_is_labial = idx + 1 < length and chars[idx + 1] in LABIAL_CONSONANTS
            out.append("m" if next_is_labial else "n")
        elif ch == VISARGA:
            out.append("h")
        elif ch in MATRAS:
            out.append(MATRAS[ch])
        idx += 1
    return "".join(out)


def _self_test_keys() -> None:
    expected = {
        "नमस्ते": "namaste",
        "भारत": "bharat",
        "हिन्दी": "hindi",
        "हिंदी": "hindi",
        "आप": "aap",
        "कृपया": "kripaya",
        "क्योंकि": "kyonki",
        "दिल्ली": "dilli",
        "ज़िंदगी": "zindagi",
        "फ़िल्म": "film",
        "क़दम": "qadam",
        "धन्यवाद": "dhanyavad",
        "प्यार": "pyar",
    }
    for word, want in expected.items():
        got = devanagari_to_key(word)
        if got != want:
            raise AssertionError(f"devanagari_to_key({word!r}) = {got!r}, expected {want!r}")


def iter_c4_texts(path: Path, max_docs: int | None):
    opener = gzip.open if path.suffix == ".gz" else open
    count = 0
    with opener(path, "rt", encoding="utf-8", errors="ignore") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            text = obj.get("text")
            if not isinstance(text, str) or not text:
                continue
            yield unicodedata.normalize("NFC", text)
            count += 1
            if max_docs is not None and count >= max_docs:
                return


def extract_tokens(sentence: str) -> list[str]:
    out: list[str] = []
    for raw in DEVANAGARI_TOKEN_RE.findall(sentence):
        tok = STRIP_NONWORD_RE.sub("", raw)
        if not (1 <= len(tok) <= 32):
            continue
        if not any(ch in CONSONANTS or ch in INDEPENDENT_VOWELS for ch in tok):
            continue
        out.append(tok)
    return out


def count_corpus_unigrams(corpus_path: Path, max_docs: int | None) -> tuple[Counter[str], Counter[tuple[str, str]], int]:
    counts: Counter[str] = Counter()
    mined: Counter[tuple[str, str]] = Counter()
    docs = 0
    for text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        mined.update(extract_mined_pairs([text]))
        for sentence in SENTENCE_SPLIT_RE.split(text):
            for tok in extract_tokens(sentence):
                counts[tok] += 1
    return counts, Counter(dict(mined.most_common(800))), docs


def build_tsv_rows(
    unigrams: Counter[str], min_count: int, max_words: int
) -> list[tuple[str, str, int]]:
    candidates: list[tuple[str, str, int]] = []
    for word, count in unigrams.most_common():
        if count < min_count:
            break
        key = devanagari_to_key(word)
        if not KEY_ASCII_RE.match(key):
            continue
        candidates.append((key, word, count))
    per_key: Counter[str] = Counter()
    rows: list[tuple[str, str, int]] = []
    for item in candidates:
        if per_key[item[0]] >= MAX_ENTRIES_PER_KEY:
            continue
        per_key[item[0]] += 1
        rows.append(item)
        if len(rows) >= max_words:
            break
    return rows


def _read_cvlx_v1_ids(lexicon_path: Path) -> tuple[dict[str, int], int, int]:
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version != 1:
        raise SystemExit(f"{lexicon_path}: expected CVLX v1 lexicon (got version={version})")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        word = data[pool_at + offset : pool_at + offset + length].decode("utf-8")
        ids.setdefault(word, index)
    return ids, entries, pool


def count_hi_ngrams(
    corpus_path: Path,
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
) -> tuple[list[int], Counter[int], Counter[int], Counter[int], tuple[int, int, int, int]]:
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    id_quad: Counter[int] = Counter()
    pruned_q1 = 0
    docs = 0

    for text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        for sentence in SENTENCE_SPLIT_RE.split(text):
            prev3 = -1
            prev2 = -1
            prev = start_id
            for tok in extract_tokens(sentence):
                wid = ids.get(tok, unk_id)
                uni[wid] += 1
                if wid != unk_id and prev != unk_id:
                    id_bi[(prev << ID_BITS) | wid] += 1
                    if prev2 != -1 and prev2 != unk_id:
                        id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                        if prev3 != -1 and prev3 != unk_id:
                            qkey = (prev3 << ID_BITS_3) | (prev2 << ID_BITS_2) | (prev << ID_BITS) | wid
                            id_quad[qkey] += 1
                prev3 = prev2
                prev2 = prev
                prev = wid
        if docs % PRUNE_EVERY_DOCS == 0:
            if len(id_tri) > MAX_TRIGRAM_ENTRIES:
                id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
            if len(id_quad) > MAX_FOURGRAM_ENTRIES:
                kept: dict[int, int] = {}
                for key, count in id_quad.items():
                    if count > 1:
                        kept[key] = count
                    else:
                        pruned_q1 += 1
                id_quad = Counter(kept)
    n1 = pruned_q1
    n2 = n3 = n4 = 0
    for count in id_quad.values():
        if count == 1:
            n1 += 1
        elif count == 2:
            n2 += 1
        elif count == 3:
            n3 += 1
        elif count == 4:
            n4 += 1
    return uni, id_bi, id_tri, id_quad, (n1, n2, n3, n4)


def main() -> None:
    _self_test_keys()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=65000)
    parser.add_argument("--min-count", type=int, default=2)
    parser.add_argument("--cng-version", type=int, choices=(4, 5), default=5)
    parser.add_argument("--min-bigram", type=int, default=3)
    parser.add_argument("--min-trigram", type=int, default=4)
    parser.add_argument("--min-fourgram", type=int, default=4)
    parser.add_argument("--prune", type=float, default=120.0)
    parser.add_argument("--fourgram-prune", type=float)
    parser.add_argument("--bits", type=int)
    parser.add_argument("--max-docs", type=int, default=80000)
    parser.add_argument("--package-aar", type=Path)
    args = parser.parse_args()
    bits = args.bits if args.bits is not None else (6 if args.cng_version == 5 else 4)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    unigrams, mined_pairs, docs = count_corpus_unigrams(args.corpus, args.max_docs)
    print(f"[hi] pass1 docs={docs} unique_tokens={len(unigrams)} mined_pairs={len(mined_pairs)}", flush=True)

    rows = build_tsv_rows(unigrams, args.min_count, args.max_words)
    out_tsv = args.out_dir / "hi.tsv"
    out_lex = args.out_dir / "hi.lexicon"
    out_ngram = args.out_dir / "hi.ngram"
    out_pair = args.out_dir / "hi.pair"
    out_manifest = args.out_dir / "hi-manifest.json"
    out_tsv.write_text(
        "".join(f"{key}\t{word}\t{count}\n" for key, word, count in rows),
        encoding="utf-8",
    )
    print(f"[hi] wrote {len(rows)} explicit-key rows to {out_tsv}", flush=True)

    subprocess.run(
        [str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words), "--script", "latin"],
        check=True,
    )

    ids, lex_entries, lex_pool = _read_cvlx_v1_ids(out_lex)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")

    uni, id_bi, id_tri, id_quad, quad_coc = count_hi_ngrams(
        args.corpus, ids, vocab_size, start_id, unk_id, args.max_docs
    )
    if args.cng_version == 5:
        nb, nc2, nt, nc3, nq = write_cng3_v5(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri, id_quad,
            args.min_bigram, args.min_trigram, args.min_fourgram,
            args.prune, args.fourgram_prune, bits, quad_coc=quad_coc,
        )
        counts_msg = f"bigrams={nb} ctx2={nc2} trigrams={nt} ctx3={nc3} fourgrams={nq}"
    else:
        nb, nc, nt = write_cng3_v4(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri,
            args.min_bigram, args.min_trigram, args.prune, bits,
        )
        counts_msg = f"bigrams={nb} contexts={nc} trigrams={nt}"
    pair_stats = build_hindi_pair_model(out_pair, unigrams, mined_pairs=mined_pairs)
    write_ba_manifest(out_manifest, "hi", args.out_dir)
    print(
        f"[hi] docs={docs} entries={lex_entries} {counts_msg} "
        f"lex={out_lex.stat().st_size // 1024}KB ngram={out_ngram.stat().st_size // 1024}KB "
        f"pair={pair_stats['bytes'] // 1024}KB (g={pair_stats['graphones']} q={pair_stats['fourgrams']})",
        flush=True,
    )

    if args.package_aar:
        args.package_aar.parent.mkdir(parents=True, exist_ok=True)
        args.package_aar.unlink(missing_ok=True)
        subprocess.run(
            ["xcrun", "ba-package", "package", out_manifest.name, "--output-path", str(args.package_aar.resolve())],
            cwd=str(args.out_dir.resolve()),
            check=True,
        )
        print(f"[hi] packaged {args.package_aar} ({args.package_aar.stat().st_size // 1024}KB)", flush=True)


if __name__ == "__main__":
    main()
