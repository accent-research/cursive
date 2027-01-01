"""The app's swipe word search in Python, for scoring models on many cores (the training machine) and during
training. A port of `CursiveKeyboardKit/Lexicon/CTCBeamSearch.swift` (keyboard settings: the
double-letter reading and the capitals cost) over the app's compiled dictionary, plus the
harness's ranking (`CursiveTests/SwipeModelEvaluationTests.swift`): each set's missing target
words searched in an extra dictionary at frequency 0, candidates that type the same counted
once. The Swift harness stays the binding measurement; `--compare` checks the port against the
ranks it wrote.

    uv run python -m cursive_train.beamsearch --model reproduce [--checkpoint runs/.../best.pt] [--sets swipe1-dev] [--limit N]
        [--workers 8] [--ngram data/ngrams/X.ngram --alpha 0.4] [--compare]

Isolated by default (encoder-only settings). With `--ngram` (a CNG3 table): in context as the
keyboard's experimental mode ranks, the words before each target from `context.txt`.
"""

import argparse
import json
import math
import multiprocessing as mp
import re
import struct
import time
import unicodedata
from pathlib import Path

import numpy as np

from .evalset import EVAL_DIR
from .paths import TRAINING_DIR

LEXICON = TRAINING_DIR.parent / "CursiveKeyboard" / "Lexicon" / "en-US.lexicon"
STEPS, CLASSES = 32, 65
RANKS_KEPT = 10
SEARCH_LIMIT = 16
NEG = -math.inf

# CTCBeamSearch.Parameters.encoderOnly with the keyboard's defaults.
ENCODER_ONLY = dict(gamma=0.4056, lam=0.0176, beta=0.9866, gamma_prune=0.4234, beta_prune=1.0382,
                    width=100, min_letter=-14.0, double=-1.5, capitalized=1.5,
                    uses_lookahead=False, lookahead_lambda=0.0264)

# SwipeTemplate.swift constants (fitted on swipe-1 dev, 2026-11-18).
TEMPLATE_LOC_WEIGHT = -0.731
TEMPLATE_START_WEIGHT = -0.797
TEMPLATE_END_WEIGHT = -0.286
TEMPLATE_POINTS = 32


def mcnemar_exact(wins: int, losses: int) -> float:
    """Exact two-sided McNemar binomial p-value for paired binary outcomes."""
    n = wins + losses
    if n == 0:
        return 1.0
    k = min(wins, losses)
    if n <= 1000:
        tail = sum(math.comb(n, i) for i in range(k + 1)) * (0.5 ** n)
        return min(1.0, 2.0 * tail)
    z = abs(wins - losses) / math.sqrt(n)
    return math.erfc(z / math.sqrt(2.0))


def _resample_polyline(line: list[tuple[float, float]], count: int = TEMPLATE_POINTS) -> list[tuple[float, float]]:
    if not line:
        return []
    if len(line) == 1:
        return [line[0]] * count
    cum = [0.0]
    for i in range(1, len(line)):
        cum.append(cum[-1] + math.hypot(line[i][0] - line[i - 1][0], line[i][1] - line[i - 1][1]))
    total = cum[-1]
    if total <= 0.0:
        return [line[0]] * count
    seg = 0
    out: list[tuple[float, float]] = []
    for i in range(count):
        dist = total * i / (count - 1)
        while seg < len(line) - 2 and cum[seg + 1] < dist:
            seg += 1
        span = cum[seg + 1] - cum[seg]
        frac = min(max((dist - cum[seg]) / span, 0.0), 1.0) if span > 0.0 else 0.0
        lx, ly = line[seg]
        rx, ry = line[seg + 1]
        out.append((lx + (rx - lx) * frac, ly + (ry - ly) * frac))
    return out


