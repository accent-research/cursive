"""Synthetic swipes for confusable pairs (data source 2 of the look-alike work, design-notes
item 23, 2026-11-18). Words the search confuses on the swipe alone (`pairs`), generated as
swipes of both words on QWERTY, so the encoder sees more of
exactly the shapes it mixes up. Public FUTO data only: the confusions come from candidates
mined on training swipes (`rerank mine`, `data/rerank/train-multilayout.npz`), never the
test sets.

    uv run python -m cursive_train.synth calibrate        # fit the path model to real swipes
    uv run python -m cursive_train.synth build [--pairs 20000 --per-word 4]

Path model: one target per letter (doubled letters once) at the key centre plus Gaussian noise
(σ key widths, more at the ends); interior targets pulled towards their neighbours by κ
(corner cutting); a Catmull-Rom curve through them, walked with a minimum-jerk profile per
segment whose duration follows Fitts' law (a + b·log2(1 + D/W)); sampled at 60 Hz and
resampled like real swipes (`data.resample`). `calibrate` grid-searches σ, κ and a/b so that
the synthetic swipes stray from the key-centre path as much as real ones do (mean and 90th
percentile distance, start and end offsets, spacing of the 64 points). `build`
writes `data/cache/synth-confusable.npz` in the cache format, so a training config can use
`{"source": "synth-confusable"}`.
"""

import argparse
import json
import time
import zlib
from collections import Counter, defaultdict

import numpy as np

from .data import LANGUAGES, POINTS, RESAMPLE_HZ, resample, word_to_label
from .layouts import LAYOUT_NAMES, Layout, load_all
from .paths import CACHE_DIR, DATA_DIR

MINED = DATA_DIR / "rerank" / "train-multilayout.npz"
PARAMS = DATA_DIR / "synth" / "params.json"
SOURCE = "synth-confusable"
# QWERTY only: KASROZ and ClearFlow are left out of training on purpose (they test layouts the
# encoder has never seen), so synthetic swipes on them would blur that test.
LAYOUTS = ("qwerty",)
ALPHA = 0.4  # the context weight the candidates were mined with


def key_width(layout: Layout) -> float:
    return float(np.median(layout.keys[:, 2])) * 2


def centres(word: str, layout: Layout) -> np.ndarray | None:
    index = layout.index()
    if any(ch not in index for ch in word):
        return None
    letters = [ch for i, ch in enumerate(word) if i == 0 or ch != word[i - 1]]
    return layout.keys[[index[ch] for ch in letters], :2].astype(np.float64)


# MARK: - Measuring a path against its word


def _polyline_distance(points: np.ndarray, poly: np.ndarray) -> np.ndarray:
    if len(poly) == 1:
        return np.linalg.norm(points - poly[0], axis=1)
    a, b = poly[:-1], poly[1:]
    ab = b - a
    denom = np.maximum((ab ** 2).sum(1), 1e-12)
    ap = points[:, None, :] - a[None]
    t = np.clip((ap * ab[None]).sum(2) / denom[None], 0, 1)
    closest = a[None] + t[..., None] * ab[None]
    return np.linalg.norm(points[:, None, :] - closest, axis=2).min(1)


def features(points: np.ndarray, poly: np.ndarray, width: float) -> np.ndarray:
    """Mean and 90th-percentile distance from the key-centre path, start and end offsets (key
    widths), and the spread of the 64 points' spacing (coefficient of variation)."""
    d = _polyline_distance(points, poly) / width
    steps = np.linalg.norm(np.diff(points, axis=0), axis=1)
    cv = steps.std() / max(steps.mean(), 1e-9)
    return np.array([d.mean(), np.percentile(d, 90), np.linalg.norm(points[0] - poly[0]) / width,
                     np.linalg.norm(points[-1] - poly[-1]) / width, cv])


# MARK: - The path model


