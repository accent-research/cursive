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
from array import array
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
    ID_BITS_3,
    MAX_FOURGRAM_ENTRIES,
    MAX_TRIGRAM_ENTRIES,
    PRUNE_EVERY_DOCS,
    write_ba_manifest,
    write_cng3_v4,
    write_cng3_v5,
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


CCON_MAGIC = b"CCON"
CCON_VERSION = 1
CCON_CLASSES = 256
CCON_EXACT_POS = 192
CCON_STEP = 0.08
CCON_COST_CENTER = 3811.0
CCON_COST_SCALE = 1400.0
CCON_ALT_POS_COST_DELTA = 4300


def _select_top_two_pos(rows: list[tuple[int, int, int]]) -> tuple[tuple[int, int], tuple[int, int]]:
    """Selects up to 2 distinct (lid, rid) grammatical classes within cost <= best_cost + delta."""
    rows.sort()
    best_cost = rows[0][0]
    first = (rows[0][1], rows[0][2])
    second: tuple[int, int] | None = None
    for cost, lid, rid in rows[1:]:
        if cost > best_cost + CCON_ALT_POS_COST_DELTA:
            break
        cand = (lid, rid)
        if cand != first:
            second = cand
            break
    return (first, second if second is not None else first)


def load_mozc_dictionaries(
    mozc_dir: Path,
) -> tuple[
    dict[tuple[str, str], int],
    dict[str, int],
    dict[tuple[str, str], tuple[tuple[int, int], tuple[int, int]]],
    tuple[tuple[int, int], tuple[int, int]],
]:
    """Loads Mozc dictionary00..09.txt into (key, surface)->best_prior, surface->best_cost,
    (key, surface)->top-2 (lid, rid) POS slots, and default Katakana noun POS slots."""
    # Keep best (lowest) Mozc cost per (key, surface) so duplicate POS rows don't inflate weights,
    # while retaining up to 2 distinct POS rows within CCON_ALT_POS_COST_DELTA for CCON envelopes.
    best_pair_cost: dict[tuple[str, str], int] = {}
    pair_rows: dict[tuple[str, str], list[tuple[int, int, int]]] = defaultdict(list)
    best_surface_cost: dict[str, int] = {}
    kata_pos_counts: Counter[tuple[int, int]] = Counter()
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
                reading, lid_str, rid_str, cost_str, surface = parts[:5]
                if not READING_RE.match(reading) or not SURFACE_RE.match(surface):
                    continue
                if reading.startswith("ー") or surface.startswith("ー"):
                    continue
                try:
                    lid = int(lid_str)
                    rid = int(rid_str)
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
                pair_rows[pair].append((cost, lid, rid))
                prev_pair = best_pair_cost.get(pair)
                if prev_pair is None or cost < prev_pair:
                    best_pair_cost[pair] = cost
                if KATA_ONLY_RE.match(surface):
                    kata_pos_counts[(lid, rid)] += 1
                prev_surf = best_surface_cost.get(surface)
                if prev_surf is None or cost < prev_surf:
                    best_surface_cost[surface] = cost

    best_pair_pos = {pair: _select_top_two_pos(rows) for pair, rows in pair_rows.items()}
    pair_priors = {pair: cost_to_prior(cost, pair[1]) for pair, cost in best_pair_cost.items()}
    default_kata = kata_pos_counts.most_common(1)[0][0] if kata_pos_counts else (0, 0)
    return pair_priors, best_surface_cost, best_pair_pos, (default_kata, default_kata)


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


def _read_cvlx_v1_key_spellings(lexicon_path: Path) -> list[tuple[str, str]]:
    """Walks CVLX v1 trie nodes in exact index order -> [(key, spelling), ...] for all entries."""
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, _pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version != 1:
        raise SystemExit(f"{lexicon_path}: expected CVLX v1 lexicon (got version={version})")
    nodes_at = 32
    entries_at = nodes_at + 12 * nodes
    pool_at = entries_at + 8 * entries
    result: list[tuple[str, str]] = [("", "")] * entries
    stack: list[tuple[int, str]] = [(0, "")]
    while stack:
        node_id, prefix = stack.pop()
        first_child, first_entry, child_count, _letter, entry_count, _best = struct.unpack_from(
            "<IIBBBB", data, nodes_at + 12 * node_id
        )
        if entry_count:
            for offset in range(entry_count):
                idx = first_entry + offset
                p_off, p_len = struct.unpack_from("<IB", data, entries_at + 8 * idx)
                spelling = data[pool_at + p_off : pool_at + p_off + p_len].decode("utf-8")
                result[idx] = (prefix, spelling)
        for c_off in range(child_count):
            cid = first_child + c_off
            c_letter = data[nodes_at + 12 * cid + 9]
            stack.append((cid, prefix + chr(97 + c_letter)))
    return result


