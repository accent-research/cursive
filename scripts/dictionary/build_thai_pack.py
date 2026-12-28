#!/usr/bin/env python3
"""Builds the offline Thai (`th`) language pack (`CVLX` v2 + `CNG3` v4 + `lang-th.aar`).

Pure Python standard library (zero external pip dependencies). Uses only strictly
permissive, commit+SHA-256-pinned data:
  - allenai/c4 `th` (`multilingual/c4-th.tfrecord-00000-of-01024.json.gz`, ODC-By 1.0)
  - unicode-org/icu `thaidict.txt` (Unicode License v3)

Uses a 2-pass negative-cost DP segmenter: Pass 1 segments web text with ICU's Thai
dictionary to estimate real-world unigram frequencies and promote high-PMI modern
compounds; Pass 2 re-segments with those log-frequencies to build clean Thai unigrams,
bigrams, and trigrams.
"""

from __future__ import annotations

import argparse
from collections import Counter
import gzip
import json
import math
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

SENTENCE_SPLIT_RE = re.compile(r"[.!?\n\r;:()\[\]{}\"“”]+")
THAI_RUN_RE = re.compile(r"[\u0E01-\u0E4E]+")
LEADING_COMBINING_RE = re.compile(r"^[\u0E31\u0E34-\u0E3A\u0E47-\u0E4E]")
# Valid scalars matching CursiveKeyboardKit/Lexicon/ScriptAlphabet.swift `.thai`:
# 62 primary scalars (U+0E01..U+0E2E, vowels) + ignored marks (U+0E2F, U+0E3A, U+0E46..U+0E4E).
VALID_THAI_RE = re.compile(r"^[\u0E01-\u0E3A\u0E40-\u0E4E]+$")

MAX_WORD_LEN = 24
MAX_COMPOUND_LEN = 16
MIN_COMPOUND_COUNT = 50
MIN_COMPOUND_PMI = 5.5
BOUNDARY_PENALTY = 4.5
UNKNOWN_COST = 18.0


def is_valid_thai_word(word: str) -> bool:
    return (
        1 <= len(word) <= MAX_WORD_LEN
        and bool(VALID_THAI_RE.match(word))
        and not LEADING_COMBINING_RE.match(word)
    )


def load_thaidict(path: Path) -> set[str]:
    words: set[str] = set()
    with path.open("r", encoding="utf-8-sig") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            word = unicodedata.normalize("NFC", line)
            if is_valid_thai_word(word):
                words.add(word)
    return words