def generate(poly: np.ndarray, width: float, p: dict, rng: np.random.Generator) -> np.ndarray:
    """One synthetic swipe through `poly` (key centres), [POINTS, 2]."""
    n = len(poly)
    noise = rng.normal(0, p["sigma"] * width, size=(n, 2))
    noise[[0, -1]] *= p["ends"]
    targets = poly + noise
    if n > 2 and p["kappa"] > 0:
        smooth = targets.copy()
        smooth[1:-1] = (1 - p["kappa"]) * targets[1:-1] + p["kappa"] * (targets[:-2] + 2 * targets[1:-1] + targets[2:]) / 4
        targets = smooth
    if n == 1:  # a one-letter word: a short wiggle on the key
        targets = np.vstack([targets, targets + rng.normal(0, 0.15 * width, 2)])
        n = 2
    ext = np.vstack([2 * targets[0] - targets[1], targets, 2 * targets[-1] - targets[-2]])
    xs, ts, t0 = [], [], 0.0
    for i in range(n - 1):
        p0, p1, p2, p3 = ext[i], ext[i + 1], ext[i + 2], ext[i + 3]
        dist = np.linalg.norm(p2 - p1) / width
        duration = (p["a"] + p["b"] * np.log2(1 + dist)) * rng.uniform(0.8, 1.25)
        steps = max(2, int(np.ceil(duration * RESAMPLE_HZ * 2)))
        tau = np.linspace(0, 1, steps, endpoint=i == n - 2)
        s = 10 * tau ** 3 - 15 * tau ** 4 + 6 * tau ** 5  # minimum jerk
        s2, s3 = s ** 2, s ** 3
        seg = 0.5 * ((2 * p1) + (-p0 + p2) * s[:, None] + (2 * p0 - 5 * p1 + 4 * p2 - p3) * s2[:, None]
                     + (-p0 + 3 * p1 - 3 * p2 + p3) * s3[:, None])
        xs.append(seg)
        ts.append(t0 + tau * duration)
        t0 += duration
    xy = np.vstack(xs) + rng.normal(0, p["jitter"] * width, size=(sum(map(len, xs)), 2))
    return resample(np.concatenate(ts) * 1000, xy).astype(np.float32)  # ms, like the dataset


# MARK: - Calibration


def calibrate(args):
    d = np.load(MINED)
    layouts = load_all()
    rng = np.random.default_rng(0)
    grid = [dict(sigma=s, kappa=k, a=a, b=0.08, ends=e, jitter=0.01)
            for s in (0.35, 0.45, 0.55, 0.65) for k in (0.6, 0.8, 1.0)
            for a in (0.02, 0.04, 0.06) for e in (0.8, 1.0, 1.2)]
    params = {}
    for name in LAYOUTS:
        layout, width = layouts[name], key_width(layouts[name])
        rows = np.flatnonzero(d["layout"] == LAYOUT_NAMES.index(name))
        rows = rng.choice(rows, size=min(args.samples, len(rows)), replace=False)
        real, polys = [], []
        for i in rows:
            poly = centres(str(d["words"][i]), layout)
            if poly is None:
                continue
            polys.append(poly)
            real.append(features(d["points"][i].T.astype(np.float64), poly, width))
        real = np.array(real)
        target, scale = np.median(real, 0), real.std(0)
        best = None
        for p in grid:
            synth = np.array([features(generate(poly, width, p, rng), poly, width) for poly in polys[:400]])
            loss = float((((np.median(synth, 0) - target) / scale) ** 2).sum())
            if best is None or loss < best[0]:
                best = (loss, p, np.median(synth, 0))
        loss, p, got = best
        params[name] = p
        names = ("mean", "p90", "start", "end", "spacing cv")
        print(f"{name}: {len(real):,} real swipes; σ {p['sigma']} κ {p['kappa']} a {p['a']} ends ×{p['ends']} (loss {loss:.3f})")
        print("  real  " + ", ".join(f"{n} {v:.3f}" for n, v in zip(names, target)))
        print("  synth " + ", ".join(f"{n} {v:.3f}" for n, v in zip(names, got)))
    PARAMS.parent.mkdir(parents=True, exist_ok=True)
    PARAMS.write_text(json.dumps(params, indent=1) + "\n")
    print(f"wrote {PARAMS.relative_to(DATA_DIR.parent)}")


