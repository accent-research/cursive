"""Mobile sloppy-typing evaluation on Vertanen & Kristensson (IUI 2023) and C4 shard 00063 (2026-11-29).

    uv run python -m cursive_train.noisy_typing_eval runs/lm-256x4/<time>/best.pt [--split dev|test]
        [--data-dir PATH]

Evaluates Cursive's noisy-channel autocorrect (with the shipped 0.7-blended 256x4 int8 + n-gram
context model) on real human touchscreen phone typing from:
  - Vertanen, K. & Kristensson, P. O., "A Dataset of Noisy Typing on QWERTY Keyboards",
    ACM IUI 2023 (https://osf.io/5xwng, evaluation only: never trained on or shipped):
      1. `dev_word` / `test_word` (all visible-keyboard phone tap studies, excluding `swipe` and
         `blindfolded`): per-word accuracy, Word Error Rate (WER), clean-tap preservation, and
         per-condition breakdown (`normal`, `small`, `tiny`, `nofeed`, `feed`, `space`, `nospace`,
         `sighted`, `pilot`, `potential`).
      2. Space-delimited sentence sets (`dev` / `test` for `eyesfree_exp1:sighted`, `vt_exp2:space`,
         `vt_pilot1`, `vt_pilot2`): sequential sentence WER and Character Error Rate (CER), both
         as-typed and with one-word-later retroactive correction.
  - `data/eval/autocorrect/c4-00063.tsv` (`typo_eval.py`, even pairs = `dev`, odd pairs = `test`):
    synthetic single-typo recall and clean-word false-positive rate across Cautious, Balanced, Eager.

Modes compared:
  - `baseline`: Cursive before sloppy-autocorrect enhancement (discrete string channel, up to 1 edit
    or 2 standard QWERTY slips, `slipAfterEdit` only on 6+ chars when no 1-edit/2-slip word exists).
  - `sloppy_discrete`: string-only callers (`tapPoints == nil`): adds physical bottom-row diagonal
    slips, guarded trie-guided multi-slip / edit+slip / swap+slip fallback, and space-bar + 1-slip
    splits into top words.
  - `sloppy_motor_orth`: live keyboard typing with continuous pitch-normalized `(x, y)` tap points:
    two-channel `max(C_orth, C_motor)` noisy channel (preserving exact-key-center and cognitive
    spelling behavior while lifting boundary/multi-slip taps), spatially-guided trie candidate
    search, and spatially-gated boundary real-word disambiguation.
"""
from __future__ import annotations

import argparse
import json
import math
import struct
import time
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import beamsearch as bs
from . import lm_data as ld
from . import lm_eval as le
from .paths import DATA_DIR, TRAINING_DIR

REPO = TRAINING_DIR.parent
LEXICON_PATH = REPO / "CursiveKeyboard" / "Lexicon" / "en-US.lexicon"
NGRAM_PATH = REPO / "CursiveKeyboard" / "Lexicon" / "en-US.ngram"
VOCAB_PATH = REPO / "CursiveKeyboard" / "SwipeModels" / "CursiveContext-vocab.txt"
SPACE_NEIGHBOURS = set("xcvbnm")
SPACE_SENTENCE_EXPERIMENTS = {"eyesfree_exp1", "vt_exp2", "vt_pilot1", "vt_pilot2"}


@dataclass
class SloppyConfig:
    name: str
    diag_neighbours: bool = True
    trie_sloppy: bool = True
    sloppy_splits: bool = True
    use_spatial: bool = True
    sigma_x: float = 0.40
    sigma_y: float = 0.34
    mu_y: float = 0.14
    motor_prior: float = -2.0
    motor_diff_cost: float = 0.35
    motor_swap_pen: float = 3.2
    motor_del_pen: float = 4.3
    motor_ins_pen: float = 4.3
    motor_brush_pen: float = 2.8
    real_word_gate: float = -1.35
    real_word_extra: float = 2.4


class FastLexicon:
    """In-memory reader for `CVLX` v1 lexicons including `bestFrequency(below:)`."""

    def __init__(self, path: Path):
        data = path.read_bytes()
        magic, version, nodes, n_entries, _ = struct.unpack_from("<5I", data, 0)
        assert magic == 0x584C5643 and version == 1, f"{path}: not CVLX v1"
        node = np.frombuffer(data, dtype=np.uint8, count=12 * nodes, offset=32).reshape(nodes, 12)
        first_child = node[:, 0:4].copy().view("<u4").ravel().tolist()
        first_entry = node[:, 4:8].copy().view("<u4").ravel().tolist()
        child_count = node[:, 8].tolist()
        self.letters = node[:, 9].tolist()
        entry_count = node[:, 10].tolist()
        self.best_freq = node[:, 11].tolist()
        entries_at = 32 + 12 * nodes
        pool_at = entries_at + 8 * n_entries
        raw = np.frombuffer(data, dtype=np.uint8, count=8 * n_entries, offset=entries_at).reshape(n_entries, 8)
        offsets = raw[:, 0:4].copy().view("<u4").ravel().tolist()
        lengths, freqs = raw[:, 4].tolist(), raw[:, 5].tolist()
        spellings = [data[pool_at + o : pool_at + o + n].decode() for o, n in zip(offsets, lengths)]
        self.children = [list(range(first_child[i], first_child[i] + child_count[i])) for i in range(nodes)]
        self.child_arr = [[-1] * 26 for _ in range(nodes)]
        for u in range(nodes):
            row = self.child_arr[u]
            for v in self.children[u]:
                row[self.letters[v]] = v
        self.entries = [
            [(spellings[j], freqs[j]) for j in range(first_entry[i], first_entry[i] + entry_count[i])]
            for i in range(nodes)
        ]
        self.key_cache: dict[str, list[tuple[str, int]]] = {}

    def node_for_key(self, key_bytes: list[int] | tuple[int, ...]) -> int:
        node = 0
        ca = self.child_arr
        for b in key_bytes:
            node = ca[node][b]
            if node < 0:
                return -1
        return node

    def lookup(self, word: str) -> list[tuple[str, int]]:
        k = bs.key(word)
        if not k:
            return []
        res = self.key_cache.get(k)
        if res is None:
            node = self.node_for_key([ord(c) - 97 for c in k])
            res = self.entries[node] if node >= 0 else []
            self.key_cache[k] = res
        return res


class ContextBlend:
    def __init__(self, ng: bs.NGram, neural: le.Scorer | None, weight: float = 0.7):
        self.ng = ng
        self.neural = neural
        self.weight = weight

    def scores(self, words: list[str], context: list[str]) -> list[float]:
        first, second = self.ng.context(context)
        ng_vals = [self.ng.score(w, first, second) for w in words]
        if self.neural is None or self.weight <= 0.0:
            return ng_vals
        dist = self.neural.distribution(context)
        w = self.weight
        out = []
        for word, base in zip(words, ng_vals):
            idx = self.neural.word_id(word)
            out.append(base if idx is None else (1.0 - w) * base + w * max(float(dist[idx]), -14.0))
        return out

    def pair_score(self, first_w: str, second_w: str, context: list[str]) -> float:
        return self.scores([second_w], context + [first_w])[0]


def standard_qwerty_neighbours() -> list[list[int]]:
    rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    table = [[] for _ in range(26)]
    for r, row in enumerate(rows):
        for i, ch in enumerate(row):
            here = ord(ch) - 97
            near: list[int] = []
            for rr, ii in ((r, i - 1), (r, i + 1), (r - 1, i), (r - 1, i + 1), (r + 1, i - 1), (r + 1, i)):
                if 0 <= rr < len(rows) and 0 <= ii < len(rows[rr]):
                    near.append(ord(rows[rr][ii]) - 97)
            table[here] = near
    return table


