"""Decoding swipes in pairs, second half (design-notes item 23): do details of the swipes
themselves, beyond the encoder's letter scores, tell look-alike words and pairs apart?

    uv run python -m cursive_train.pairdetails [--sets swipe1-test kasroz clearflow] [--fit swipe1-dev]

Public FUTO data only. The encoder sees each swipe resampled evenly in time (shape and relative
speed), not how long it took. Extra evidence per candidate word, all cheap enough for the keyboard:
- `loc`: SHARK2-style template distance, the mean distance between the path and the candidate's
  ideal path through its key centres (both resampled by arc length), in key widths;
- `start`, `end`: distance from the path's first / last point to the word's first / last key;
- `dur`, `dur2`: the swipe's log duration against the candidate's ideal path length, minus the
  typist's own usual log(duration / ideal length) (leave-one-out over the session's other
  swipes, as the keyboard would learn from kept words), and its square.
Weights are fitted on `--fit` (softmax over each swipe's candidates, the encoder's score fixed at
weight 1) and reported on the test sets: single words in context, and pair decoding (`pairs.py`)
with the same scores. Also a diagnosis of today's first-word misses: did the swipe score or the
language model put the wrong word first?
"""

import argparse
import json
import multiprocessing as mp
from collections import defaultdict
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from .evalset import EVAL_DIR, SETS
from .pairs import FLOOR, NGRAM, find_pairs
from .paths import DATA_DIR

RAW = {"swipe1-test": "test.jsonl", "swipe1-dev": "dev.jsonl", "kasroz": "swipe-5/swipe5.jsonl",
       "clearflow": "swipe-5/swipe5.jsonl"}
FEATURES = ["lm", "loc", "start", "end", "dur", "dur2"]
MARGINS = [0.5, 1.0, 2.0]
TEMPLATE = 32

_W: dict = {}


# MARK: - Raw timing, aligned with the evaluation set


def raw_timing(name: str, words: list[str], contexts: list[str]) -> tuple[np.ndarray, np.ndarray]:
    """[N] log duration (s) and [N] session index per evaluation swipe, by walking the raw
    file in order and matching (letters, context)."""
    from .data import _context

    path = DATA_DIR / "swipe.futo.org" / RAW[name]
    dur = np.full(len(words), np.nan)
    sess = np.full(len(words), -1, dtype=np.int64)
    sessions: dict[str, int] = {}
    j = 0
    with path.open(encoding="utf-8") as f:
        for line in f:
            if j == len(words):
                break
            r = json.loads(line)
            pts = r.get("data") or []
            if len(pts) < 2 or r.get("dual_finger"):
                continue
            if _context(r) != contexts[j] or "".join(c for c in r["word"].lower() if "a" <= c <= "z") != words[j]:
                continue
            dur[j] = np.log(max(pts[-1]["t"] - pts[0]["t"], 1) / 1000)
            sess[j] = sessions.setdefault(r["session"], len(sessions))
            j += 1
    print(f"  timing matched for {j:,} of {len(words):,} swipes", flush=True)
    return dur, sess


# MARK: - Geometry


def arc_resample(poly: np.ndarray, n: int) -> np.ndarray:
    if len(poly) == 1:
        return np.repeat(poly, n, axis=0)
    seg = np.linalg.norm(np.diff(poly, axis=0), axis=1)
    cum = np.concatenate([[0], np.cumsum(seg)])
    if cum[-1] == 0:
        return np.repeat(poly[:1], n, axis=0)
    at = np.linspace(0, cum[-1], n)
    return np.stack([np.interp(at, cum, poly[:, 0]), np.interp(at, cum, poly[:, 1])], axis=1)


def ideal_path(key: str, centres: dict[str, np.ndarray]) -> np.ndarray | None:
    pts = []
    for ch in key:
        c = centres.get(ch)
        if c is None:
            return None
        if not pts or not np.array_equal(pts[-1], c):
            pts.append(c)
    return np.array(pts) if pts else None