def iter_c4_texts(corpus_path: Path, max_docs: int | None):
    count = 0
    opener = gzip.open if corpus_path.suffix == ".gz" else open
    with opener(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            if corpus_path.name.endswith(".json.gz") or line.startswith("{"):
                try:
                    obj = json.loads(line)
                    text = obj.get("text", "")
                except json.JSONDecodeError:
                    continue
            else:
                text = line
            if not text:
                continue
            yield unicodedata.normalize("NFC", text)
            count += 1
            if max_docs is not None and count >= max_docs:
                return


def segment_run(
    run: str,
    vocab: set[str],
    costs: dict[str, float] | None = None,
) -> list[str]:
    n = len(run)
    if n == 0:
        return []
    dp = [float("inf")] * (n + 1)
    back = [0] * (n + 1)
    is_unk = [True] * (n + 1)
    dp[0] = 0.0
    is_unk[0] = False

    for i in range(n):
        base = dp[i]
        if base == float("inf"):
            continue
        # Fallback 1-scalar unknown step.
        unk_score = base + UNKNOWN_COST
        if unk_score < dp[i + 1]:
            dp[i + 1] = unk_score
            back[i + 1] = i
            is_unk[i + 1] = True
        max_j = min(n, i + MAX_WORD_LEN)
        for j in range(i + 1, max_j + 1):
            piece = run[i:j]
            if piece not in vocab:
                continue
            word_cost = costs[piece] if costs is not None and piece in costs else (10.0 - min(j - i, 8) * 0.4)
            cand = base + word_cost + BOUNDARY_PENALTY
            if cand < dp[j]:
                dp[j] = cand
                back[j] = i
                is_unk[j] = False

    tokens: list[tuple[str, bool]] = []
    cur = n
    while cur > 0:
        prev = back[cur]
        piece = run[prev:cur]
        unk = is_unk[cur]
        if unk and tokens and tokens[-1][1]:
            tokens[-1] = (piece + tokens[-1][0], True)
        else:
            tokens.append((piece, unk))
        cur = prev
    tokens.reverse()
    return [tok for tok, unk in tokens if not unk and is_valid_thai_word(tok)]


def pass1_count_and_discover(
    corpus_path: Path,
    base_vocab: set[str],
    max_docs: int | None,
) -> tuple[Counter[str], int, int]:
    uni: Counter[str] = Counter()
    bi: Counter[tuple[str, str]] = Counter()
    docs = 0
    total_tokens = 0
    for text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        for sentence in SENTENCE_SPLIT_RE.split(text):
            prev: str | None = None
            for run in THAI_RUN_RE.findall(sentence):
                for tok in segment_run(run, base_vocab):
                    uni[tok] += 1
                    total_tokens += 1
                    if prev is not None and len(prev) + len(tok) <= MAX_COMPOUND_LEN:
                        bi[(prev, tok)] += 1
                    prev = tok
        if docs % PRUNE_EVERY_DOCS == 0 and len(bi) > 400_000:
            bi = Counter({k: v for k, v in bi.items() if v >= 3})

    promoted = 0
    if total_tokens > 0:
        log_total = math.log(total_tokens)
        for (a, b), count in bi.items():
            if count < MIN_COMPOUND_COUNT:
                continue
            merged = a + b
            if merged in base_vocab or not is_valid_thai_word(merged):
                continue
            pmi = math.log(count) + log_total - math.log(uni[a]) - math.log(uni[b])
            if pmi >= MIN_COMPOUND_PMI:
                base_vocab.add(merged)
                uni[merged] = max(uni[merged], count)
                promoted += 1
    return uni, docs, promoted


def build_word_costs(uni: Counter[str]) -> dict[str, float]:
    if not uni:
        return {}
    max_log = math.log(max(uni.values()) + 1.0)
    return {w: max(0.5, (max_log - math.log(c + 1.0)) * 1.4) for w, c in uni.items()}


def _read_cvlx_v2_ids(lexicon_path: Path) -> tuple[dict[str, int], int, int]:
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version not in (1, 2):
        raise SystemExit(f"{lexicon_path}: expected CVLX v1/v2 lexicon (got version={version})")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        word = data[pool_at + offset : pool_at + offset + length].decode("utf-8")
        ids.setdefault(word, index)
    return ids, entries, pool


def pass2_count_ngrams(
    corpus_path: Path,
    vocab: set[str],
    costs: dict[str, float],
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
    collect_fourgrams: bool = False,
) -> tuple[list[int], Counter[int], Counter[int], Counter[int], tuple[int, int, int, int] | None]:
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
            for run in THAI_RUN_RE.findall(sentence):
                for tok in segment_run(run, vocab, costs):
                    wid = ids.get(tok, unk_id)
                    uni[wid] += 1
                    if wid != unk_id and prev != unk_id:
                        id_bi[(prev << ID_BITS) | wid] += 1
                        if prev2 != -1 and prev2 != unk_id:
                            id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                            if collect_fourgrams and prev3 != -1 and prev3 != unk_id:
                                id_quad[(prev3 << ID_BITS_3) | (prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                    prev3 = prev2
                    prev2 = prev
                    prev = wid
        if docs % PRUNE_EVERY_DOCS == 0:
            if len(id_tri) > MAX_TRIGRAM_ENTRIES:
                id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
            if collect_fourgrams and len(id_quad) > MAX_FOURGRAM_ENTRIES:
                kept_quad: dict[int, int] = {}
                for key, count in id_quad.items():
                    if count > 1:
                        kept_quad[key] = count
                    else:
                        pruned_q1 += 1
                id_quad = Counter(kept_quad)
    quad_coc = None
    if collect_fourgrams:
        n1 = pruned_q1
        n2 = n3 = n4 = 0
        for count in id_quad.values():
            if count == 1:
                n1 += 1
            elif count == 2:
                n2 += 1
            elif count == 3:
                n3 += 1
            else:
                n4 += 1
        quad_coc = (n1, n2, n3, n4)
    return uni, id_bi, id_tri, id_quad, quad_coc


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--thaidict", required=True, type=Path)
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
    vocab = load_thaidict(args.thaidict)
    print(f"[th] loaded {len(vocab)} base words from {args.thaidict.name}", flush=True)

    p1_uni, docs, promoted = pass1_count_and_discover(args.corpus, vocab, args.max_docs)
    print(f"[th] pass1 docs={docs} observed={len(p1_uni)} promoted_compounds={promoted}", flush=True)

    # Emit corpus-ranked words first, then pad unseen ICU words with floor count=1 up to max_words.
    ranked = [
        (w, c) for w, c in p1_uni.most_common() if c >= args.min_count and is_valid_thai_word(w)
    ]
    seen = {w for w, _ in ranked}
    if len(ranked) < args.max_words:
        for w in sorted(vocab):
            if w not in seen and is_valid_thai_word(w):
                ranked.append((w, 1))
                if len(ranked) >= args.max_words:
                    break
    ranked = ranked[: args.max_words]

    out_tsv = args.out_dir / "th.tsv"
    out_lex = args.out_dir / "th.lexicon"
    out_ngram = args.out_dir / "th.ngram"
    out_manifest = args.out_dir / "th-manifest.json"
    out_tsv.write_text("".join(f"{w}\t{c}\n" for w, c in ranked), encoding="utf-8")
    print(f"[th] wrote {len(ranked)} rows to {out_tsv}", flush=True)

    subprocess.run(
        [str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words), "--script", "thai"],
        check=True,
    )

    ids, lex_entries, lex_pool = _read_cvlx_v2_ids(out_lex)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")

    costs = build_word_costs(p1_uni)
    uni, id_bi, id_tri, id_quad, quad_coc = pass2_count_ngrams(
        args.corpus, vocab, costs, ids, vocab_size, start_id, unk_id, args.max_docs,
        collect_fourgrams=(args.cng_version == 5),
    )
    if args.cng_version == 5:
        nb, nc2, nt, nc3, nq = write_cng3_v5(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri, id_quad,
            args.min_bigram, args.min_trigram, args.min_fourgram,
            args.prune, args.fourgram_prune, bits, quad_coc=quad_coc,
        )
        counts_summary = f"bigrams={nb} ctx2={nc2} trigrams={nt} ctx3={nc3} fourgrams={nq}"
    else:
        nb, nc, nt = write_cng3_v4(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri,
            args.min_bigram, args.min_trigram, args.prune, bits,
        )
        counts_summary = f"bigrams={nb} contexts={nc} trigrams={nt}"
    write_ba_manifest(out_manifest, "th", args.out_dir)
    print(
        f"[th] docs={docs} entries={lex_entries} {counts_summary} "
        f"lex={out_lex.stat().st_size // 1024}KB ngram={out_ngram.stat().st_size // 1024}KB",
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
        print(f"[th] packaged {args.package_aar} ({args.package_aar.stat().st_size // 1024}KB)", flush=True)


if __name__ == "__main__":
    main()