def physical_qwerty_centres() -> list[tuple[float, float]]:
    rows = [("qwertyuiop", 0.0, 0.0), ("asdfghjkl", 0.5, 1.0), ("zxcvbnm", 1.5, 2.0)]
    out = [(0.0, 0.0)] * 26
    for row, x0, y0 in rows:
        for i, ch in enumerate(row):
            out[ord(ch) - 97] = (x0 + i, y0)
    return out


def diagonal_phone_neighbours(std_nbrs: list[list[int]], centres: list[tuple[float, float]]) -> list[list[int]]:
    out = [[] for _ in range(26)]
    for a in range(26):
        ax, ay = centres[a]
        for b in range(26):
            if a != b and b not in std_nbrs[a]:
                bx, by = centres[b]
                if abs(ay - by) <= 1.01 and abs(ax - bx) <= 1.01:
                    out[a].append(b)
    return out


def is_acronym(spelling: str, typed_lower: str) -> bool:
    return len(spelling) > 1 and spelling == spelling.upper() and spelling != typed_lower


def is_known(lower: str, lex: FastLexicon) -> bool:
    return any(sp.lower() == lower and not is_acronym(sp, lower) for sp, _ in lex.lookup(lower))


def is_acronym_only(lower: str, lex: FastLexicon) -> bool:
    ents = [sp for sp, _ in lex.lookup(lower) if sp.lower() == lower]
    return bool(ents) and all(is_acronym(sp, lower) for sp in ents)


def is_capitalized(word: str) -> bool:
    return len(word) > 1 and word[0].isupper() and word[1:] == word[1:].lower()


def is_proper_noun(spelling: str, lex: FastLexicon) -> bool:
    if not is_capitalized(spelling):
        return False
    lower = spelling.lower()
    return not any(sp == lower for sp, _ in lex.lookup(lower))


def is_correctable_casing(typed: str, at_start: bool) -> bool:
    if typed == typed.lower():
        return True
    if is_capitalized(typed):
        return at_start
    if typed == typed.upper():
        return sum(1 for c in typed if c.isalpha()) >= 5
    return True