def geometry(path: np.ndarray, key: str, centres: dict[str, np.ndarray], unit: float):
    """(loc, start, end, log ideal length) for one candidate, distances in key widths."""
    ideal = ideal_path(key, centres)
    if ideal is None:
        return None
    a, b = arc_resample(path, TEMPLATE), arc_resample(ideal, TEMPLATE)
    loc = float(np.linalg.norm(a - b, axis=1).mean()) / unit
    start = float(np.linalg.norm(path[0] - ideal[0])) / unit
    end = float(np.linalg.norm(path[-1] - ideal[-1])) / unit
    length = float(np.linalg.norm(np.diff(ideal, axis=0), axis=1).sum()) / unit if len(ideal) > 1 else 0.0
    return loc, start, end, np.log(length + 1.0)


# MARK: - Candidates


def _init(lexicon: Path, extra: list[str], ngram: Path, centres, unit):
    _W["main"] = bs.Trie.load(lexicon)
    _W["extra"] = bs.Trie.build(extra) if extra else None
    _W["ngram"] = bs.NGram(ngram, lexicon)
    _W["centres"], _W["unit"] = centres, unit


def _lm(word: str, context: list[str]) -> float:
    first, second = _W["ngram"].context(context)
    return max(_W["ngram"].score(word, first, second), FLOOR)


def _candidates(job):
    """Per distinct key, best spelling first: (spelling, key, enc score, lm, loc, start, end, log ideal length)."""
    lp, letter_class, path, before = job
    cands = bs.search(_W["main"], lp, letter_class, bs.ENCODER_ONLY)
    if _W["extra"] is not None:
        cands += bs.search(_W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    out, seen = [], set()
    for spelling, *_, score in cands[: bs.SEARCH_LIMIT]:
        k = bs.key(spelling)
        if not k or k in seen:
            continue
        g = geometry(path, k, _W["centres"], _W["unit"])
        if g is None:
            continue
        seen.add(k)
        out.append((spelling, k, float(score), _lm(spelling, before), *g))
    return out


def _pair_lms(job):
    """LM of each of swipe j's candidates after each of swipe i's: [len(ci), len(cj)]."""
    ci, cj, before = job
    return [[_lm(b, before + [a]) for b in cj] for a in ci]


def load_set(name: str, model: str, workers: int, ngram: Path):
    folder = EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    n = meta["count"]
    words = (folder / "words.txt").read_text().split("\n")[:n]
    contexts = (folder / "context.txt").read_text().split("\n")[:n]
    em = np.fromfile(folder / f"emissions-{model}.f32", dtype="<f4").reshape(n, bs.STEPS, bs.CLASSES)
    points = np.fromfile(folder / "points.f32", dtype="<f4").reshape(n, 2, 64).transpose(0, 2, 1)
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(-1, 2)
    letters = meta["letters"]
    centres = {}
    for slot, ch in enumerate(letters):
        k = bs.key(ch)
        if k and len(k) == 1:
            centres[k] = keys[slot].astype(np.float64)
    c = np.array(list(centres.values()))
    d = np.linalg.norm(c[:, None] - c[None], axis=2)
    np.fill_diagonal(d, np.inf)
    unit = float(np.median(d.min(axis=1)))
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(letters):
        k = bs.key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
    main_trie = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main_trie.has(w)})
    print(f"{name}: {n:,} swipes", flush=True)
    dur, sess = raw_timing(name, words, contexts)
    befores = [bs.context_words(t) for t in contexts]
    pool = mp.Pool(workers, initializer=_init, initargs=(bs.LEXICON, missing, ngram, centres, unit))
    cands = pool.map(_candidates, ((em[i], letter_class, points[i].astype(np.float64), befores[i]) for i in range(n)),
                     chunksize=64)
    return {"name": name, "words": words, "contexts": contexts, "befores": befores, "cands": cands,
            "dur": dur, "sess": sess, "pool": pool}