# MARK: - Confusable pairs and the cache


def confusable_pairs(within: float) -> dict[str, Counter]:
    """Per layout, unordered word pairs whose swipe scores (the context term taken out) came
    within `within` of each other, or the wrong way round, on a training swipe."""
    d = np.load(MINED)
    pairs: dict[str, Counter] = defaultdict(Counter)
    for word, raw, lay in zip(d["words"], d["candidates"], d["layout"]):
        cands = json.loads(raw)
        swipe = {k: s - ALPHA * lm for k, s, lm in cands}
        truth = swipe.get(str(word))
        if truth is None:
            continue
        for k, s in swipe.items():
            if k != word and s >= truth - within:
                pairs[LAYOUT_NAMES[lay]][tuple(sorted((str(word), k)))] += 1
    return pairs


def build(args):
    params = json.loads(PARAMS.read_text())
    layouts = load_all()
    rng = np.random.default_rng(args.seed)
    start = time.time()
    pairs = confusable_pairs(args.within)
    out = {"points": [], "labels": [], "layout": [], "words": []}
    for name in LAYOUTS:
        layout, width, p = layouts[name], key_width(layouts[name]), params[name]
        top = pairs[name].most_common(args.pairs)
        words = sorted({w for pair, _ in top for w in pair})
        index = layout.index()
        made = 0
        for word in words:
            poly, label = centres(word, layout), word_to_label(word, index)
            if poly is None or not label:
                continue
            for _ in range(args.per_word):
                out["points"].append(generate(poly, width, p, rng))
                out["labels"].append(label)
                out["layout"].append(LAYOUT_NAMES.index(name))
                out["words"].append(word)
                made += 1
        print(f"{name}: {len(pairs[name]):,} confusable pairs, top {len(top):,} "
              f"(seen {sum(c for _, c in top):,} times), {len(words):,} words, {made:,} swipes")
    labels = out["labels"]
    offsets = np.zeros(len(labels) + 1, dtype=np.int64)
    offsets[1:] = np.cumsum([len(lab) for lab in labels])
    n = len(labels)
    dest = CACHE_DIR / f"{SOURCE}.npz"
    np.savez(
        dest,
        points=np.stack(out["points"]).astype(np.float32),
        labels=np.fromiter((c for lab in labels for c in lab), dtype=np.uint8, count=int(offsets[-1])),
        label_offsets=offsets,
        layout=np.array(out["layout"], dtype=np.uint8),
        language=np.full(n, LANGUAGES.index("en"), dtype=np.uint8),
        distance=np.zeros(n, dtype=np.float32),
        session=np.full(n, zlib.crc32(SOURCE.encode()), dtype=np.uint32),
        words=np.frombuffer("\n".join(out["words"]).encode(), dtype=np.uint8),
        context=np.frombuffer("\n".join([""] * n).encode(), dtype=np.uint8),
    )
    print(f"{dest.relative_to(DATA_DIR.parent)}: {n:,} swipes, {time.time() - start:.0f} s")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("calibrate")
    c.add_argument("--samples", type=int, default=2000, help="real swipes per layout")
    b = sub.add_parser("build")
    b.add_argument("--pairs", type=int, default=20000, help="QWERTY pairs (most often confused first)")
    b.add_argument("--per-word", type=int, default=4)
    b.add_argument("--within", type=float, default=1.0)
    b.add_argument("--seed", type=int, default=0)
    args = parser.parse_args()
    {"calibrate": calibrate, "build": build}[args.cmd](args)


if __name__ == "__main__":
    main()