def build_ccon_v1(
    conn_path: Path,
    lexicon_path: Path,
    pair_pos: dict[tuple[str, str], tuple[tuple[int, int], tuple[int, int]]],
    default_kata_pos: tuple[tuple[int, int], tuple[int, int]],
    out_conn_path: Path,
) -> tuple[int, int]:
    """Builds compact CCON v1 quantized 2-slot POS connection matrix (<=256 classes, Int8 deltas)."""
    key_spellings = _read_cvlx_v1_key_spellings(lexicon_path)
    entry_pos: list[tuple[tuple[int, int], tuple[int, int]]] = []
    pos_freq: Counter[int] = Counter()
    for key, spelling in key_spellings:
        slots = pair_pos.get((key, spelling))
        if slots is None:
            slots = default_kata_pos if KATA_ONLY_RE.match(spelling) else ((0, 0), (0, 0))
        entry_pos.append(slots)
        pos_freq[slots[0][0]] += 1
        pos_freq[slots[0][1]] += 1
        if slots[1] != slots[0]:
            pos_freq[slots[1][0]] += 1
            pos_freq[slots[1][1]] += 1

    with conn_path.open("r", encoding="ascii") as handle:
        dim = int(handle.readline().strip())
        costs = array("h")
        for line in handle:
            val = int(line)
            if val < -32768:
                val = -32768
            elif val > 32767:
                val = 32767
            costs.append(val)
    if len(costs) != dim * dim:
        raise SystemExit(f"{conn_path}: expected {dim * dim} costs, got {len(costs)}")

    # Class 0 = BOS/EOS (Mozc POS ID 0); next CCON_EXACT_POS-1 = most frequent active POS IDs.
    active = [pid for pid, _ in pos_freq.most_common() if 0 < pid < dim]
    exact_ids = [0] + active[: CCON_EXACT_POS - 1]
    remaining = active[CCON_EXACT_POS - 1 :]
    probe_ids = exact_ids[:64]

    def profile(pid: int) -> tuple[int, ...]:
        row = pid * dim
        return tuple(costs[row + q] for q in probe_ids) + tuple(costs[q * dim + pid] for q in probe_ids)

    # Greedy medoid selection for remaining tail classes up to CCON_CLASSES.
    tail_budget = min(CCON_CLASSES - len(exact_ids), len(remaining))
    medoids: list[int] = []
    if tail_budget > 0:
        step = max(1, len(remaining) // tail_budget)
        medoids = [remaining[i * step] for i in range(tail_budget)]
    class_rep = exact_ids + medoids
    n_classes = len(class_rep)

    pid_to_class: dict[int, int] = {pid: cls for cls, pid in enumerate(exact_ids)}
    if medoids:
        medoid_profiles = [profile(m) for m in medoids]
        base_cls = len(exact_ids)
        for pid in remaining:
            prof = profile(pid)
            best_c = 0
            best_d = 1 << 60
            for idx, mprof in enumerate(medoid_profiles):
                dist = sum(abs(a - b) for a, b in zip(prof, mprof))
                if dist < best_d:
                    best_d = dist
                    best_c = idx
            pid_to_class[pid] = base_cls + best_c

    # Quantize class-to-class connection costs centered at CCON_COST_CENTER.
    matrix = bytearray(n_classes * n_classes)
    for r_cls, rid in enumerate(class_rep):
        row = rid * dim
        out_row = r_cls * n_classes
        for l_cls, lid in enumerate(class_rep):
            delta = (CCON_COST_CENTER - costs[row + lid]) / CCON_COST_SCALE
            q = max(-127, min(127, int(round(delta / CCON_STEP))))
            matrix[out_row + l_cls] = q & 0xFF

    # 4 bytes per entry: (l0_cls, r0_cls, l1_cls, r1_cls) — already 4-byte aligned.
    pairs = bytearray(len(entry_pos) * 4)
    for i, ((l0, r0), (l1, r1)) in enumerate(entry_pos):
        base = i * 4
        pairs[base] = pid_to_class.get(l0, 0)
        pairs[base + 1] = pid_to_class.get(r0, 0)
        pairs[base + 2] = pid_to_class.get(l1, 0)
        pairs[base + 3] = pid_to_class.get(r1, 0)

    header = struct.pack(
        "<4sIIIIf8x",
        CCON_MAGIC,
        CCON_VERSION,
        len(entry_pos),
        n_classes,
        0,
        CCON_STEP,
    )
    out_conn_path.write_bytes(header + bytes(pairs) + bytes(matrix))
    return n_classes, len(entry_pos)


def count_ja_ngrams(
    corpus_path: Path,
    seg_scores: dict[str, float],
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
            for run in JA_RUN_RE.findall(sentence):
                for tok in segment_run(run, seg_scores):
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
    _self_test_keys()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--mozc-dir", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=65000)
    parser.add_argument("--min-kata-count", type=int, default=15)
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
    pair_priors, best_surface_cost, pair_pos, default_kata_pos = load_mozc_dictionaries(args.mozc_dir)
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

    uni, id_bi, id_tri, id_quad, quad_coc = count_ja_ngrams(
        args.corpus, seg_scores, ids, vocab_size, start_id, unk_id, args.max_docs,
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
    conn_file = args.mozc_dir / "connection_single_column.txt"
    out_conn = args.out_dir / "ja.conn"
    conn_note = ""
    if conn_file.is_file():
        n_classes, n_conn_entries = build_ccon_v1(conn_file, out_lex, pair_pos, default_kata_pos, out_conn)
        conn_note = f" conn={out_conn.stat().st_size // 1024}KB({n_classes}cls/{n_conn_entries}ent)"
    else:
        out_conn.unlink(missing_ok=True)
    write_ba_manifest(out_manifest, "ja", args.out_dir)
    print(
        f"[ja] docs={docs} entries={lex_entries} {counts_summary} "
        f"lex={out_lex.stat().st_size // 1024}KB ngram={out_ngram.stat().st_size // 1024}KB{conn_note}",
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
