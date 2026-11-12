"""Error breakdown for the phase 1 comparison: where each model's misses come from.

    uv run python -m cursive_train.errors [--sets swipe1-test ...] [--examples 20]

Reads the per-swipe ranks the Swift harness writes (`data/eval/<set>/ranks-<model>-<mode>.u8`,
0 = top choice, 10 = not in the top 10) next to the exported set (public FUTO data only), and
splits misses by kind (ranked 2–3, 4–10, not in the top 10), by FUTO's distance score (codes
and outliers are likely bad swipes), by word length, and by whether the other model got it.
"""

import argparse
import json
from collections import Counter
from pathlib import Path

import numpy as np

from .data import DISTANCE_CODE
from .evalset import EVAL_DIR

TOP = 10


def load(folder: Path):
    ranks = {}
    for f in sorted(folder.glob("ranks-*.u8")):
        model, mode = f.stem.removeprefix("ranks-").rsplit("-", 1)
        ranks[(model, mode)] = np.fromfile(f, dtype=np.uint8)
    return ranks


def pct(a, b):
    return f"{100 * a / max(b, 1):5.1f} %"


def report(name: str, examples: int):
    folder = EVAL_DIR / name
    ranks = load(folder)
    if not ranks:
        print(f"{name}: no ranks (run the Swift harness)")
        return
    words = (folder / "words.txt").read_text().split("\n")
    n = len(next(iter(ranks.values())))
    words = np.array(words[:n])
    distance = np.fromfile(folder / "distance.f32", dtype="<f4")[:n]
    coded = distance >= DISTANCE_CODE
    real = distance[~coded]
    high = ~coded & (distance > np.percentile(real, 99))
    length = np.array([len(w) for w in words])
    counts = Counter(words.tolist())
    print(f"\n== {name}: {n:,} swipes; distance codes {coded.sum():,}, distance above the 99th percentile {high.sum():,}")
    for (model, mode), r in ranks.items():
        miss = r > 0
        print(f"\n{model} {mode}: top-1 {pct((~miss).sum(), n)}, misses {miss.sum():,}")
        print(f"  ranked 2–3 {pct(((r >= 1) & (r <= 2)).sum(), miss.sum())}, 4–10 {pct(((r >= 3) & (r < TOP)).sum(), miss.sum())}, "
              f"not in top 10 {pct((r == TOP).sum(), miss.sum())}")
        lost = r == TOP
        print(f"  not in top 10: {lost.sum():,}, of which distance-coded {pct((lost & coded).sum(), lost.sum())}, "
              f"distance outliers {pct((lost & high).sum(), lost.sum())} (all swipes: {pct(coded.sum(), n)} / {pct(high.sum(), n)})")
        clean = ~coded & ~high
        print(f"  top-1 on clean swipes (no code, distance ≤ 99th pct): {pct(((r == 0) & clean).sum(), clean.sum())}")
        bands = [(1, 2), (3, 4), (5, 6), (7, 8), (9, 11), (12, 99)]
        print("  top-1 by length: " + ", ".join(
            f"{lo}–{hi if hi < 99 else '+'}: {pct(((r == 0) & (length >= lo) & (length <= hi)).sum(), ((length >= lo) & (length <= hi)).sum())}"
            for lo, hi in bands))
    keys = list(ranks)
    for mode in ("isolated", "context"):
        pair = [k for k in keys if k[1] == mode]
        if len(pair) == 2:
            (ma, _), (mb, _) = pair
            a, b = ranks[pair[0]] > 0, ranks[pair[1]] > 0
            print(f"\n{mode}: both miss {a.sum() and (a & b).sum():,}, only {ma} misses {(a & ~b).sum():,}, only {mb} misses {(~a & b).sum():,}")
            both_lost = (ranks[pair[0]] == TOP) & (ranks[pair[1]] == TOP)
            print(f"  both lose the word (not in top 10): {both_lost.sum():,}, of which distance-coded or outliers "
                  f"{pct((both_lost & (coded | high)).sum(), both_lost.sum())}")
            if examples:
                idx = np.flatnonzero(both_lost & ~coded & ~high)[:examples]
                print("  examples (clean swipes both lose): " + ", ".join(words[idx]))
    common = {w for w, _ in counts.most_common(50)}
    for (model, mode), r in ranks.items():
        if mode == "isolated":
            misses = Counter(words[r > 0].tolist())
            print(f"\n{model}: most-missed words (misses / swipes): " + ", ".join(
                f"{w} {c}/{counts[w]}" for w, c in misses.most_common(12)))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--examples", type=int, default=20)
    args = parser.parse_args()
    for name in args.sets:
        report(name, args.examples)


if __name__ == "__main__":
    main()