class SwipeTemplateGeometry:
    """Python port of `CursiveKeyboardKit/SwipeTemplate.swift`."""

    def __init__(self, centres: list[tuple[float, float] | None]):
        self.centres = centres
        known = [c for c in centres if c is not None]
        nearest = []
        for i, c in enumerate(known):
            closest = math.inf
            for j, o in enumerate(known):
                if i != j:
                    d = math.hypot(c[0] - o[0], c[1] - o[1])
                    if d < closest:
                        closest = d
            nearest.append(closest if math.isfinite(closest) else 0.0)
        nearest.sort()
        mid = len(nearest) // 2
        self.unit = nearest[mid] if len(nearest) % 2 == 1 else 0.5 * (nearest[mid - 1] + nearest[mid])
        self._template_cache: dict[str, tuple[list[tuple[float, float]], tuple[float, float], tuple[float, float]] | None] = {}

    def _template_for(self, k: str):
        if k in self._template_cache:
            return self._template_cache[k]
        ideal: list[tuple[float, float]] = []
        for ch in k:
            idx = ord(ch) - 97
            if not (0 <= idx < len(self.centres)) or self.centres[idx] is None:
                self._template_cache[k] = None
                return None
            c = self.centres[idx]
            if not ideal or ideal[-1] != c:
                ideal.append(c)
        val = (_resample_polyline(ideal), ideal[0], ideal[-1]) if ideal else None
        self._template_cache[k] = val
        return val

    def term(self, resampled: list[tuple[float, float]], start: tuple[float, float], end: tuple[float, float], word_key: str) -> float | None:
        if self.unit <= 0.0 or not word_key:
            return None
        tmpl = self._template_for(word_key)
        if tmpl is None:
            return None
        points, first, last = tmpl
        loc = sum(math.hypot(a[0] - b[0], a[1] - b[1]) for a, b in zip(resampled, points)) / len(points) / self.unit
        start_d = math.hypot(start[0] - first[0], start[1] - first[1]) / self.unit
        end_d = math.hypot(end[0] - last[0], end[1] - last[1]) / self.unit
        return TEMPLATE_LOC_WEIGHT * loc + TEMPLATE_START_WEIGHT * start_d + TEMPLATE_END_WEIGHT * end_d

    def score_candidates(self, points_2x64: np.ndarray, cands: list[tuple[str, int, int, float, float]]) -> list[tuple[str, int, int, float, float]]:
        path = [(float(points_2x64[0, i]), float(points_2x64[1, i])) for i in range(points_2x64.shape[1])]
        if len(path) < 2:
            return cands
        resampled = _resample_polyline(path)
        start, end = path[0], path[-1]
        out = []
        for s, f, n, ctc, score in cands:
            k = key(s)
            t = self.term(resampled, start, end, k) if k else None
            out.append((s, f, n, ctc, score + (t if t is not None else 0.0)))
        out.sort(key=lambda c: c[4], reverse=True)
        return out


def log_add(a: float, b: float) -> float:
    if a == NEG:
        return b
    if b == NEG:
        return a
    return max(a, b) + math.log1p(math.exp(-abs(a - b)))