def cased_like(typed: str, word: str) -> str:
    if typed == typed.lower():
        return word
    if is_capitalized(typed) and word and word[0].isalpha():
        return word[0].upper() + word[1:]
    m, n = len(typed), len(word)
    ls, lt = typed.lower(), word.lower()
    cost = [[0] * (n + 1) for _ in range(m + 1)]
    for i in range(m + 1):
        cost[i][0] = i
    for j in range(n + 1):
        cost[0][j] = j
    for i in range(1, m + 1):
        for j in range(1, n + 1):
            sub = cost[i - 1][j - 1] + (0 if ls[i - 1] == lt[j - 1] else 1)
            cost[i][j] = min(sub, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
    frm: list[int | None] = [None] * n
    i, j = m, n
    while i > 0 and j > 0:
        same = ls[i - 1] == lt[j - 1]
        if cost[i][j] == cost[i - 1][j - 1] + (0 if same else 1):
            frm[j - 1] = i - 1
            i -= 1
            j -= 1
        elif cost[i][j] == cost[i][j - 1] + 1:
            j -= 1
        else:
            i -= 1
    last_upper: bool | None = None
    out = []
    for idx, ch in enumerate(word):
        if frm[idx] is not None:
            tu = typed[frm[idx]].isupper()
            last_upper = tu
        elif last_upper is not None:
            tu = last_upper
        else:
            tu = next((typed[f].isupper() for f in frm[idx:] if f is not None), False)
        out.append(ch.upper() if (tu and ch.isalpha()) else ch)
    return "".join(out)


def tier1_candidates(
    key_bytes: list[int], lex: FastLexicon, std_nbrs: list[list[int]], normalised: str
) -> dict[str, tuple[int, int]]:
    n = len(key_bytes)
    if n > 14:
        return {}
    is_short = n <= 2
    cands: list[tuple[tuple[int, ...], int]] = [(tuple(key_bytes), 0)]
    if is_short:
        for i in range(n):
            for l in std_nbrs[key_bytes[i]]:
                arr = list(key_bytes)
                arr[i] = l
                cands.append((tuple(arr), 25))
            if i + 1 < n and key_bytes[i] != key_bytes[i + 1]:
                arr = list(key_bytes)
                arr[i], arr[i + 1] = arr[i + 1], arr[i]
                cands.append((tuple(arr), 25))
    else:
        for i in range(n + 1):
            if i < n:
                if n > 1:
                    cands.append((tuple(key_bytes[:i] + key_bytes[i + 1 :]), 50))
                orig = key_bytes[i]
                nb_set = set(std_nbrs[orig])
                for l in range(26):
                    if l != orig:
                        arr = list(key_bytes)
                        arr[i] = l
                        cands.append((tuple(arr), 25 if l in nb_set else 50))
            if i + 1 < n and key_bytes[i] != key_bytes[i + 1]:
                arr = list(key_bytes)
                arr[i], arr[i + 1] = arr[i + 1], arr[i]
                cands.append((tuple(arr), 25))
            for l in range(26):
                cands.append((tuple(key_bytes[:i] + [l] + key_bytes[i:]), 50))
        for first in range(n):
            for fl in std_nbrs[key_bytes[first]]:
                for second in range(first + 1, n):
                    for sl in std_nbrs[key_bytes[second]]:
                        arr = list(key_bytes)
                        arr[first] = fl
                        arr[second] = sl
                        cands.append((tuple(arr), 70))

    found: dict[str, tuple[int, int]] = {}
    for cand, pen in cands:
        node = lex.node_for_key(cand)
        if node >= 0:
            for sp, freq in lex.entries[node]:
                old = found.get(sp)
                found[sp] = (freq, pen) if old is None else (max(old[0], freq), min(old[1], pen))

    if not is_short and n >= 6 and not any(v[1] > 0 and k.lower() != normalised for k, v in found.items()):
        edited: set[tuple[int, ...]] = set()
        for i in range(n + 1):
            if i < n:
                edited.add(tuple(key_bytes[:i] + key_bytes[i + 1 :]))
            for l in range(26):
                edited.add(tuple(key_bytes[:i] + [l] + key_bytes[i:]))
        for base in edited:
            bl = list(base)
            for i, b in enumerate(bl):
                for l in std_nbrs[b]:
                    node = lex.node_for_key(bl[:i] + [l] + bl[i + 1 :])
                    if node >= 0:
                        for sp, freq in lex.entries[node]:
                            old = found.get(sp)
                            found[sp] = (freq, 75) if old is None else (max(old[0], freq), min(old[1], 75))
    return found


def discrete_sloppy_trie(
    key_bytes: list[int],
    lex: FastLexicon,
    std_nbrs: list[list[int]],
    diag_nbrs: list[list[int]],
) -> dict[str, tuple[int, int]]:
    """Bounded trie-guided fallback for 4..14-letter unknown words with no Tier-1 match."""
    n = len(key_bytes)
    if n < 4 or n > 14:
        return {}
    max_pen = 105 if n <= 5 else (135 if n <= 7 else 195)
    child_arr, children, best_freq, entries = lex.child_arr, lex.children, lex.best_freq, lex.entries

    def min_freq(pen: int) -> int:
        return 1 if pen <= 75 else (85 if pen <= 110 else (105 if pen <= 140 else 120))

    best_state: dict[tuple[int, int, int], int] = {}
    found_nodes: dict[int, int] = {}

    def dfs(node: int, idx: int, pen: int, slips: int, edits: int):
        if pen > max_pen or best_freq[node] < min_freq(pen):
            return
        st = (node, idx, edits)
        prev = best_state.get(st)
        if prev is not None and prev <= pen:
            return
        best_state[st] = pen

        if idx == n:
            if entries[node]:
                old = found_nodes.get(node)
                if old is None or pen < old:
                    found_nodes[node] = pen
            if edits == 0 and slips <= 1 and pen + 50 <= max_pen:
                for ch_node in children[node]:
                    dfs(ch_node, idx, pen + 50, slips, 1)
            return

        cur = key_bytes[idx]
        row = child_arr[node]
        c_ex = row[cur]
        if c_ex >= 0:
            dfs(c_ex, idx + 1, pen, slips, edits)

        if edits == 0 or slips == 0:
            step = 25 if (slips == 0 and edits == 0) else (45 if (slips == 1 and edits == 0) else (25 if edits == 1 else 30))
            if pen + step <= max_pen:
                for nb in std_nbrs[cur]:
                    cn = row[nb]
                    if cn >= 0:
                        dfs(cn, idx + 1, pen + step, slips + 1, edits)
            d_step = step + 10
            if edits == 0 and diag_nbrs[cur] and pen + d_step <= max_pen:
                for nb in diag_nbrs[cur]:
                    cn = row[nb]
                    if cn >= 0:
                        dfs(cn, idx + 1, pen + d_step, slips + 1, edits)

        if idx + 1 < n and key_bytes[idx] != key_bytes[idx + 1] and edits == 0:
            nxt = key_bytes[idx + 1]
            c1 = row[nxt]
            if c1 >= 0:
                c2 = child_arr[c1][cur]
                if c2 >= 0:
                    spen = pen + (25 if slips == 0 else 35)
                    if spen <= max_pen:
                        dfs(c2, idx + 2, spen, slips + 1, 0)
                if slips <= 1 and pen + 70 <= max_pen:
                    for nb_c in std_nbrs[cur]:
                        c2s = child_arr[c1][nb_c]
                        if c2s >= 0:
                            dfs(c2s, idx + 2, pen + 70, slips + 2, 0)
            if slips <= 1 and pen + 70 <= max_pen:
                for nb_n in std_nbrs[nxt]:
                    c1s = row[nb_n]
                    if c1s >= 0:
                        c2 = child_arr[c1s][cur]
                        if c2 >= 0:
                            dfs(c2, idx + 2, pen + 70, slips + 2, 0)

        if edits == 0 and slips <= 1 and pen + 50 <= max_pen:
            dfs(node, idx + 1, pen + 50, slips, 1)
            for ch_node in children[node]:
                dfs(ch_node, idx, pen + 50, slips, 1)

    dfs(0, 0, 0, 0, 0)
    out: dict[str, tuple[int, int]] = {}
    for node, pen in found_nodes.items():
        mf = min_freq(pen)
        for sp, freq in entries[node]:
            if freq >= mf and sp == sp.lower():
                old = out.get(sp)
                out[sp] = (freq, pen) if old is None else (max(old[0], freq), min(old[1], pen))
    return out


def spatial_plausible_candidates(
    tap_uv: list[tuple[float, float]],
    typed_key: list[int],
    centres: list[tuple[float, float]],
    lex: FastLexicon,
    cfg: SloppyConfig,
) -> dict[str, tuple[int, int]]:
    """Spatially-guided trie search branching only on off-centre taps."""
    n = len(tap_uv)
    if n < 2 or n > 14:
        return {}
    inv_2sx2 = 0.5 / (cfg.sigma_x * cfg.sigma_x)
    inv_2sy2 = 0.5 / (cfg.sigma_y * cfg.sigma_y)
    mu_y = cfg.mu_y

    per_tap: list[list[tuple[float, int]]] = []
    any_off_centre = False
    for idx, (u, v) in enumerate(tap_uv):
        tk = typed_key[idx]
        t_ll = -((u - centres[tk][0]) ** 2 * inv_2sx2 + (v - centres[tk][1] - mu_y) ** 2 * inv_2sy2)
        if t_ll < -(mu_y * mu_y * inv_2sy2) - 0.20:
            any_off_centre = True
        opts = [(0.0, tk)]
        for c in range(26):
            if c == tk:
                continue
            ll = -((u - centres[c][0]) ** 2 * inv_2sx2 + (v - centres[c][1] - mu_y) ** 2 * inv_2sy2)
            rel_cost = max(0.0, t_ll - ll)
            if rel_cost <= 2.35 or ll >= -2.8:
                opts.append((rel_cost + 0.25, c))
        opts.sort()
        per_tap.append(opts[:5])

    if not any_off_centre:
        return {}

    if n == 2:
        out2: dict[str, tuple[int, int]] = {}
        for _, c0 in per_tap[0]:
            n1 = lex.child_arr[0][c0]
            if n1 < 0:
                continue
            for _, c1 in per_tap[1]:
                n2 = lex.child_arr[n1][c1]
                if n2 >= 0:
                    for sp, freq in lex.entries[n2]:
                        if freq >= 200:
                            out2[sp] = (freq, 70)
        return out2

    max_cost = 2.8 + 0.95 * n
    child_arr, children, best_freq, entries = lex.child_arr, lex.children, lex.best_freq, lex.entries
    best_state: dict[tuple[int, int, int], float] = {}
    found_nodes: dict[int, float] = {}

    def dfs(node: int, idx: int, cost: float, edits: int):
        if cost > max_cost or (cost > 4.5 and best_freq[node] < 80):
            return
        st = (node, idx, edits)
        prev = best_state.get(st)
        if prev is not None and prev <= cost:
            return
        best_state[st] = cost

        if idx == n:
            if entries[node]:
                old = found_nodes.get(node)
                if old is None or cost < old:
                    found_nodes[node] = cost
            if edits == 0 and cost + 2.8 <= max_cost:
                for ch_node in children[node]:
                    dfs(ch_node, idx, cost + 2.8, 1)
            return

        row = child_arr[node]
        for sc, c in per_tap[idx]:
            cn = row[c]
            if cn >= 0:
                dfs(cn, idx + 1, cost + sc, edits)

        if idx + 1 < n and edits == 0:
            for s1, c1_l in per_tap[idx + 1][:3]:
                n1 = row[c1_l]
                if n1 >= 0:
                    for s2, c2_l in per_tap[idx][:3]:
                        if c1_l != c2_l:
                            n2 = child_arr[n1][c2_l]
                            if n2 >= 0:
                                dfs(n2, idx + 2, cost + s1 + s2 + 1.5, 1)

        if edits == 0 and cost + 2.6 <= max_cost:
            dfs(node, idx + 1, cost + 2.6, 1)
            for ch_node in children[node]:
                dfs(ch_node, idx, cost + 2.8, 1)

    dfs(0, 0, 0.0, 0)
    out: dict[str, tuple[int, int]] = {}
    for node, cost in found_nodes.items():
        mf = 80 if cost > 4.5 else 1
        for sp, freq in entries[node]:
            if freq >= mf:
                out[sp] = (freq, 120)
    return out


def motor_channel_score(
    cand_key: list[int],
    typed_key: list[int],
    tap_uv: list[tuple[float, float]],
    centres: list[tuple[float, float]],
    cfg: SloppyConfig,
) -> tuple[float, float]:
    inv_2sx2 = 0.5 / (cfg.sigma_x * cfg.sigma_x)
    inv_2sy2 = 0.5 / (cfg.sigma_y * cfg.sigma_y)
    mu_y = cfg.mu_y

    def tap_ll(idx: int, letter: int) -> float:
        u, v = tap_uv[idx]
        cx, cy = centres[letter]
        dx = u - cx
        dy = v - cy - mu_y
        val = -(dx * dx * inv_2sx2 + dy * dy * inv_2sy2)
        return val if val > -7.5 else -7.5

    typed_lls = [tap_ll(i, typed_key[i]) for i in range(len(typed_key))]
    typed_ll = sum(typed_lls)
    m, n = len(tap_uv), len(cand_key)
    INF = -1e9

    if m == n:
        best_tot = [INF] * (m + 1)
        best_raw = [INF] * (m + 1)
        best_diffs = [0] * (m + 1)
        best_tot[0] = 0.0
        best_raw[0] = 0.0
        for i in range(m):
            if best_tot[i] <= INF / 2:
                continue
            ll1 = tap_ll(i, cand_key[i])
            is_diff = 0 if cand_key[i] == typed_key[i] else 1
            tot1 = best_tot[i] + ll1 - cfg.motor_diff_cost * is_diff
            if tot1 > best_tot[i + 1]:
                best_tot[i + 1] = tot1
                best_raw[i + 1] = best_raw[i] + ll1
                best_diffs[i + 1] = best_diffs[i] + is_diff
            if i + 1 < m and cand_key[i] != cand_key[i + 1]:
                ll_sw = tap_ll(i, cand_key[i + 1]) + tap_ll(i + 1, cand_key[i])
                tot2 = best_tot[i] + ll_sw - cfg.motor_swap_pen
                if tot2 > best_tot[i + 2]:
                    best_tot[i + 2] = tot2
                    best_raw[i + 2] = best_raw[i] + ll_sw - cfg.motor_swap_pen
                    best_diffs[i + 2] = best_diffs[i] + 1
        ch = cfg.motor_prior + (best_tot[m] - typed_ll)
        raw_delta_per_diff = (best_raw[m] - typed_ll) / max(best_diffs[m], 1)
        return ch, raw_delta_per_diff

    dp = [[INF] * (n + 1) for _ in range(m + 1)]
    dp[0][0] = 0.0
    for i in range(m + 1):
        for j in range(max(0, i - 2), min(n, i + 2) + 1):
            cur = dp[i][j]
            if cur <= INF / 2:
                continue
            if i < m and j < n:
                is_diff = 0 if cand_key[j] == typed_key[i] else 1
                v = cur + tap_ll(i, cand_key[j]) - cfg.motor_diff_cost * is_diff
                if v > dp[i + 1][j + 1]:
                    dp[i + 1][j + 1] = v
            if i < m:
                is_off_centre = typed_lls[i] < (-(mu_y * mu_y * inv_2sy2) - 0.30)
                near_adj = (
                    (j > 0 and typed_key[i] != cand_key[j - 1] and tap_ll(i, cand_key[j - 1]) > -2.2)
                    or (j < n and typed_key[i] != cand_key[j] and tap_ll(i, cand_key[j]) > -2.2)
                )
                ipen = cfg.motor_brush_pen if (is_off_centre and near_adj) else cfg.motor_ins_pen
                v = cur + typed_lls[i] - ipen
                if v > dp[i + 1][j]:
                    dp[i + 1][j] = v
            if j < n:
                v = cur - cfg.motor_del_pen
                if v > dp[i][j + 1]:
                    dp[i][j + 1] = v
    ch = cfg.motor_prior + (dp[m][n] - typed_ll)
    return ch, -3.0


def split_candidates(
    lower: str,
    lex: FastLexicon,
    std_nbrs: list[list[int]],
    allow_one_slip: bool,
) -> list[tuple[str, str, float, float, float]]:
    def s_freq(w: str, min_2: float = 200.0) -> float | None:
        if len(w) == 1 and w not in ("a", "i"):
            return None
        fs = [float(f) for sp, f in lex.lookup(w) if sp.lower() == w and not is_acronym(sp, w)]
        if not fs:
            return None
        best_f = max(fs)
        return None if (len(w) == 2 and best_f < min_2) else best_f

    seen: dict[tuple[str, str], tuple[float, float, float]] = {}

    def add(lw: str, rw: str, lf: float, rf: float, ch: float):
        prev = seen.get((lw, rw))
        if prev is None or ch > prev[2]:
            seen[(lw, rw)] = (lf, rf, ch)

    n = len(lower)
    for idx in range(1, n):
        left = lower[:idx]
        if idx <= n - 2:
            right = lower[idx:]
            lf, rf = s_freq(left), s_freq(right)
            if lf is not None and rf is not None and min(lf, rf) >= 120.0:
                add(left, right, lf, rf, -3.0)
        if idx < n - 1 and lower[idx] in SPACE_NEIGHBOURS:
            right = lower[idx + 1 :]
            lf, rf = s_freq(left), s_freq(right)
            if lf is not None and rf is not None and min(lf, rf) >= 120.0:
                add(left, right, lf, rf, -4.0)

        if allow_one_slip and n >= 5 and idx < n - 1 and lower[idx] in SPACE_NEIGHBOURS:
            right_raw = lower[idx + 1 :]
            if right_raw:
                lf_ex = s_freq(left, 215.0)
                rf_ex = s_freq(right_raw, 215.0)
                if lf_ex is not None and lf_ex >= 195.0 and len(right_raw) >= 2:
                    for j, ch_c in enumerate(right_raw):
                        for nb in std_nbrs[ord(ch_c) - 97]:
                            cr = right_raw[:j] + chr(nb + 97) + right_raw[j + 1 :]
                            rf = s_freq(cr, 215.0)
                            if rf is not None and rf >= 195.0:
                                add(left, cr, lf_ex, rf, -6.2)
                if rf_ex is not None and rf_ex >= 195.0 and len(left) >= 2:
                    for j, ch_c in enumerate(left):
                        for nb in std_nbrs[ord(ch_c) - 97]:
                            cl = left[:j] + chr(nb + 97) + left[j + 1 :]
                            lf = s_freq(cl, 215.0)
                            if lf is not None and lf >= 195.0:
                                add(cl, right_raw, lf, rf_ex, -6.2)

    return [(lw, rw, lf, rf, ch) for (lw, rw), (lf, rf, ch) in seen.items()]


def decide_word(
    typed: str,
    context: list[str] | None,
    at_start: bool,
    lex: FastLexicon,
    ctx_scorer: ContextBlend | None,
    cfg: SloppyConfig,
    std_nbrs: list[list[int]],
    diag_nbrs: list[list[int]],
    centres: list[tuple[float, float]],
    tap_uv: list[tuple[float, float]] | None = None,
    strength: str = "balanced",
    next_word: str | None = None,
) -> str | None:
    lower = typed.lower()
    normalised = lower.replace("’", "'")
    if strength == "eager" and is_acronym_only(lower, lex):
        strength = "balanced"
    if strength == "cautious" and is_known(normalised, lex):
        return None
    proper_only = (not is_correctable_casing(typed, at_start)) and is_capitalized(typed)
    if len(typed) < 2 or not all(c.isalpha() or c in "'’" for c in typed):
        return None
    if not (is_correctable_casing(typed, at_start) or proper_only):
        return None
    k_str = bs.key(typed)
    if not k_str:
        return None
    key_bytes = [ord(c) - 97 for c in k_str]
    has_spatial = cfg.use_spatial and tap_uv is not None and len(tap_uv) == len(key_bytes)

    typed_is_word = is_known(normalised, lex)
    if next_word is not None and typed_is_word:
        return None
    limit_freq = 160 if len(normalised) == 2 else 120
    exact_freqs = [f for sp, f in lex.lookup(normalised) if sp.replace("’", "'") == normalised]
    rare_real = (not typed_is_word) or ((max(exact_freqs) if exact_freqs else 999) < limit_freq)

    t_freqs = [float(f) for sp, f in lex.lookup(normalised) if sp.lower().replace("’", "'") == normalised]
    readings: list[dict] = [{
        "text": normalised,
        "words": [normalised],
        "channel": 0.0,
        "freqs": [(max(t_freqs) if t_freqs else 0.0) if typed_is_word else -1.0],
        "is_typed": True,
        "common_real_override": False,
    }]

    found = tier1_candidates(key_bytes, lex, std_nbrs, normalised)
    is_plain_case = (typed == lower) or is_capitalized(typed) or (typed == typed.upper())
    exact_splits = split_candidates(lower, lex, std_nbrs, False) if (not proper_only and not typed_is_word and len(lower) >= 4 and lower.isalpha()) else []
    has_any_t1 = any(p > 0 and sp.lower() != normalised for sp, (_, p) in found.items())

    if is_plain_case and not proper_only and not typed_is_word and not exact_splits and not has_any_t1 and len(key_bytes) >= 4:
        if cfg.trie_sloppy:
            d_nbrs = diag_nbrs if cfg.diag_neighbours else [[] for _ in range(26)]
            for sp, (freq, pen) in discrete_sloppy_trie(key_bytes, lex, std_nbrs, d_nbrs).items():
                old = found.get(sp)
                found[sp] = (freq, pen) if old is None else (max(old[0], freq), min(old[1], pen))
        elif cfg.diag_neighbours:
            for i, b in enumerate(key_bytes):
                for dl in diag_nbrs[b]:
                    node = lex.node_for_key(key_bytes[:i] + [dl] + key_bytes[i + 1 :])
                    if node >= 0:
                        for sp, freq in lex.entries[node]:
                            if sp == sp.lower():
                                old = found.get(sp)
                                found[sp] = (freq, 35) if old is None else (max(old[0], freq), min(old[1], 35))

    if has_spatial:
        for sp, (freq, pen) in spatial_plausible_candidates(tap_uv, key_bytes, centres, lex, cfg).items():
            old = found.get(sp)
            found[sp] = (freq, pen) if old is None else (max(old[0], freq), min(old[1], pen))

    is_short = len(typed) <= 2
    for sp, (freq, pen) in found.items():
        plain = sp.replace("’", "'")
        if plain == normalised:
            continue
        proper = is_proper_noun(sp, lex)
        sp_key = bs.key(sp)
        if not sp_key:
            continue
        if proper_only:
            if not proper:
                continue
        else:
            if not (sp == sp.lower() or proper or sp_key == k_str):
                continue
        if pen == 0 and not any(c in sp for c in "'’-"):
            continue
        if is_short and freq < 200:
            continue

        is_same_letters = sp_key == k_str
        if is_same_letters:
            ch = 0.0 if "-" in sp else -0.5
            raw_delta_per_diff = 0.0
        else:
            c_orth = -3.0 - pen * 0.06
            if has_spatial:
                cand_bytes = [ord(c) - 97 for c in sp_key]
                c_motor, raw_delta_per_diff = motor_channel_score(cand_bytes, key_bytes, tap_uv, centres, cfg)
                ch = max(c_orth, c_motor)
            else:
                ch = c_orth
                raw_delta_per_diff = -99.0

        common_real_override = False
        if typed_is_word and not is_same_letters:
            if rare_real:
                if ch < -3.0 - 25 * 0.06:
                    continue
                if has_spatial and len(sp_key) != len(k_str) and pen > 25:
                    continue
            else:
                if not (has_spatial and context is not None and len(sp_key) == len(k_str) and freq >= 155):
                    continue
                n_diffs = sum(1 for a, b in zip(sp_key, k_str) if a != b)
                if n_diffs > 2 or raw_delta_per_diff < cfg.real_word_gate:
                    continue
                common_real_override = True

        readings.append({
            "text": sp,
            "words": [sp],
            "channel": ch,
            "freqs": [float(freq)],
            "is_typed": False,
            "common_real_override": common_real_override,
        })

    if next_word is None and not proper_only and not typed_is_word and len(lower) >= 4 and lower.isalpha():
        has_1slip = any(p <= 25 and f >= 140 for sp, (f, p) in found.items() if sp.lower() != normalised)
        allow_slip_split = cfg.sloppy_splits and context is not None and not has_1slip
        for lw, rw, lf, rf, s_ch in split_candidates(lower, lex, std_nbrs, allow_slip_split):
            readings.append({
                "text": lw + " " + rw,
                "words": [lw, rw],
                "channel": s_ch,
                "freqs": [lf, rf],
                "is_typed": False,
                "common_real_override": False,
            })

    if len(readings) <= 1:
        return None

    for r in readings:
        if len(r["words"]) == 1 and "-" in r["text"]:
            parts = r["text"].lower().split("-")
            if len(parts) == 2:
                r["words"] = parts
                r["freqs"].append(0.0)

    def from_freq(f: float) -> float:
        return -3.5 - (255.0 - f) / 18.2

    first_words = [r["words"][0] for r in readings]
    ctx_lp = ctx_scorer.scores(first_words, context) if (ctx_scorer is not None and context is not None) else None
    retro_base = max(ctx_scorer.scores([next_word], context)[0], -14.0) if (next_word is not None and ctx_scorer is not None and context is not None) else 0.0

    for idx, r in enumerate(readings):
        if r["is_typed"] and r["freqs"][0] < 0:
            extra = max(len(typed) - 4, 0) * -3.1
            r["lm"] = -16.0 if len(typed) <= 2 else (-12.0 + extra)
            continue
        lp = ctx_lp[idx] if ctx_lp is not None else from_freq(r["freqs"][0])
        if next_word is not None and ctx_scorer is not None and context is not None:
            foll = max(ctx_scorer.scores([next_word], context + [r["words"][0]])[0], -14.0)
            lp += foll - retro_base
        elif len(r["words"]) == 2:
            is_comp = "-" in r["text"]
            if ctx_lp is not None and ctx_scorer is not None and context is not None:
                lp += ctx_scorer.pair_score(r["words"][0], r["words"][1], context)
            elif not is_comp:
                lp += from_freq(r["freqs"][1])
            else:
                lp = from_freq(r["freqs"][0])
        r["lm"] = lp

    cands_r = [r for r in readings if not r["is_typed"]]
    best = max(cands_r, key=lambda r: r["lm"] + r["channel"])
    if next_word is not None and " " in best["text"]:
        return None
    best_score = best["lm"] + best["channel"]
    others = [r["lm"] + r["channel"] for r in readings if r["text"] != best["text"] or r["is_typed"]]
    top_o = max(others)
    lse = top_o + math.log(sum(math.exp(x - top_o) for x in others))
    log_odds = best_score - lse
    runner_scores = [r["lm"] + r["channel"] for r in cands_r if r["text"] != best["text"]]
    lead = (best_score - max(runner_scores)) if runner_scores else math.inf
    is_same = bs.key(best["text"]) == k_str
    is_contr = is_same and ("'" in best["text"] or "’" in best["text"])
    base_th = {"cautious": 1.4, "balanced": -0.8, "eager": -0.8}[strength]
    if best["common_real_override"]:
        th = base_th + cfg.real_word_extra
    else:
        th = base_th + ((1.0 if is_contr else 1.5) if typed_is_word else 0.0)
    if next_word is not None:
        th += 1.0  # retroactiveMargin
    req_lead = {"cautious": 2.0, "balanced": 0.6, "eager": 0.3}[strength]
    is_unweighed_split = (ctx_lp is None) and len(best["words"]) == 1 and any(len(r["words"]) == 2 and "-" not in r["text"] for r in cands_r)
    if log_odds < th or lead < req_lead or (is_unweighed_split and log_odds < 0):
        return None
    if len(best["words"]) == 2 and "-" not in best["text"]:
        joined = " ".join("I" if w == "i" else w for w in best["words"])
        return cased_like(typed, joined)
    return cased_like(typed, best["text"])


def nearest_key(x: float, y: float, keys: list[dict]) -> str:
    best_c, best_d = "a", 1e18
    for k in keys:
        dx = x - k["x_center"]
        dy = y - k["y_center"]
        bx = max(abs(dx) - k["width"] / 2.0, 0.0)
        by = max(abs(dy) - k["height"] / 2.0, 0.0)
        if bx == 0.0 and by == 0.0:
            return k["character"]
        d = bx * bx + by * by + 1e-6 * (dx * dx + dy * dy)
        if d < best_d:
            best_d = d
            best_c = k["character"]
    return best_c


def kb_pitch_map(keys: list[dict]):
    kmap = {k["character"]: k for k in keys}
    q = kmap["q"]
    px = (kmap["p"]["x_center"] - q["x_center"]) / 9.0
    py = (kmap["z"]["y_center"] - q["y_center"]) / 2.0
    x0, y0 = q["x_center"], q["y_center"]
    centres = [((kmap[chr(c + 97)]["x_center"] - x0) / px, (kmap[chr(c + 97)]["y_center"] - y0) / py) for c in range(26)]
    letter_keys = [kmap[chr(c + 97)] for c in range(26)]
    all_tap_keys = [k for k in keys if k["character"] in ("<sp>", "<b>") or (len(k["character"]) == 1 and "a" <= k["character"] <= "z")]
    return letter_keys, all_tap_keys, centres, x0, y0, px, py


def edit_dist(a, b) -> int:
    dp = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        prev = dp[0]
        dp[0] = i
        for j, cb in enumerate(b, 1):
            cur = dp[j]
            dp[j] = prev if ca == cb else 1 + min(prev, dp[j], dp[j - 1])
            prev = cur
    return dp[-1]


def run_eval(checkpoint: Path, split: str, data_dir: Path):
    t0 = time.time()
    if VOCAB_PATH.exists():
        ld.VOCAB = VOCAB_PATH
    lex = FastLexicon(LEXICON_PATH)
    ng = bs.NGram(NGRAM_PATH, LEXICON_PATH)
    neural = le.Scorer(checkpoint, int8=True)
    ctx_blend = ContextBlend(ng, neural, 0.7)

    std_nbrs = standard_qwerty_neighbours()
    phys_centres = physical_qwerty_centres()
    diag_nbrs = diagonal_phone_neighbours(std_nbrs, phys_centres)

    noisy_dir = data_dir / "noisy-typing" / "noisy_typing" / "json"
    noisy = json.loads((noisy_dir / "noisy_typing.json").read_text())
    kbs_raw = {k["keyboard"]: k["keys"] for k in json.loads((noisy_dir / "keyboards.json").read_text())}
    kb_info = {
        name: kb_pitch_map(keys)
        for name, keys in kbs_raw.items()
        if any(k["character"] == "q" for k in keys) and any(k["character"] == "z" for k in keys)
    }

    word_set = f"{split}_word"
    words_data = []
    for entry in noisy:
        if entry.get("device") != "phone" or entry.get("set") != word_set:
            continue
        if entry.get("condition") in ("swipe", "blindfolded") or not entry.get("ref"):
            continue
        lkeys, _, kb_c, x0, y0, px, py = kb_info[entry["keyboard"]]
        ref_words = entry["ref"].lower().split()
        chunks = [c for c in entry["chunks"] if not c["deleted"]]
        if len(ref_words) != len(chunks):
            continue
        cond = f"{entry.get('experiment')}:{entry.get('condition') or 'default'}"
        if entry.get("experiment") == "vt_pilot2" and str(entry.get("condition") or "").startswith("sess"):
            cond = "vt_pilot2:sessions"
        for idx, (rw, ch) in enumerate(zip(ref_words, chunks)):
            pts = [(t["input"][-1]["x"], t["input"][-1]["y"]) for t in ch["taps"] if t["input"]]
            if not pts:
                continue
            typed = "".join(nearest_key(x, y, lkeys) for x, y in pts)
            uv = [((x - x0) / px, (y - y0) / py) for x, y in pts]
            words_data.append((cond, ref_words[:idx], idx == 0, typed, rw, kb_c, uv))

    sents_data = []
    for entry in noisy:
        if entry.get("device") != "phone" or entry.get("set") != split:
            continue
        exp, cond_raw = entry.get("experiment"), entry.get("condition")
        if exp not in SPACE_SENTENCE_EXPERIMENTS or cond_raw in ("swipe", "blindfolded", "nospace") or not entry.get("ref"):
            continue
        _, all_keys, kb_c, x0, y0, px, py = kb_info[entry["keyboard"]]
        cur_chars: list[str] = []
        cur_uv: list[tuple[float, float]] = []
        tokens: list[tuple[str, list[tuple[float, float]]]] = []
        for ch in entry["chunks"]:
            if ch["deleted"]:
                continue
            for t in ch["taps"]:
                if not t["input"]:
                    continue
                pt = t["input"][-1]
                k = nearest_key(pt["x"], pt["y"], all_keys)
                if k == "<b>":
                    if cur_chars:
                        cur_chars.pop()
                        cur_uv.pop()
                elif k == "<sp>":
                    if cur_chars:
                        tokens.append(("".join(cur_chars), list(cur_uv)))
                        cur_chars.clear()
                        cur_uv.clear()
                else:
                    cur_chars.append(k)
                    cur_uv.append(((pt["x"] - x0) / px, (pt["y"] - y0) / py))
        if cur_chars:
            tokens.append(("".join(cur_chars), list(cur_uv)))
        sents_data.append((tokens, entry["ref"].lower().split(), kb_c))

    c4_path = data_dir / "eval" / "autocorrect" / "c4-00063.tsv"
    c4_rows = []
    if c4_path.exists():
        all_c4 = [
            line.split("\t")
            for line in c4_path.read_text().splitlines()
            if not line.startswith("#") and len(line.split("\t")) == 4
        ]
        want_parity = 0 if split == "dev" else 1
        c4_rows = [r for idx, r in enumerate(all_c4) if (idx // 2) % 2 == want_parity]

    raw_exact = sum(1 for _, _, _, typed, rw, _, _ in words_data if typed == rw)
    raw_s_wer, raw_s_cer, tot_sw, tot_sc = 0, 0, 0, 0
    for tokens, ref_w, _ in sents_data:
        rw_toks = [t for t, _ in tokens]
        tot_sw += len(ref_w)
        ref_s = " ".join(ref_w)
        tot_sc += len(ref_s)
        raw_s_wer += edit_dist(rw_toks, ref_w)
        raw_s_cer += edit_dist(" ".join(rw_toks), ref_s)

    print(f"Loaded models + {split} data in {time.time() - t0:.1f}s", flush=True)
    print(
        f"=== Vertanen & Kristensson (IUI 2023) Phone `{split}`: "
        f"{len(words_data)} aligned words (raw exact {100*raw_exact/max(len(words_data),1):.2f}%, WER {100*(1-raw_exact/max(len(words_data),1)):.2f}%), "
        f"{len(sents_data)} space-delimited sentences (raw WER {100*raw_s_wer/max(tot_sw,1):.2f}%, CER {100*raw_s_cer/max(tot_sc,1):.2f}%) ===",
        flush=True,
    )

    configs = [
        SloppyConfig("baseline", diag_neighbours=False, trie_sloppy=False, sloppy_splits=False, use_spatial=False),
        SloppyConfig("sloppy_discrete", diag_neighbours=True, trie_sloppy=True, sloppy_splits=True, use_spatial=False),
        SloppyConfig("sloppy_motor_orth", diag_neighbours=True, trie_sloppy=True, sloppy_splits=True, use_spatial=True),
    ]

    balanced_by_cond: dict[str, dict[str, list[int]]] = defaultdict(lambda: defaultdict(lambda: [0, 0]))

    for cfg in configs:
        for st in ["cautious", "balanced", "eager"]:
            dw_ok, dw_clean_ok, dw_clean_tot = 0, 0, 0
            for cond, ctx, at_start, typed, rw, kb_c, uv in words_data:
                if typed == rw:
                    dw_clean_tot += 1
                if typed == "i":
                    pred = "i"
                else:
                    out = decide_word(
                        typed, ctx, at_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, kb_c,
                        uv if cfg.use_spatial else None, st,
                    )
                    pred = (out or typed).lower().replace("’", "'")
                ok = int(pred == rw)
                dw_ok += ok
                if typed == rw:
                    dw_clean_ok += ok
                if st == "balanced":
                    pair = balanced_by_cond[cond][cfg.name]
                    pair[0] += ok
                    pair[1] += 1

            s_wer, s_cer, sr_wer, sr_cer = 0, 0, 0, 0
            for tokens, ref_w, kb_c in sents_data:
                out_w: list[str] = []
                retro_w: list[str] = []
                prev_uncorr: tuple[int, str, list[str], bool, list[tuple[float, float]] | None] | None = None
                for tok, uv in tokens:
                    use_uv = uv if cfg.use_spatial else None
                    if tok == "i":
                        out_w.append("i")
                        if prev_uncorr is not None:
                            p_idx, p_tok, p_ctx, p_start, p_uv = prev_uncorr
                            fix = decide_word(p_tok, p_ctx, p_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, kb_c, p_uv, st, next_word="i")
                            if fix:
                                retro_w[p_idx] = fix.lower().replace("’", "'")
                            prev_uncorr = None
                        retro_w.append("i")
                        continue
                    out = decide_word(tok, out_w[-16:], len(out_w) == 0, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, kb_c, use_uv, st)
                    res = (out or tok).lower().replace("’", "'")
                    out_w.extend(res.split())

                    r_ctx = list(retro_w[-16:])
                    r_start = len(retro_w) == 0
                    r_out = decide_word(tok, r_ctx, r_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, kb_c, use_uv, st)
                    r_res = (r_out or tok).lower().replace("’", "'")
                    r_parts = r_res.split()
                    if prev_uncorr is not None and len(r_parts) == 1:
                        p_idx, p_tok, p_ctx, p_start, p_uv = prev_uncorr
                        fix = decide_word(p_tok, p_ctx, p_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, kb_c, p_uv, st, next_word=r_parts[0])
                        if fix:
                            retro_w[p_idx] = fix.lower().replace("’", "'")
                    prev_uncorr = (len(retro_w), tok, r_ctx, r_start, use_uv) if r_out is None else None
                    retro_w.extend(r_parts)

                ref_s = " ".join(ref_w)
                s_wer += edit_dist(out_w, ref_w)
                s_cer += edit_dist(" ".join(out_w), ref_s)
                sr_wer += edit_dist(retro_w, ref_w)
                sr_cer += edit_dist(" ".join(retro_w), ref_s)

            c4_str = ""
            if c4_rows:
                fixed, wrong, clean_ch, tn, cn = 0, 0, 0, 0, 0
                for before, typed, meant, kind in c4_rows:
                    ctx = bs.context_words(before)
                    stripped = before.rstrip()
                    at_start = (not stripped) or stripped[-1] in ".!?"
                    out = decide_word(typed, ctx, at_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, phys_centres, None, st) or typed
                    same = out.replace("’", "'") == meant.replace("’", "'")
                    if kind == "clean":
                        cn += 1
                        if not same:
                            clean_ch += 1
                    else:
                        tn += 1
                        if same:
                            fixed += 1
                        elif out.replace("’", "'") != typed.replace("’", "'"):
                            wrong += 1
                c4_str = f" | C4 fixed={100*fixed/tn:5.2f}% wrong={100*wrong/tn:4.2f}% clean_chg={100*clean_ch/cn:4.2f}% ({clean_ch})"

            print(
                f"  [{cfg.name:17s} | {st:8s}] "
                f"word_acc={100*dw_ok/len(words_data):5.2f}% (WER {100*(1-dw_ok/len(words_data)):5.2f}%, exact_kept={100*dw_clean_ok/dw_clean_tot:5.2f}%) | "
                f"sent WER={100*s_wer/tot_sw:5.2f}% (+retro {100*sr_wer/tot_sw:5.2f}%) CER={100*s_cer/tot_sc:4.2f}% (+retro {100*sr_cer/tot_sc:4.2f}%)"
                f"{c4_str}",
                flush=True,
            )

    print(f"\n=== Per-Condition Balanced Word Accuracy (`{word_set}`) ===", flush=True)
    print(f"  {'condition':24s}  {'words':>6s}  {'baseline':>9s}  {'discrete':>9s}  {'motor+orth':>10s}", flush=True)
    for cond in sorted(balanced_by_cond):
        d = balanced_by_cond[cond]
        n_w = d["baseline"][1]
        b_acc = 100.0 * d["baseline"][0] / max(n_w, 1)
        d_acc = 100.0 * d["sloppy_discrete"][0] / max(n_w, 1)
        m_acc = 100.0 * d["sloppy_motor_orth"][0] / max(n_w, 1)
        print(f"  {cond:24s}  {n_w:6d}  {b_acc:8.2f}%  {d_acc:8.2f}%  {m_acc:9.2f}%", flush=True)


class _SessionCalibrator:
    """Causal RAM-only session touch calibrator matching Swift `SessionTouchCalibration`."""

    def __init__(self, mode: str, prior: float = 5.0, slope_x: float = 8.0, slope_y: float = 8.0,
                 max_off: float = 0.65, max_res: float = 0.80, prior_mu_y: float = 0.14):
        self.mode = mode
        self.prior = prior
        self.slope_x = slope_x
        self.slope_y = slope_y
        self.max_off = max_off
        self.max_res = max_res
        self.prior_mu_y = prior_mu_y
        self.half = [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
        self.g = np.zeros((2, 2), dtype=np.float64)
        self.b = np.zeros((2, 2), dtype=np.float64)
        self.sum_u = [np.zeros(2, dtype=np.float64), np.zeros(2, dtype=np.float64)]

    @staticmethod
    def _basis(kb_c):
        xs = sorted(c[0] for c in kb_c)
        sx = xs[len(xs) // 2]
        n = float(len(kb_c))
        mx = sum(c[0] for c in kb_c) / n
        my = sum(c[1] for c in kb_c) / n
        rx = max(math.sqrt(sum((c[0] - mx) ** 2 for c in kb_c) / n), 0.5)
        ry = max(math.sqrt(sum((c[1] - my) ** 2 for c in kb_c) / n), 0.5)
        return sx, mx, my, rx, ry

    def calibrated(self, kb_c):
        if self.mode == "none" or (self.half[0][0] == 0.0 and self.half[1][0] == 0.0):
            return kb_c
        sx, mx, my, rx, ry = self._basis(kb_c)
        raw = [
            np.zeros(2) if h[0] == 0.0 else np.array([h[1], h[2]]) / (self.prior + h[0])
            for h in self.half
        ]
        if self.mode == "half":
            out = []
            for cx, cy in kb_c:
                d = raw[0] if cx <= sx else raw[1]
                dx = max(-self.max_off, min(self.max_off, float(d[0])))
                dy = max(-self.max_off, min(self.max_off, float(d[1])))
                out.append((cx + dx, cy + dy))
            return out
        rhs = self.b - np.outer(self.sum_u[0], raw[0]) - np.outer(self.sum_u[1], raw[1])
        jac = np.linalg.solve(self.g + np.diag([self.slope_x, self.slope_y]), rhs)
        out = []
        for cx, cy in kb_c:
            hi = 0 if cx <= sx else 1
            u = np.array([(cx - mx) / rx, (cy - my) / ry])
            d = raw[hi] + u @ jac
            dx = max(-self.max_off, min(self.max_off, float(d[0])))
            dy = max(-self.max_off, min(self.max_off, float(d[1])))
            out.append((cx + dx, cy + dy))
        return out

    def record(self, word: str, uv, kb_c):
        if self.mode == "none":
            return
        ki = [ord(ch) - 97 for ch in word.lower() if "a" <= ch <= "z"]
        if not ki or len(ki) != len(uv) or any(ch not in "'’-.abcdefghijklmnopqrstuvwxyz" for ch in word.lower()):
            return
        sx, mx, my, rx, ry = self._basis(kb_c)
        ref_c = self.calibrated(kb_c) if self.mode == "affine" else kb_c
        for idx, pt in zip(ki, uv):
            cx, cy = kb_c[idx]
            rcx, rcy = ref_c[idx]
            if abs(pt[0] - rcx) <= self.max_res and abs(pt[1] - rcy - self.prior_mu_y) <= self.max_res:
                hi = 0 if cx <= sx else 1
                res_x, res_y = pt[0] - cx, pt[1] - cy - self.prior_mu_y
                self.half[hi][0] += 1.0
                self.half[hi][1] += res_x
                self.half[hi][2] += res_y
                if self.mode == "affine":
                    u = np.array([(cx - mx) / rx, (cy - my) / ry])
                    self.g += np.outer(u, u)
                    self.b += np.outer(u, np.array([res_x, res_y]))
                    self.sum_u[hi] += u


def run_calibration_eval(checkpoint: Path, split: str, data_dir: Path, device: str = "phone"):
    t0 = time.time()
    if VOCAB_PATH.exists():
        ld.VOCAB = VOCAB_PATH
    lex = FastLexicon(LEXICON_PATH)
    ng = bs.NGram(NGRAM_PATH, LEXICON_PATH)
    neural = le.Scorer(checkpoint, int8=True)
    ctx_blend = ContextBlend(ng, neural, 0.7)
    std_nbrs = standard_qwerty_neighbours()
    phys_centres = physical_qwerty_centres()
    diag_nbrs = diagonal_phone_neighbours(std_nbrs, phys_centres)
    cfg = SloppyConfig("sloppy_motor_orth", diag_neighbours=True, trie_sloppy=True, sloppy_splits=True, use_spatial=True)

    noisy_dir = data_dir / "noisy-typing" / "noisy_typing" / "json"
    noisy = json.loads((noisy_dir / "noisy_typing.json").read_text())
    kbs_raw = {k["keyboard"]: k["keys"] for k in json.loads((noisy_dir / "keyboards.json").read_text())}
    kb_info = {
        name: kb_pitch_map(keys)
        for name, keys in kbs_raw.items()
        if any(k["character"] == "q" for k in keys) and any(k["character"] == "z" for k in keys)
    }
    word_set = f"{split}_word"
    sessions: dict[tuple, list] = defaultdict(list)
    for entry in noisy:
        if entry.get("device") != device or entry.get("set") != word_set:
            continue
        if entry.get("condition") in ("swipe", "blindfolded") or not entry.get("ref"):
            continue
        if entry["keyboard"] not in kb_info:
            continue
        lkeys, _, kb_c, x0, y0, px, py = kb_info[entry["keyboard"]]
        ref_words = entry["ref"].lower().split()
        chunks = [c for c in entry["chunks"] if not c["deleted"]]
        if len(ref_words) != len(chunks):
            continue
        skey = (entry.get("experiment"), entry.get("participant"), entry.get("condition"), entry.get("keyboard"))
        cond = f"{entry.get('experiment')}:{entry.get('condition') or 'default'}"
        if entry.get("experiment") == "vt_pilot2" and str(entry.get("condition") or "").startswith("sess"):
            cond = "vt_pilot2:sessions"
        for idx, (rw, ch) in enumerate(zip(ref_words, chunks)):
            pts = [(t["input"][-1]["x"], t["input"][-1]["y"]) for t in ch["taps"] if t["input"]]
            if not pts:
                continue
            typed = "".join(nearest_key(x, y, lkeys) for x, y in pts)
            uv = [((x - x0) / px, (y - y0) / py) for x, y in pts]
            sessions[skey].append((cond, ref_words[:idx], idx == 0, typed, rw, kb_c, uv))

    n_words = sum(len(v) for v in sessions.values())
    print(f"Loaded {device} `{word_set}`: {len(sessions)} sessions, {n_words} words in {time.time() - t0:.1f}s", flush=True)
    variants = [
        ("uncalibrated", lambda: _SessionCalibrator("none")),
        ("2-half (1.2.1)", lambda: _SessionCalibrator("half", prior=5.0, max_off=0.35, max_res=0.75)),
        ("T2.1 hier-affine", lambda: _SessionCalibrator("affine", prior=5.0, slope_x=8.0, slope_y=8.0, max_off=0.65, max_res=0.80)),
    ]
    by_cond: dict[str, dict[str, list[int]]] = defaultdict(lambda: defaultdict(lambda: [0, 0]))
    for label, factory in variants:
        ok, tot, cok, ctot = 0, 0, 0, 0
        for _, items in sessions.items():
            cal = factory()
            for cond, ctx, at_start, typed, rw, kb_c, uv in items:
                eff_c = cal.calibrated(kb_c)
                if typed == "i":
                    pred, corr = "i", False
                else:
                    out = decide_word(typed, ctx, at_start, lex, ctx_blend, cfg, std_nbrs, diag_nbrs, eff_c, uv, "balanced")
                    corr = out is not None
                    pred = (out or typed).lower().replace("’", "'")
                hit = int(pred == rw)
                ok += hit
                tot += 1
                if typed == rw:
                    ctot += 1
                    cok += hit
                pair = by_cond[cond][label]
                pair[0] += hit
                pair[1] += 1
                if " " not in pred and (corr or bool(bs.key(pred) and lex.lookup(bs.key(pred)))):
                    cal.record(pred, uv, kb_c)
        print(
            f"  [{label:16s}] acc={100 * ok / max(tot, 1):6.2f}% "
            f"(WER {100 * (1 - ok / max(tot, 1)):5.2f}%, exact_kept={100 * cok / max(ctot, 1):6.2f}%)",
            flush=True,
        )
    print(f"\n=== Per-Condition Balanced Word Accuracy (`{device} {word_set}`) ===", flush=True)
    print(f"  {'condition':24s}  {'words':>6s}  {'uncal':>8s}  {'2-half':>8s}  {'T2.1':>8s}", flush=True)
    for cond in sorted(by_cond):
        d = by_cond[cond]
        n_w = d["uncalibrated"][1]
        u = 100.0 * d["uncalibrated"][0] / max(n_w, 1)
        h = 100.0 * d["2-half (1.2.1)"][0] / max(n_w, 1)
        a = 100.0 * d["T2.1 hier-affine"][0] / max(n_w, 1)
        print(f"  {cond:24s}  {n_w:6d}  {u:7.2f}%  {h:7.2f}%  {a:7.2f}%", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--split", choices=["dev", "test"], default="test")
    parser.add_argument("--data-dir", type=Path, default=DATA_DIR)
    parser.add_argument("--calibration", action="store_true", help="compare uncalibrated, 2-half, and T2.1 affine session calibration")
    parser.add_argument("--device", choices=["phone", "desktop"], default="phone")
    args = parser.parse_args()
    if args.calibration:
        run_calibration_eval(args.checkpoint.resolve(), args.split, args.data_dir.resolve(), args.device)
    else:
        run_eval(args.checkpoint.resolve(), args.split, args.data_dir.resolve())


if __name__ == "__main__":
    main()
