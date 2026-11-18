"""Decoding swipes in pairs (design-notes item 23): does scoring two consecutive swipes together,
with the n-gram model linking them, change the first word, and does that help?

    uv run python -m cursive_train.pairs [--sets swipe1-test kasroz clearflow] [--limit N] [--workers 8]

Public FUTO data only (the evaluation sets in `data/eval/`, with `emissions-<model>.f32`). Pairs
are consecutive swipes of one prompt sentence: swipe j's context is swipe i's plus i's word
(a skipped word in between, e.g. a one-letter word, breaks the pair).

For each pair, as the keyboard runs today:
- first word w1 = the best candidate of swipe i in context (the sentence before it);
- second word w2 = the best candidate of swipe j with w1 (what was inserted) as the word before.
Pair decoding: every pair (a, b) of swipe i's and swipe j's candidates gets
    J(a, b) = enc_i(a) + α·LM(a | before) + enc_j(b) + α·LM(b | before, a)
and the first word is revised to a* when the best pair (a*, b*) has a* ≠ w1 and beats the best
pair keeping w1 by more than a margin (swept). Words are compared by key, as the harness does.
Prints aggregate accuracy for both words, how often the first word changes (fixed / broken /
wrong to wrong), per margin; `--examples N` prints some revisions (public prompt text).
"""

import argparse
import json
import multiprocessing as mp
import time
from pathlib import Path

import numpy as np

from . import beamsearch as bs
from .evalset import EVAL_DIR
from .paths import TRAINING_DIR

NGRAM = TRAINING_DIR.parent / "CursiveKeyboard" / "Lexicon" / "en-US.ngram"
FLOOR = -14.0
MARGINS = [0.0, 0.5, 1.0, 2.0, 3.0, 4.0, 6.0]

_W: dict = {}


def _init(lexicon: Path, extra: list[str], ngram: Path):
    _W["main"] = bs.Trie.load(lexicon)
    _W["extra"] = bs.Trie.build(extra) if extra else None
    _W["ngram"] = bs.NGram(ngram, lexicon)