_FOLDS = {"ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "đ": "d", "ð": "d", "ı": "i", "ĳ": "ij", "þ": "th"}


def key(word: str) -> str | None:
    """`LexiconFormat.key(for:)`: letters folded to a–z, apostrophes, hyphens and periods dropped."""
    out = []
    for ch in unicodedata.normalize("NFKD", word.lower()):
        if "a" <= ch <= "z":
            out.append(ch)
        elif ch in "'’-." or unicodedata.combining(ch):
            continue
        elif ch in _FOLDS:
            out.append(_FOLDS[ch])
        else:
            return None
    return "".join(out) or None


class Trie:
    """The app's compiled dictionary (CVLX v1), or a small one built from words (frequency 0)."""

    def __init__(self, children: list[list[int]], letters: list[int], entries: list[list[tuple[str, int]]],
                 best_freq: list[int] | None = None):
        self.children, self.letters, self.entries = children, letters, entries
        self.best_freq = best_freq if best_freq is not None else [0] * len(letters)

    @classmethod
    def load(cls, path: Path) -> "Trie":
        data = path.read_bytes()
        magic, version, nodes, n_entries, _ = struct.unpack_from("<5I", data, 0)
        assert magic == 0x584C5643 and version == 1, f"{path}: not a CVLX v1 lexicon"
        node = np.frombuffer(data, dtype=np.uint8, count=12 * nodes, offset=32).reshape(nodes, 12)
        first_child = node[:, 0:4].copy().view("<u4").ravel().tolist()
        first_entry = node[:, 4:8].copy().view("<u4").ravel().tolist()
        child_count, letter, entry_count, best_freq = (
            node[:, 8].tolist(), node[:, 9].tolist(), node[:, 10].tolist(), node[:, 11].tolist()
        )
        entries_at = 32 + 12 * nodes
        pool_at = entries_at + 8 * n_entries
        raw = np.frombuffer(data, dtype=np.uint8, count=8 * n_entries, offset=entries_at).reshape(n_entries, 8)
        offsets = raw[:, 0:4].copy().view("<u4").ravel().tolist()
        lengths, freqs = raw[:, 4].tolist(), raw[:, 5].tolist()
        spellings = [data[pool_at + o : pool_at + o + n].decode() for o, n in zip(offsets, lengths)]
        children = [list(range(first_child[i], first_child[i] + child_count[i])) for i in range(nodes)]
        entries = [[(spellings[j], freqs[j]) for j in range(first_entry[i], first_entry[i] + entry_count[i])]
                   for i in range(nodes)]
        return cls(children, letter, entries, best_freq)

    @classmethod
    def build(cls, words: list[str]) -> "Trie":
        children, letters, entries = [[]], [255], [[]]
        index: dict[tuple[int, int], int] = {}
        for word in sorted(set(words)):
            k = key(word)
            if not k:
                continue
            node = 0
            for ch in k:
                c = ord(ch) - 97
                nxt = index.get((node, c))
                if nxt is None:
                    nxt = len(letters)
                    index[(node, c)] = nxt
                    children.append([])
                    letters.append(c)
                    entries.append([])
                    children[node].append(nxt)
                node = nxt
            entries[node].append((word, 0))
        for i in range(len(children)):
            children[i].sort(key=lambda n: letters[n])
        return cls(children, letters, entries)

    def child(self, node: int, letter: int) -> int | None:
        for c in self.children[node]:
            if self.letters[c] == letter:
                return c
        return None

    def has(self, word: str) -> bool:
        node = 0
        for ch in key(word) or "":
            node = self.child(node, ord(ch) - 97)
            if node is None:
                return False
        return bool(self.entries[node])


def search(trie: Trie, lp: np.ndarray, letter_class: list[int | None], p: dict) -> list[tuple[str, int, int, float, float]]:
    """`CTCBeamSearch.search`: (spelling, frequency, scoring length, ctc log prob, score), best first."""
    blank_class = CLASSES - 1
    uses_lookahead = p.get("uses_lookahead", False)
    lookahead_lambda = p.get("lookahead_lambda", 0.0264)
    rows = lp.tolist()
    beams = [(0, 0, 0, 0.0, NEG)]  # node, depth, doubles, blank, letter
    width, min_letter, double = p["width"], p["min_letter"], p["double"]
    for row in rows:
        blank_lp = row[blank_class]
        slots: dict[int, list] = {}

        def add(node, depth, doubles, blank, letter):
            slot = slots.get(node)
            if slot is None:
                slots[node] = [node, depth, doubles, blank, letter]
            else:
                if slot[2] != doubles and log_add(blank, letter) > log_add(slot[3], slot[4]):
                    slot[2] = doubles
                slot[3] = log_add(slot[3], blank)
                slot[4] = log_add(slot[4], letter)

        for node, depth, doubles, blank, letter in beams:
            total = log_add(blank, letter)
            add(node, depth, doubles, total + blank_lp, NEG)
            last = None if node == 0 else trie.letters[node]
            if last is not None and letter_class[last] is not None:
                add(node, depth, doubles, NEG, letter + row[letter_class[last]])
            for child in trie.children[node]:
                c = trie.letters[child]
                cls = letter_class[c]
                if cls is None:
                    continue
                emission = row[cls]
                if not emission > min_letter:
                    continue
                prob = (blank if c == last else total) + emission
                add(child, depth + 1, doubles, NEG, prob)
                if c != last and double is not None:
                    twin = trie.child(child, c)
                    if twin is not None:
                        add(twin, depth + 2, doubles + 1, NEG, prob + double)
        nxt = list(slots.values())
        if len(nxt) > width:
            def prune_score(b):
                length = b[1] - b[2]
                base = log_add(b[3], b[4]) / max(length, 1) ** p["gamma_prune"] + p["beta_prune"] * length
                if uses_lookahead:
                    base += lookahead_lambda * trie.best_freq[b[0]]
                return base
            nxt.sort(key=prune_score, reverse=True)
            nxt = nxt[:width]
        beams = [tuple(b) for b in nxt]
    out = []
    for node, depth, doubles, blank, letter in beams:
        entries = trie.entries[node]
        if not entries:
            continue
        ctc = log_add(blank, letter)
        if not math.isfinite(ctc):
            continue
        length = depth - doubles
        base = ctc / max(length, 1) ** p["gamma"] + p["beta"] * length
        has_lower = any(s[:1].islower() for s, _ in entries)
        for spelling, freq in entries:
            score = base + p["lam"] * freq
            if has_lower and spelling[:1].isupper():
                score -= p["capitalized"]
            out.append((spelling, freq, length, ctc, score))
    out.sort(key=lambda c: c[4], reverse=True)
    return out[:SEARCH_LIMIT]


class NGram:
    """Reads a CNG3 table (`ngrams.py build --compact --lexicon`) like `NGramModel` in Swift."""

    BACKOFF = math.log(0.4)

    def __init__(self, path: Path, lexicon: Path):
        from .ngrams import lexicon_vocabulary

        d = path.read_bytes()
        assert d[:4] == b"CNG3", f"{path}: not a CNG3 table"
        version = struct.unpack_from("<I", d, 4)[0]
        self.version = version
        pad = lambda n: (n + 3) // 4 * 4  # noqa: E731

        def entries3(offset, n):
            raw = np.frombuffer(d, np.uint8, 3 * n, offset).reshape(n, 3).astype(np.int64)
            v = raw[:, 0] | raw[:, 1] << 8 | raw[:, 2] << 16
            return v & 0x3FFFF, v >> 18

        self.ids, entries, _ = lexicon_vocabulary(lexicon)
        if version == 5:
            (
                _,
                V,
                nb,
                nc2,
                nt,
                nc3,
                nq,
                levels,
                step,
                lex_entries,
                _,
                uni_norm,
                bo_levels,
                kn_step,
                kn_norm,
            ) = struct.unpack_from("<IIIIIIIIfIIfIff", d, 4)
            assert entries == lex_entries, "table built against another dictionary"
            self.start, self.unk, self.step = V - 2, V - 1, step
            self.uni_norm, self.kn_step, self.kn_norm = uni_norm, kn_step, kn_norm
            o = 64
            self.uni = np.frombuffer(d, np.uint8, V, o).astype(np.float64) * -step - uni_norm
            o += pad(V)
            self.kn_uni = np.frombuffer(d, np.uint8, V, o).astype(np.float64) * -kn_step - kn_norm
            o += pad(V)
            self.bi_book = np.frombuffer(d, "<f4", levels, o).astype(np.float64)
            o += 4 * levels
            self.tri_book = np.frombuffer(d, "<f4", levels, o).astype(np.float64)
            o += 4 * levels
            self.quad_book = np.frombuffer(d, "<f4", levels, o).astype(np.float64)
            o += 4 * levels
            self.bo1_book = np.frombuffer(d, "<f4", bo_levels, o).astype(np.float64)
            o += 4 * bo_levels
            self.bo2_book = np.frombuffer(d, "<f4", bo_levels, o).astype(np.float64)
            o += 4 * bo_levels
            self.bo3_book = np.frombuffer(d, "<f4", bo_levels, o).astype(np.float64)
            o += 4 * bo_levels
            self.uni_bo = np.frombuffer(d, np.uint8, V, o).astype(np.int64)
            o += pad(V)
            self.bi_start = np.frombuffer(d, "<u4", V + 1, o).astype(np.int64)
            o += 4 * (V + 1)
            self.bi_word, self.bi_code = entries3(o, nb)
            o += pad(3 * nb)
            self.ctx_start = np.frombuffer(d, "<u4", V + 1, o).astype(np.int64)
            o += 4 * (V + 1)
            self.ctx_word, self.bo2_code = entries3(o, nc2)
            o += pad(3 * nc2)
            self.tri_start = np.frombuffer(d, "<u4", nc2 + 1, o).astype(np.int64)
            o += 4 * (nc2 + 1)
            self.tri_word, self.tri_code = entries3(o, nt)
            o += pad(3 * nt)
            self.ctx3_start = np.frombuffer(d, "<u4", nc2 + 1, o).astype(np.int64)
            o += 4 * (nc2 + 1)
            self.ctx3_word, self.bo3_code = entries3(o, nc3)
            o += pad(3 * nc3)
            self.quad_start = np.frombuffer(d, "<u4", nc3 + 1, o).astype(np.int64)
            o += 4 * (nc3 + 1)
            self.quad_word, self.quad_code = entries3(o, nq)
            return

        _, V, nb, nc, nt, levels, step, lex_entries, _ = struct.unpack_from("<IIIIIIfII", d, 4)
        assert entries == lex_entries, "table built against another dictionary"
        self.start, self.unk, self.step = V - 2, V - 1, step
        o = 44 if version >= 4 else 40
        self.uni = np.frombuffer(d, np.uint8, V, o).astype(np.float64) * -step
        o += pad(V)
        self.bi_book = np.frombuffer(d, "<f4", levels, o).astype(np.float64)
        self.tri_book = np.frombuffer(d, "<f4", levels, o + 4 * levels).astype(np.float64)
        o += 8 * levels

        self.bi_start = np.frombuffer(d, "<u4", V + 1, o).astype(np.int64)
        o += 4 * (V + 1)
        self.bi_word, self.bi_code = entries3(o, nb)
        o += pad(3 * nb)
        self.ctx_start = np.frombuffer(d, "<u4", V + 1, o).astype(np.int64)
        o += 4 * (V + 1)
        self.ctx_word, _ = entries3(o, nc)
        o += pad(3 * nc)
        self.tri_start = np.frombuffer(d, "<u4", nc + 1, o).astype(np.int64)
        o += 4 * (nc + 1)
        self.tri_word, self.tri_code = entries3(o, nt)

    def id(self, word: str) -> int:
        return self.ids.get(word.replace("’", "'").lower(), self.unk)

    @staticmethod
    def _find(words, lo, hi, w):
        i = lo + int(np.searchsorted(words[lo:hi], w))
        return i if i < hi and words[i] == w else None

    def score(self, word: str, first: int | None, second: int, zeroth: int | None = None) -> float:
        w = self.id(word)
        if self.version == 5:
            return self._score_v5(w, zeroth, first, second)
        if first is not None:
            c = self._find(self.ctx_word, self.ctx_start[first], self.ctx_start[first + 1], second)
            if c is not None:
                t = self._find(self.tri_word, self.tri_start[c], self.tri_start[c + 1], w)
                if t is not None:
                    return float(self.tri_book[self.tri_code[t]])
        b = self._find(self.bi_word, self.bi_start[second], self.bi_start[second + 1], w)
        if b is not None:
            return self.BACKOFF + float(self.bi_book[self.bi_code[b]])
        return 2 * self.BACKOFF + float(self.uni[w])

    def _score_v5(self, w: int, zeroth: int | None, first: int | None, second: int) -> float:
        if w == self.start:
            return NEG
        backoff = 0.0
        if first is not None:
            c2 = self._find(self.ctx_word, self.ctx_start[first], self.ctx_start[first + 1], second)
            if c2 is not None:
                if zeroth is not None:
                    c3 = self._find(self.ctx3_word, self.ctx3_start[c2], self.ctx3_start[c2 + 1], zeroth)
                    if c3 is not None:
                        q_lo, q_hi = self.quad_start[c3], self.quad_start[c3 + 1]
                        q = self._find(self.quad_word, q_lo, q_hi, w)
                        if q is not None:
                            return float(self.quad_book[self.quad_code[q]])
                        if q_lo < q_hi:
                            backoff += float(self.bo3_book[self.bo3_code[c3]])
                t_lo, t_hi = self.tri_start[c2], self.tri_start[c2 + 1]
                t = self._find(self.tri_word, t_lo, t_hi, w)
                if t is not None:
                    return backoff + float(self.tri_book[self.tri_code[t]])
                if t_lo < t_hi:
                    backoff += float(self.bo2_book[self.bo2_code[c2]])
        b_lo, b_hi = self.bi_start[second], self.bi_start[second + 1]
        b = self._find(self.bi_word, b_lo, b_hi, w)
        if b is not None:
            return backoff + float(self.bi_book[self.bi_code[b]])
        if b_lo < b_hi:
            backoff += float(self.bo1_book[self.uni_bo[second]])
        return backoff + float(self.kn_uni[w])

    def context(self, words: list[str]) -> tuple:
        if self.version == 5:
            ids = [self.start] + [self.id(w) for w in words[-3:]]
            ids = ids[-3:]
            if len(ids) == 3:
                return (ids[0], ids[1], ids[2])
            if len(ids) == 2:
                return (None, ids[0], ids[1])
            return (None, None, ids[0])
        ids = [self.start] + [self.id(w) for w in words[-2:]]
        ids = ids[-2:]
        return (ids[0], ids[1]) if len(ids) == 2 else (None, ids[0])


_SENTENCE_END = re.compile(r"[.!?][\"')\]”’]*\s+")
_WORD = re.compile(r"[^\W_]+(?:['’][^\W_]+)*")


def context_words(text: str) -> list[str]:
    """Approximates `SwipeContext.words(before:)`: the current sentence's words (letters, digits,
    inner apostrophes), the last 16."""
    parts = _SENTENCE_END.split(text + " ")
    return [w.replace("’", "'") for w in _WORD.findall(parts[-1])][-16:]


# Worker state (set once per process).
_W: dict = {}


def _init(lexicon: Path, extra_words: list[str], ngram: Path | None, centres: list[tuple[float, float] | None] | None = None):
    _W["main"] = Trie.load(lexicon)
    _W["extra"] = Trie.build(extra_words) if extra_words else None
    _W["ngram"] = NGram(ngram, lexicon) if ngram else None
    _W["template"] = SwipeTemplateGeometry(centres) if centres is not None else None


def _rank(job) -> int:
    index, lp, target, letter_class, context, alpha = job[:6]
    p = job[6] if len(job) > 6 else ENCODER_ONLY
    pts = job[7] if len(job) > 7 else None
    cands = search(_W["main"], lp, letter_class, p)
    if _W["extra"] is not None:
        cands += search(_W["extra"], lp, letter_class, p)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[:SEARCH_LIMIT]
    if _W.get("template") is not None and pts is not None:
        cands = _W["template"].score_candidates(pts, cands)
    if _W["ngram"] is not None and context is not None:
        ctx = _W["ngram"].context(context)
        if len(ctx) == 3:
            zeroth, first, second = ctx
            cands = [(s, f, n, ctc, score + alpha * max(_W["ngram"].score(s, first, second, zeroth), -14.0))
                     for s, f, n, ctc, score in cands]
        else:
            first, second = ctx
            cands = [(s, f, n, ctc, score + alpha * max(_W["ngram"].score(s, first, second), -14.0))
                     for s, f, n, ctc, score in cands]
        cands.sort(key=lambda c: c[4], reverse=True)
    seen = []
    for spelling, *_ in cands:
        k = key(spelling)
        if k is None or k in seen:
            continue
        if k == target:
            return len(seen)
        seen.append(k)
        if len(seen) == RANKS_KEPT:
            break
    return RANKS_KEPT


def load_centres(folder: Path, letters: str) -> list[tuple[float, float] | None]:
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(64, 2)
    mask = np.fromfile(folder / "mask.u8", dtype=np.uint8) > 0
    centres: list[tuple[float, float] | None] = [None] * 26
    for slot, ch in enumerate(letters):
        k = key(ch)
        if k and len(k) == 1 and mask[slot]:
            centres[ord(k) - 97] = (float(keys[slot, 0]), float(keys[slot, 1]))
    return centres


def score_set(name: str, model: str, limit: int | None, workers: int, ngram: Path | None, alpha: float,
              lexicon: Path = LEXICON, params: dict | None = None, swift_parity: bool = False) -> np.ndarray:
    folder = EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    count = min(meta["count"], limit or meta["count"])
    words = (folder / "words.txt").read_text().split("\n")[:count]
    emissions = np.fromfile(folder / f"emissions-{model}.f32", dtype="<f4", count=count * STEPS * CLASSES)
    emissions = emissions.reshape(count, STEPS, CLASSES)
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(meta["letters"]):
        k = key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
    main = Trie.load(lexicon)
    missing = sorted({w for w in words if not main.has(w)})
    contexts = None
    if ngram:
        lines = (folder / "context.txt").read_text().split("\n")[:count]
        contexts = [context_words(line) for line in lines]
    p = dict(params or ENCODER_ONLY)
    p["uses_lookahead"] = swift_parity or p.get("uses_lookahead", False)
    centres = load_centres(folder, meta["letters"]) if swift_parity else None
    points = (
        np.fromfile(folder / "points.f32", dtype="<f4", count=count * 2 * 64).reshape(count, 2, 64)
        if swift_parity else None
    )
    jobs = ((i, emissions[i], key(words[i]), letter_class, contexts[i] if contexts else None, alpha,
             p, points[i] if points is not None else None) for i in range(count))
    with mp.Pool(workers, initializer=_init, initargs=(lexicon, missing, ngram, centres)) as pool:
        ranks = np.array(pool.map(_rank, jobs, chunksize=64), dtype=np.uint8)
    return ranks


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--model", required=True, help="emissions-<MODEL>.f32 in each set's folder")
    parser.add_argument("--checkpoint", type=Path, help="first write emissions-<MODEL>.f32 from this checkpoint")
    parser.add_argument("--device", help="for --checkpoint (default: cuda, mps or cpu)")
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--limit", type=int)
    parser.add_argument("--workers", type=int, default=mp.cpu_count())
    parser.add_argument("--ngram", type=Path, help="score in context with this CNG3 table")
    parser.add_argument("--alpha", type=float, default=0.4)
    parser.add_argument("--swift-parity", action="store_true", help="enable SwipeTemplate + lookaheadLambda (0.0264)")
    parser.add_argument("--mcnemar", help="compare paired top-1 against baseline emissions-<MODEL>.f32")
    parser.add_argument("--compare", action="store_true", help="check against the Swift harness's ranks file")
    args = parser.parse_args()
    if args.checkpoint:
        from .evalset import emit

        emit(args.checkpoint, args.model, args.device, args.sets)
    for name in args.sets:
        started = time.time()
        ranks = score_set(name, args.model, args.limit, args.workers, args.ngram, args.alpha,
                          swift_parity=args.swift_parity)
        n = len(ranks)
        mode = ("ngram+swift" if args.swift_parity else "ngram") if args.ngram else ("iso+swift" if args.swift_parity else "isolated")
        print(f"{name} {args.model} {mode}: {n:,} swipes, top-1 {100 * (ranks == 0).mean():.2f} %, "
              f"top-3 {100 * (ranks < 3).mean():.2f} %, top-10 {100 * (ranks < 10).mean():.2f} % "
              f"({time.time() - started:.0f} s, {args.workers} workers)", flush=True)
        if args.mcnemar:
            base = score_set(name, args.mcnemar, args.limit, args.workers, args.ngram, args.alpha,
                             swift_parity=args.swift_parity)
            wins = int(((ranks == 0) & (base != 0)).sum())
            losses = int(((ranks != 0) & (base == 0)).sum())
            pval = mcnemar_exact(wins, losses)
            print(f"  vs {args.mcnemar}: {wins - losses:+d} net ({wins} won / {losses} lost), McNemar p={pval:.4g}",
                  flush=True)
        if args.compare:
            swift = np.fromfile(EVAL_DIR / name / f"ranks-{args.model}-{'context' if args.ngram else 'isolated'}.u8",
                                dtype=np.uint8)[:n]
            same = (swift == ranks).mean()
            print(f"  vs the Swift harness: same rank on {100 * same:.2f} % of swipes, "
                  f"top-1 {100 * (swift == 0).mean():.2f} % there", flush=True)


if __name__ == "__main__":
    main()
