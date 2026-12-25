#!/usr/bin/env python3
"""Builds the offline Japanese (`ja`) Kana-Kanji language pack.

Pure Python standard library (zero external pip dependencies). Uses only strictly
permissive, commit+SHA-256-pinned sources:
  - google/mozc OSS dictionary (`dictionary00.txt`–`dictionary09.txt`): BSD 3-Clause +
    IPAdic / NAIST / ICOT / Public Domain Okinawa Dictionary
  - allenai/c4 `ja` (`multilingual/c4-ja.tfrecord-00000-of-01024.json.gz`, ODC-By 1.0):
    modern Japanese web text for unigram/bigram/trigram frequency & context weighting

Output: ja.tsv (3-col `key\\tspelling\\tcount`), explicit-key CVLX v1 ja.lexicon,
compact CNG3 v4 ja.ngram, ja-manifest.json, and optional lang-ja.aar.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import gzip
import json
import math
from pathlib import Path
import re
import struct
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from build_multilang_pack import (  # noqa: E402
    ID_BITS,
    ID_BITS_2,
    MAX_TRIGRAM_ENTRIES,
    PRUNE_EVERY_DOCS,
    write_ba_manifest,
    write_cng3_v4,
)

SENTENCE_SPLIT_RE = re.compile(r"[。！？；…!?;.\n\r]+")
JA_RUN_RE = re.compile(r"[\u3041-\u3096\u30a1-\u30fa\u4e00-\u9fff\u30fc\u3005]+")
READING_RE = re.compile(r"^[\u3041-\u3096\u30fc]+$")
SURFACE_RE = re.compile(r"^[\u3041-\u3096\u30a1-\u30fa\u4e00-\u9fff\u30fc\u3005]{1,12}$")
KATA_ONLY_RE = re.compile(r"^[\u30a1-\u30f6\u30fc]{2,12}$")
KEY_ASCII_RE = re.compile(r"^[a-z]{1,28}$")
VOWELS = frozenset("aeiou")
MAX_SEG_LEN = 8
MAX_ENTRIES_PER_KEY = 255

# Exact mirror of CursiveKeyboardKit/Lexicon/JapaneseRomajiConverter.swift `kanaToHepburn`.
KANA_TO_HEPBURN: dict[str, str] = {
    "きゃ": "kya", "きゅ": "kyu", "きょ": "kyo",
    "ぎゃ": "gya", "ぎゅ": "gyu", "ぎょ": "gyo",
    "しゃ": "sha", "しゅ": "shu", "しぇ": "she", "しょ": "sho",
    "じゃ": "ja", "じゅ": "ju", "じぇ": "je", "じょ": "jo",
    "ちゃ": "cha", "ちゅ": "chu", "ちぇ": "che", "ちょ": "cho",
    "ぢゃ": "dya", "ぢゅ": "dyu", "ぢょ": "dyo",
    "にゃ": "nya", "にゅ": "nyu", "にょ": "nyo",
    "ひゃ": "hya", "ひゅ": "hyu", "ひょ": "hyo",
    "びゃ": "bya", "びゅ": "byu", "びょ": "byo",
    "ぴゃ": "pya", "ぴゅ": "pyu", "ぴょ": "pyo",
    "みゃ": "mya", "みゅ": "myu", "みょ": "myo",
    "りゃ": "rya", "りゅ": "ryu", "りょ": "ryo",
    "ふぁ": "fa", "ふぃ": "fi", "ふぇ": "fe", "ふぉ": "fo",
    "てぃ": "thi", "でぃ": "dhi", "うぃ": "wi", "うぇ": "we",
    "ゔぁ": "va", "ゔぃ": "vi", "ゔぇ": "ve", "ゔぉ": "vo",
    "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
    "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
    "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
    "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
    "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
    "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
    "だ": "da", "ぢ": "di", "づ": "du", "で": "de", "ど": "do",
    "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
    "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
    "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
    "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
    "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
    "や": "ya", "ゆ": "yu", "よ": "yo",
    "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
    "わ": "wa", "を": "wo", "ん": "n", "ゔ": "vu",
    "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o",
    "ゃ": "ya", "ゅ": "yu", "ょ": "yo", "ゎ": "wa",
}


def _next_syllable_key(text: str, idx: int) -> tuple[str, int] | None:
    if idx >= len(text):
        return None
    if idx + 1 < len(text):
        pair = text[idx : idx + 2]
        mapped = KANA_TO_HEPBURN.get(pair)
        if mapped is not None:
            return mapped, 2
    mapped = KANA_TO_HEPBURN.get(text[idx])
    if mapped is not None:
        return mapped, 1
    return None


def hiragana_to_key(hiragana: str) -> str:
    """Canonical ASCII lowercase Hepburn key matching `JapaneseRomajiConverter.hiraganaToKey`."""
    out: list[str] = []
    idx = 0
    length = len(hiragana)
    while idx < length:
        ch = hiragana[idx]
        if ch == "っ":
            nxt = _next_syllable_key(hiragana, idx + 1)
            if nxt is not None and nxt[0]:
                first = nxt[0][0]
                out.append("c" if nxt[0].startswith("ch") else first)
            else:
                out.append("xtu")
            idx += 1
            continue
        if ch == "ー":
            vowel = "a"
            for chunk in reversed(out):
                for c in reversed(chunk):
                    if c in VOWELS:
                        vowel = c
                        break
                else:
                    continue
                break
            out.append(vowel)
            idx += 1
            continue
        token = _next_syllable_key(hiragana, idx)
        if token is not None:
            out.append(token[0])
            idx += token[1]
            continue
        if "a" <= ch <= "z":
            out.append(ch)
        idx += 1
    return "".join(out)


def katakana_to_hiragana(text: str) -> str:
    chars: list[str] = []
    for ch in text:
        code = ord(ch)
        if 0x30A1 <= code <= 0x30F6:
            chars.append(chr(code - 0x60))
        else:
            chars.append(ch)
    return "".join(chars)


def _self_test_keys() -> None:
    expected = {
        "がっこう": "gakkou",
        "こーひー": "koohii",
        "まっちゃ": "maccha",
        "にほんご": "nihongo",
        "ありがとう": "arigatou",
        "とうきょう": "toukyou",
        "こんにちは": "konnichiha",
        "しんぶん": "shinbun",
    }
    for hira, want in expected.items():
        got = hiragana_to_key(hira)
        if got != want:
            raise SystemExit(f"hiragana_to_key self-test failed: {hira!r} -> {got!r} (expected {want!r})")


def iter_c4_texts(corpus_path: Path, max_docs: int | None):
    count = 0
    with gzip.open(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if not line.strip():
                continue
            obj = json.loads(line)
            text = obj.get("text")
            if isinstance(text, str) and text:
                yield text
                count += 1
                if max_docs is not None and count >= max_docs:
                    return


def cost_to_prior(cost: int, surface: str) -> int:
    # Floor Mozc cost=0 fragments (especially single-char Katakana like ホ) so they never outrank
    # common Hiragana/Kanji readings, while keeping smooth monotonic decay across real costs.
    if len(surface) == 1 and "\u30a1" <= surface <= "\u30fa":
        eff_cost = max(cost, 5500)
    elif len(surface) == 1:
        eff_cost = max(cost, 1500)
    else:
        eff_cost = max(cost, 0)
    return max(1, int(round(80000.0 * math.exp(-eff_cost / 1400.0))))


def load_mozc_dictionaries(
    mozc_dir: Path,
) -> tuple[dict[tuple[str, str], int], dict[str, int]]:
    """Loads Mozc dictionary00..09.txt into (key, surface)->best_prior and surface->best_cost."""
    # Keep best (lowest) Mozc cost per (key, surface) so duplicate POS rows don't inflate weights.
    best_pair_cost: dict[tuple[str, str], int] = {}
    best_surface_cost: dict[str, int] = {}
    key_cache: dict[str, str] = {}

    for idx in range(10):
        path = mozc_dir / f"dictionary{idx:02d}.txt"
        if not path.is_file():
            raise SystemExit(f"missing Mozc dictionary file: {path}")
        with path.open("r", encoding="utf-8") as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 5:
                    continue
                reading, _lid, _rid, cost_str, surface = parts[:5]
                if not READING_RE.match(reading) or not SURFACE_RE.match(surface):
                    continue
                if reading.startswith("ー") or surface.startswith("ー"):
                    continue
                try:
                    cost = int(cost_str)
                except ValueError:
                    continue
                key = key_cache.get(reading)
                if key is None:
                    key = hiragana_to_key(reading)
                    key_cache[reading] = key
                if not KEY_ASCII_RE.match(key):
                    continue
                pair = (key, surface)
                prev_pair = best_pair_cost.get(pair)
                if prev_pair is None or cost < prev_pair:
                    best_pair_cost[pair] = cost
                prev_surf = best_surface_cost.get(surface)
                if prev_surf is None or cost < prev_surf:
                    best_surface_cost[surface] = cost

    pair_priors = {pair: cost_to_prior(cost, pair[1]) for pair, cost in best_pair_cost.items()}
    return pair_priors, best_surface_cost


def build_seg_scores(best_surface_cost: dict[str, int]) -> dict[str, float]:
    """Maps Mozc surface -> negative DP segmentation score with per-word boundary penalty."""
    scores: dict[str, float] = {}
    for surface, cost in best_surface_cost.items():
        eff_cost = max(cost, 3500) if len(surface) == 1 else max(cost, 1500)
        scores[surface] = -eff_cost / 1000.0 - 2.5
    return scores


def segment_run(run: str, seg_scores: dict[str, float], unknown_score: float = -14.0) -> list[str]:
    n = len(run)
    if n == 1:
        return [run]
    dp = [-1e9] * (n + 1)
    prev = [0] * (n + 1)
    dp[0] = 0.0
    for end in range(1, n + 1):
        start_min = max(0, end - MAX_SEG_LEN)
        best = -1e9
        best_start = end - 1
        for start in range(start_min, end):
            piece = run[start:end]
            sc = seg_scores.get(piece)
            if sc is None:
                if end - start == 1:
                    sc = unknown_score
                else:
                    continue
            cand = dp[start] + sc
            if cand > best:
                best = cand
                best_start = start
        dp[end] = best
        prev[end] = best_start
    tokens: list[str] = []
    cur = n
    while cur > 0:
        st = prev[cur]
        tokens.append(run[st:cur])
        cur = st
    tokens.reverse()
    return tokens


def count_corpus_unigrams(
    corpus_path: Path, seg_scores: dict[str, float], max_docs: int | None
) -> tuple[Counter[str], int]:
    counts: Counter[str] = Counter()
    docs = 0
    for text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        for sentence in SENTENCE_SPLIT_RE.split(text):
            for run in JA_RUN_RE.findall(sentence):
                for tok in segment_run(run, seg_scores):
                    counts[tok] += 1
    return counts, docs


def build_tsv_rows(
    pair_priors: dict[tuple[str, str], int],
    corpus_counts: Counter[str],
    min_kata_count: int,
    max_words: int,
) -> list[tuple[str, str, int]]:
    # Group Mozc readings by surface so corpus count is apportioned by prior weight.
    surface_pairs: dict[str, list[tuple[str, int]]] = defaultdict(list)
    for (key, surface), prior in pair_priors.items():
        surface_pairs[surface].append((key, prior))

    rows_map: dict[tuple[str, str], int] = {}
    for surface, kp_list in surface_pairs.items():
        total_prior = sum(p for _, p in kp_list)
        corp = corpus_counts.get(surface, 0)
        for key, prior in kp_list:
            apportioned = corp * (prior / total_prior) if (corp > 0 and total_prior > 0) else 0.0
            # Blend c4-ja counts strongly while keeping Mozc priors for core words & homophone order.
            weight = int(max(1, round(apportioned * 4.0 + prior * 0.25)))
            rows_map[(key, surface)] = weight

    # Add frequent pure-Katakana corpus terms (e.g. modern loanwords like スマホ) missing from Mozc.
    for surface, corp in corpus_counts.items():
        if corp < min_kata_count or surface in surface_pairs:
            continue
        if not KATA_ONLY_RE.match(surface):
            continue
        hira = katakana_to_hiragana(surface)
        if not READING_RE.match(hira):
            continue
        key = hiragana_to_key(hira)
        if not KEY_ASCII_RE.match(key):
            continue
        rows_map[(key, surface)] = max(rows_map.get((key, surface), 0), corp * 4)

    rows = [(key, surface, count) for (key, surface), count in rows_map.items()]
    rows.sort(key=lambda item: (-item[2], item[0], item[1]))
    per_key: Counter[str] = Counter()
    capped: list[tuple[str, str, int]] = []
    for item in rows:
        if per_key[item[0]] >= MAX_ENTRIES_PER_KEY:
            continue
        per_key[item[0]] += 1
        capped.append(item)
        if len(capped) >= max_words:
            break
    return capped


def _read_cvlx_v1_ids(lexicon_path: Path) -> tuple[dict[str, int], int, int]:
    """Reads CVLX v1 entry spellings -> first global index (matches Lexicon+ReverseIndex.swift)."""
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


def count_ja_ngrams(
    corpus_path: Path,
    seg_scores: dict[str, float],
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
) -> tuple[list[int], Counter[int], Counter[int]]:
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    docs = 0

    for text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        for sentence in SENTENCE_SPLIT_RE.split(text):
            prev2 = -1
            prev = start_id
            for run in JA_RUN_RE.findall(sentence):
                for tok in segment_run(run, seg_scores):
                    wid = ids.get(tok, unk_id)
                    uni[wid] += 1
                    if wid != unk_id:
                        if prev != unk_id:
                            id_bi[(prev << ID_BITS) | wid] += 1
                            if prev2 != -1 and prev2 != unk_id:
                                id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                    prev2 = prev
                    prev = wid
        if docs % PRUNE_EVERY_DOCS == 0 and len(id_tri) > MAX_TRIGRAM_ENTRIES:
            id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
    return uni, id_bi, id_tri


def main() -> None:
    _self_test_keys()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--mozc-dir", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=65000)
    parser.add_argument("--min-kata-count", type=int, default=15)
    parser.add_argument("--min-bigram", type=int, default=3)
    parser.add_argument("--min-trigram", type=int, default=4)
    parser.add_argument("--prune", type=float, default=120.0)
    parser.add_argument("--bits", type=int, default=4)
    parser.add_argument("--max-docs", type=int, default=80000)
    parser.add_argument("--package-aar", type=Path)
    args = parser.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    pair_priors, best_surface_cost = load_mozc_dictionaries(args.mozc_dir)
    seg_scores = build_seg_scores(best_surface_cost)
    print(
        f"[ja] loaded mozc pairs={len(pair_priors)} surfaces={len(best_surface_cost)}",
        flush=True,
    )

    corpus_counts, docs = count_corpus_unigrams(args.corpus, seg_scores, args.max_docs)
    print(
        f"[ja] pass1 docs={docs} unique_tokens={len(corpus_counts)}",
        flush=True,
    )

    rows = build_tsv_rows(pair_priors, corpus_counts, args.min_kata_count, args.max_words)
    out_tsv = args.out_dir / "ja.tsv"
    out_lex = args.out_dir / "ja.lexicon"
    out_ngram = args.out_dir / "ja.ngram"
    out_manifest = args.out_dir / "ja-manifest.json"
    out_tsv.write_text(
        "".join(f"{key}\t{spelling}\t{count}\n" for key, spelling, count in rows),
        encoding="utf-8",
    )
    print(f"[ja] wrote {len(rows)} explicit-key rows to {out_tsv}", flush=True)

    subprocess.run(
        [str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words), "--script", "latin"],
        check=True,
    )

    ids, lex_entries, lex_pool = _read_cvlx_v1_ids(out_lex)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")

    uni, id_bi, id_tri = count_ja_ngrams(
        args.corpus, seg_scores, ids, vocab_size, start_id, unk_id, args.max_docs
    )
    nb, nc, nt = write_cng3_v4(
        out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri,
        args.min_bigram, args.min_trigram, args.prune, args.bits,
    )
    write_ba_manifest(out_manifest, "ja", args.out_dir)
    print(
        f"[ja] docs={docs} entries={lex_entries} bigrams={nb} contexts={nc} trigrams={nt} "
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
        print(f"[ja] packaged {args.package_aar} ({args.package_aar.stat().st_size // 1024}KB)", flush=True)


if __name__ == "__main__":
    main()