def feature_rows(data) -> list[np.ndarray]:
    """Per swipe, [candidates, 1 + len(FEATURES)]: enc score, then FEATURES."""
    dur, sess, words, cands = data["dur"], data["sess"], data["words"], data["cands"]
    # The typist's usual log(duration) − log ideal length, from the truth of their other swipes.
    resid = np.full(len(words), np.nan)
    for i, c in enumerate(cands):
        for spelling, k, *_rest in c:
            if k == words[i] and np.isfinite(dur[i]):
                resid[i] = dur[i] - _rest[-1]
    total, count = defaultdict(float), defaultdict(int)
    for i in range(len(words)):
        if np.isfinite(resid[i]) and sess[i] >= 0:
            total[sess[i]] += resid[i]
            count[sess[i]] += 1
    glob = np.nanmean(resid)
    rows = []
    for i, c in enumerate(cands):
        s = sess[i]
        t, m = total.get(s, 0.0), count.get(s, 0)
        if np.isfinite(resid[i]):
            t, m = t - resid[i], m - 1
        usual = t / m if m >= 3 else glob
        r = []
        for _, _, enc, lm, loc, start, end, loglen in c:
            dr = (dur[i] - loglen - usual) if np.isfinite(dur[i]) else 0.0
            r.append([enc, lm, loc, start, end, dr, dr * dr])
        rows.append(np.array(r, dtype=np.float64).reshape(-1, 1 + len(FEATURES)))
    return rows


# MARK: - Fitting and scoring


def fit(rows, truth_idx, use: list[str], alpha: float) -> np.ndarray:
    """Weights for FEATURES (zero where unused), encoder fixed at 1, by softmax cross-entropy."""
    sel = [i for i, t in enumerate(truth_idx) if t is not None and len(rows[i]) > 1]
    k = max(len(rows[i]) for i in sel)
    X = np.zeros((len(sel), k, len(FEATURES) + 1))
    mask = np.zeros((len(sel), k), dtype=bool)
    y = np.zeros(len(sel), dtype=np.int64)
    for n, i in enumerate(sel):
        X[n, : len(rows[i])] = rows[i]
        mask[n, : len(rows[i])] = True
        y[n] = truth_idx[i]
    on = torch.tensor([1.0 if f in use else 0.0 for f in FEATURES], dtype=torch.float64)
    # Without "lm" in use, the language model keeps the keyboard's α (only the details are fitted).
    fixed = torch.zeros(len(FEATURES), dtype=torch.float64)
    if "lm" not in use:
        fixed[0] = alpha
    w = torch.zeros(len(FEATURES), dtype=torch.float64)
    w[0] = alpha
    w.requires_grad_(True)
    Xt, Mt, yt = torch.tensor(X), torch.tensor(mask), torch.tensor(y)
    opt = torch.optim.LBFGS([w], max_iter=200, line_search_fn="strong_wolfe")

    def closure():
        opt.zero_grad()
        s = Xt[..., 0] + (Xt[..., 1:] * (w * on + fixed)).sum(-1)
        s = s.masked_fill(~Mt, -1e9)
        loss = torch.nn.functional.cross_entropy(s, yt)
        loss.backward()
        return loss

    opt.step(closure)
    return (w * on + fixed).detach().numpy()


def scores(rows, w: np.ndarray) -> list[np.ndarray]:
    """Swipe-only part (enc + features but lm) and the lm column, per swipe."""
    return [(r[:, 0] + r[:, 2:] @ w[1:], r[:, 1]) for r in rows]


def truth_index(cands, words) -> list[int | None]:
    out = []
    for c, w in zip(cands, words):
        idx = next((n for n, x in enumerate(c) if x[1] == w), None)
        out.append(idx)
    return out


