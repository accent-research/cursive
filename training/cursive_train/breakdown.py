"""Why the shipped setup still misreads swipes: each miss sorted into one kind (2026-11-26; user:
"exploring possible ways to decrease error at the expense of larger models"; measure first).

    uv run python -m cursive_train.breakdown runs/lm-256x4/<time>/best.pt [--sets swipe1-test kasroz clearflow]

Public FUTO data only (`data/eval/<set>/`). Each swipe is ranked as `lm_eval swipes` does at the
shipped blend (the multilayout encoder, the n-gram table, our context model at 0.7; the keyboard's
template term isn't in the Python port). A miss is one kind, the first that applies:
- **same shape**: the chosen word and the target have the same keys once doubled letters are
  merged ("of"/"off"); no swipe can tell them apart.
- **look-alike paths**: their ideal paths (through key centres, 32 points by arc length) are within
  `LOOK_ALIKE` key widths on average; a swipe barely tells them apart.
- **bad swipe**: the swipe is closer to the chosen word's ideal path than to the target's by
  `CLOSER` key widths or more, or FUTO's distance field marks it (a code or ≥ `FAR`); likely the
  person swiped something else, or sloppily.
- **ranked 2–3** / **ranked 4–16** / **not found**: the swipe fits the target; the search found it
  but ranked it lower, or never found it. Split by whether the encoder alone (no context) had it
  first, i.e. context pushed it down.
"""

import argparse
import json
import multiprocessing as mp
import time
from collections import Counter
from pathlib import Path

import numpy as np

from . import beamsearch as bs
from . import lm_eval as le

WEIGHT = 0.7
ALPHA = 0.4
LOOK_ALIKE = 0.25
CLOSER = 0.25
FAR = 100000


def resample(points: np.ndarray, count: int = 32) -> np.ndarray:
    seg = np.hypot(*np.diff(points, axis=0).T)
    cum = np.concatenate([[0], np.cumsum(seg)])
    if cum[-1] <= 0:
        return np.repeat(points[:1], count, axis=0)
    t = np.linspace(0, cum[-1], count)
    return np.stack([np.interp(t, cum, points[:, 0]), np.interp(t, cum, points[:, 1])], axis=1)


def collapse(word: str) -> str:
    return "".join(c for i, c in enumerate(word) if i == 0 or c != word[i - 1])


def _rank(job):
    lp, target, letter_class, context = job
    cands = bs.search(bs._W["main"], lp, letter_class, bs.ENCODER_ONLY)
    if bs._W["extra"] is not None:
        cands += bs.search(bs._W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    encoder_first = bool(cands) and bs.key(cands[0][0]) == target
    first, second = bs._W["ngram"].context(context)
    scorer = le._W["scorer"]
    scored = []
    for s, _, _, _, score in cands:
        n = max(bs._W["ngram"].score(s, first, second), le.FLOOR)
        ours = scorer.score(context, s) if context else None
        scored.append((score + ALPHA * le.blend(n, ours, WEIGHT), bs.key(s)))
    scored.sort(reverse=True)
    keys = [k for _, k in scored]
    rank = keys.index(target) if target in keys else -1
    return rank, (keys[0] if keys else ""), encoder_first


def report(checkpoint: Path, name: str, workers: int, examples: int):
    folder = bs.EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    count = meta["count"]
    words = (folder / "words.txt").read_text().split("\n")[:count]
    em = np.fromfile(folder / "emissions-multilayout.f32", dtype="<f4", count=count * bs.STEPS * bs.CLASSES)
    em = em.reshape(count, bs.STEPS, bs.CLASSES)
    points = np.fromfile(folder / "points.f32", dtype="<f4").reshape(count, 2, 64).transpose(0, 2, 1)
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(64, 2)
    distance = np.fromfile(folder / "distance.f32", dtype="<f4")[:count]
    letter_class: list[int | None] = [None] * 26
    centre: dict[str, np.ndarray] = {}
    for slot, ch in enumerate(meta["letters"]):
        k = bs.key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
            centre[k] = keys[slot]
    pts = np.array(list(centre.values()))
    gaps = np.hypot(*(pts[:, None, :] - pts[None, :, :]).transpose(2, 0, 1))
    np.fill_diagonal(gaps, np.inf)
    key_width = float(np.median(gaps.min(axis=1)))

    def ideal(word: str):
        p = [centre[c] for c in word if c in centre]
        return resample(np.array(p)) if p else None

    def apart(a, b):
        return float(np.mean(np.hypot(*(a - b).T))) / key_width

    main = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main.has(w)})
    contexts = [bs.context_words(line) for line in (folder / "context.txt").read_text().split("\n")[:count]]
    jobs = ((em[i], bs.key(words[i]), letter_class, contexts[i]) for i in range(count))
    started = time.time()
    with mp.Pool(workers, initializer=le._init, initargs=(checkpoint, bs.LEXICON, missing)) as pool:
        results = pool.map(_rank, jobs, chunksize=64)

    kinds: Counter = Counter()
    pairs: dict[str, Counter] = {}
    for i, (rank, top, encoder_first) in enumerate(results):
        if rank == 0:
            continue
        target = bs.key(words[i])
        swipe = resample(points[i].astype(np.float64))
        it, ip = ideal(target), (ideal(top) if top else None)
        if top and collapse(top) == collapse(target):
            kind = "same shape"
        elif it is not None and ip is not None and apart(it, ip) < LOOK_ALIKE:
            kind = "look-alike paths"
        elif distance[i] >= FAR or (it is not None and ip is not None
                                    and apart(swipe, it) - apart(swipe, ip) >= CLOSER):
            kind = "bad swipe"
        else:
            band = "ranked 2–3" if 1 <= rank <= 2 else "ranked 4–16" if rank > 2 else "not found"
            kind = band + (" (encoder alone had it first)" if encoder_first else "")
        kinds[kind] += 1
        pairs.setdefault(kind, Counter())[f"{target}→{top or '∅'}"] += 1

    misses = sum(kinds.values())
    print(f"\n{name}: {count} swipes, {misses} misses ({100 * misses / count:.2f} %), {time.time() - started:.0f} s; "
          f"key width {key_width:.3f}")
    for kind, n in kinds.most_common():
        top_pairs = ", ".join(f"{p} {c}" for p, c in pairs[kind].most_common(examples))
        print(f"  {kind:45s} {n:5d}  {100 * n / count:5.2f} % of swipes  {100 * n / misses:5.1f} % of misses")
        if examples:
            print(f"      e.g. {top_pairs}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--examples", type=int, default=8)
    args = parser.parse_args()
    for name in args.sets:
        report(args.checkpoint.resolve(), name, args.workers, args.examples)


if __name__ == "__main__":
    main()