def _search(lp, letter_class) -> list[tuple[str, float]]:
    cands = bs.search(_W["main"], lp, letter_class, bs.ENCODER_ONLY)
    if _W["extra"] is not None:
        cands += bs.search(_W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    return [(c[0], c[4]) for c in cands[: bs.SEARCH_LIMIT]]


def _lm(word: str, context: list[str]) -> float:
    first, second = _W["ngram"].context(context)
    return max(_W["ngram"].score(word, first, second), FLOOR)


def _pair(job):
    lp_i, lp_j, letter_class, before, alpha, k1, k2 = job
    ci = _search(lp_i, letter_class)
    cj = _search(lp_j, letter_class)
    if not ci or not cj:
        return None
    first = sorted(((a, s + alpha * _lm(a, before)) for a, s in ci), key=lambda c: c[1], reverse=True)
    w1 = first[0][0]
    # Every pair over the first word's top k1 (plus w1) and the second's top k2.
    pairs = []
    for a, sa in first[:k1]:
        ctx = before + [a]
        best_b, best = None, -np.inf
        for b, sb in cj[:k2]:
            total = sb + alpha * _lm(b, ctx)
            if total > best:
                best_b, best = b, total
        pairs.append((a, best_b, sa + best))
    keep = pairs[0]  # a = w1 (first is sorted, so pairs[0] is w1's)
    best_pair = max(pairs, key=lambda p: p[2])
    return {
        "w1": bs.key(w1), "w2": bs.key(keep[1]),
        "a": bs.key(best_pair[0]), "b": bs.key(best_pair[1]),
        "gain": float(best_pair[2] - keep[2]),
        "w1_spelling": w1, "a_spelling": best_pair[0],
        "w2_spelling": keep[1], "b_spelling": best_pair[1],
    }


def find_pairs(contexts: list[str], words: list[str]) -> list[int]:
    """Indices i where swipe i+1 is the next word of the same sentence."""
    out = []
    for i in range(len(words) - 1):
        a, b = contexts[i], contexts[i + 1]
        if not b.startswith(a):
            continue
        cw_a, cw_b = bs.context_words(a), bs.context_words(b)
        if len(cw_b) == len(cw_a) + 1 and cw_b[:-1] == cw_a and bs.key(cw_b[-1]) == words[i]:
            out.append(i)
        elif len(cw_a) == 16 and len(cw_b) == 16 and cw_b[:-1] == cw_a[1:] and bs.key(cw_b[-1]) == words[i]:
            out.append(i)
    return out


def run_set(name: str, model: str, limit: int | None, workers: int, alpha: float, k1: int, k2: int,
            examples: int, ngram: Path):
    folder = EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    count = min(meta["count"], limit or meta["count"])
    words = (folder / "words.txt").read_text().split("\n")[:count]
    contexts = (folder / "context.txt").read_text().split("\n")[:count]
    emissions = np.fromfile(folder / f"emissions-{model}.f32", dtype="<f4", count=count * bs.STEPS * bs.CLASSES)
    emissions = emissions.reshape(count, bs.STEPS, bs.CLASSES)
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(meta["letters"]):
        k = bs.key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
    main = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main.has(w)})
    idx = find_pairs(contexts, words)
    started = time.time()
    jobs = ((emissions[i], emissions[i + 1], letter_class, bs.context_words(contexts[i]), alpha, k1, k2) for i in idx)
    with mp.Pool(workers, initializer=_init, initargs=(bs.LEXICON, missing, ngram)) as pool:
        results = pool.map(_pair, jobs, chunksize=32)
    kept = [(i, r) for i, r in zip(idx, results) if r is not None]
    t1 = np.array([words[i] for i, _ in kept])
    t2 = np.array([words[i + 1] for i, _ in kept])
    w1 = np.array([r["w1"] for _, r in kept])
    w2 = np.array([r["w2"] for _, r in kept])
    a = np.array([r["a"] for _, r in kept])
    b = np.array([r["b"] for _, r in kept])
    gain = np.array([r["gain"] for _, r in kept])
    n = len(kept)
    print(f"\n{name}: {count:,} swipes, {n:,} consecutive pairs ({time.time() - started:.0f} s); "
          f"α {alpha}, first-word candidates {k1}, second {k2}", flush=True)
    base1, base2 = (w1 == t1).mean(), (w2 == t2).mean()
    print(f"  today:  first word {100 * base1:.2f} %, second {100 * base2:.2f} %, both {100 * ((w1 == t1) & (w2 == t2)).mean():.2f} %")
    for m in MARGINS:
        revise = (a != w1) & (gain > m)
        f1 = np.where(revise, a, w1)
        f2 = np.where(revise, b, w2)
        fixed = (revise & (a == t1) & (w1 != t1)).sum()
        broken = (revise & (a != t1) & (w1 == t1)).sum()
        other = revise.sum() - fixed - broken
        print(f"  margin {m:>3}: first {100 * (f1 == t1).mean():.2f} % ({100 * ((f1 == t1).mean() - base1):+.2f}), "
              f"second {100 * (f2 == t2).mean():.2f} % ({100 * ((f2 == t2).mean() - base2):+.2f}), "
              f"both {100 * ((f1 == t1) & (f2 == t2)).mean():.2f} %; first revised {revise.sum():,} "
              f"({100 * revise.mean():.2f} %): fixed {fixed:,}, broken {broken:,}, wrong→wrong {other:,}", flush=True)
    if examples:
        shown = [(i, r) for i, r in kept if r["a"] != r["w1"] and r["gain"] > 0]
        rng = np.random.default_rng(0)
        for k in rng.permutation(len(shown))[:examples]:
            i, r = shown[k]
            mark = "fixed" if r["a"] == words[i] else "broken" if r["w1"] == words[i] else "wrong→wrong"
            print(f"    [{mark}, +{r['gain']:.2f}] …{contexts[i][-40:]!r}: {r['w1_spelling']} {r['w2_spelling']} → "
                  f"{r['a_spelling']} {r['b_spelling']} (truth {words[i]} {words[i + 1]})")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--model", default="multilayout", help="emissions-<MODEL>.f32 in each set's folder")
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--limit", type=int)
    parser.add_argument("--workers", type=int, default=mp.cpu_count())
    parser.add_argument("--ngram", type=Path, default=NGRAM)
    parser.add_argument("--alpha", type=float, default=0.4)
    parser.add_argument("--k1", type=int, default=bs.SEARCH_LIMIT, help="first-word candidates paired")
    parser.add_argument("--k2", type=int, default=bs.SEARCH_LIMIT, help="second-word candidates paired")
    parser.add_argument("--examples", type=int, default=0)
    args = parser.parse_args()
    for name in args.sets:
        run_set(name, args.model, args.limit, args.workers, args.alpha, args.k1, args.k2, args.examples, args.ngram)


if __name__ == "__main__":
    main()