def evaluate(data, rows, weights: dict[str, np.ndarray]):
    words, cands, befores = data["words"], data["cands"], data["befores"]
    truth = truth_index(cands, words)
    n = len(words)
    print(f"  single words in context, top-1 over {n:,} swipes (truth among candidates "
          f"{100 * np.mean([t is not None for t in truth]):.2f} %):")
    for label, w in weights.items():
        top = [int(np.argmax(sw + w[0] * lm)) if len(sw) else None for sw, lm in scores(rows, w)]
        acc = np.mean([t is not None and t == truth[i] for i, t in enumerate(top)])
        print(f"    {label:<28} {100 * acc:.2f} %", flush=True)
    # Pairs.
    idx = [i for i in find_pairs(data["contexts"], words) if cands[i] and cands[i + 1]]
    jobs = (([c[0] for c in cands[i]], [c[0] for c in cands[i + 1]], befores[i]) for i in idx)
    pair_lms = data["pool"].map(_pair_lms, jobs, chunksize=16)
    print(f"  pairs ({len(idx):,}): first word today → in pairs, at margins {MARGINS}:")
    for label, w in weights.items():
        sc = scores(rows, w)
        base1 = base2 = 0
        rev = {m: [0, 0, 0, 0] for m in MARGINS}  # correct, fixed, broken, revised
        for i, plm in zip(idx, pair_lms):
            swi, lmi = sc[i]
            swj, _ = sc[i + 1]
            plm = np.array(plm)
            first = swi + w[0] * lmi
            w1 = int(np.argmax(first))
            joint = first[:, None] + swj[None, :] + w[0] * plm
            best_a, best_b = np.unravel_index(int(np.argmax(joint)), joint.shape)
            keep_b = int(np.argmax(joint[w1]))
            gain = joint[best_a, best_b] - joint[w1, keep_b]
            t1 = words[i]
            k = lambda a: cands[i][a][1]  # noqa: E731
            base1 += k(w1) == t1
            base2 += cands[i + 1][keep_b][1] == words[i + 1]
            for m in MARGINS:
                r = best_a != w1 and gain > m
                a = best_a if r else w1
                rev[m][0] += k(a) == t1
                if r:
                    rev[m][3] += 1
                    rev[m][1] += k(best_a) == t1 and k(w1) != t1
                    rev[m][2] += k(w1) == t1 and k(best_a) != t1
        line = "  ".join(f"{m}: {100 * rev[m][0] / len(idx):.2f} ({rev[m][3]} revised, {rev[m][1]} fixed, {rev[m][2]} broken)"
                         for m in MARGINS)
        print(f"    {label:<28} today {100 * base1 / len(idx):.2f} %; {line}", flush=True)
    # Diagnosis of today's first-word misses (default weights).
    w = weights["today (α 0.4)"]
    sc = scores(rows, w)
    by_swipe = by_lm = absent = 0
    for i in idx:
        swi, lmi = sc[i]
        w1 = int(np.argmax(swi + w[0] * lmi))
        t = truth[i]
        if cands[i][w1][1] == words[i]:
            continue
        if t is None:
            absent += 1
        elif swi[t] < swi[w1]:
            by_swipe += 1
        else:
            by_lm += 1
    print(f"  today's first-word misses: {by_swipe + by_lm + absent:,}; the swipe score preferred the wrong word "
          f"{by_swipe:,}, only the language model did {by_lm:,}, truth not among the candidates {absent:,}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--model", default="multilayout")
    parser.add_argument("--fit", default="swipe1-dev")
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--workers", type=int, default=mp.cpu_count())
    parser.add_argument("--ngram", type=Path, default=NGRAM)
    parser.add_argument("--alpha", type=float, default=0.4)
    args = parser.parse_args()
    assert args.fit in SETS
    dev = load_set(args.fit, args.model, args.workers, args.ngram)
    dev_rows = feature_rows(dev)
    dev_truth = truth_index(dev["cands"], dev["words"])
    weights = {"today (α 0.4)": np.array([args.alpha] + [0.0] * (len(FEATURES) - 1))}
    for label, use in [("α refit", ["lm"]), ("+ template (loc, start, end)", ["lm", "loc", "start", "end"]),
                       ("+ duration", ["lm", "dur", "dur2"]), ("+ template + duration", FEATURES),
                       ("α 0.4 + template", ["loc", "start", "end"]), ("α 0.4 + duration", ["dur", "dur2"]),
                       ("α 0.4 + template + duration", ["loc", "start", "end", "dur", "dur2"])]:
        weights[label] = fit(dev_rows, dev_truth, use, args.alpha)
        print(f"  fitted {label}: " + ", ".join(f"{f} {v:+.3f}" for f, v in zip(FEATURES, weights[label]) if v), flush=True)
    dev["pool"].close()
    for name in args.sets:
        data = load_set(name, args.model, args.workers, args.ngram)
        evaluate(data, feature_rows(data), weights)
        data["pool"].close()


if __name__ == "__main__":
    main()
