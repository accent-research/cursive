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


def _ranked(lp, letter_class, before, alpha):
    c = _search(lp, letter_class)
    return sorted(((w, s, s + alpha * _lm(w, before)) for w, s in c), key=lambda x: x[2], reverse=True)


def _best_next(prev_ctx, cands, alpha):
    """Best (spelling, enc + α·LM) of `cands` after `prev_ctx`."""
    return max(((w, s + alpha * _lm(w, prev_ctx)) for w, s, _ in cands), key=lambda x: x[1])


def _pair_step(before, ci, cj, alpha, margin, first_choice=None):
    """Pair decoding after swipe j: (first, second) spellings, the first revised when a pair
    beats the best pair keeping the current first word by more than `margin`."""
    w1 = first_choice if first_choice is not None else ci[0][0]
    total_i = {w: t for w, _, t in ci}
    keep_b, keep = _best_next(before + [w1], cj, alpha)
    keep = total_i.get(w1, ci[0][2]) + keep
    best = (w1, keep_b, keep)
    for a, _, ta in ci:
        b, sb = _best_next(before + [a], cj, alpha)
        if ta + sb > best[2]:
            best = (a, b, ta + sb)
    if best[0] != w1 and best[2] - keep > margin:
        return best[0], best[1]
    return w1, keep_b


def _triple(job):
    """Three consecutive swipes: stepwise pair decoding (after each swipe, revise the word before)
    against adding a triple step after the third swipe that may revise either of the first two."""
    lps, letter_class, before, alpha, margin, k = job
    c = [_ranked(lp, letter_class, before, alpha) for lp in lps]
    if not all(c):
        return None
    # Stepwise: after swipe 2, revise word 1; after swipe 3, revise word 2 (word 1 now fixed).
    x1, x2 = _pair_step(before, c[0], [(w, s, 0) for w, s, _ in c[1]], alpha, margin)
    c2 = sorted(((w, s, s + alpha * _lm(w, before + [x1])) for w, s, _ in c[1]), key=lambda x: x[2], reverse=True)
    x2, x3 = _pair_step(before + [x1], c2, [(w, s, 0) for w, s, _ in c[2]], alpha, margin, first_choice=x2)
    # Triple: every (a, b, c) over the top k of the first two swipes.
    def total(a, ta, b, sb):
        tb = sb + alpha * _lm(b, before + [a])
        w3, t3 = _best_next(before + [a, b], c[2], alpha)
        return ta + tb + t3, w3
    t_i = {w: t for w, _, t in c[0]}
    s_j = {w: s for w, s, _ in c[1]}
    keep, keep3 = total(x1, t_i.get(x1, c[0][0][2]), x2, s_j.get(x2, c[1][0][1]))
    best = (x1, x2, keep3, keep)
    for a, _, ta in c[0][:k]:
        for b, sb, _ in c[1][:k]:
            t, w3 = total(a, ta, b, sb)
            if t > best[3]:
                best = (a, b, w3, t)
    y = (x1, x2, x3)
    if (best[0], best[1]) != (x1, x2) and best[3] - keep > margin:
        y = best[:3]
    return [bs.key(w) for w in (x1, x2, x3)], [bs.key(w) for w in y]


def run_triples(name, model, limit, workers, alpha, margin, k, ngram):
    folder = EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    count = min(meta["count"], limit or meta["count"])
    words = (folder / "words.txt").read_text().split("\n")[:count]
    contexts = (folder / "context.txt").read_text().split("\n")[:count]
    em = np.fromfile(folder / f"emissions-{model}.f32", dtype="<f4", count=count * bs.STEPS * bs.CLASSES)
    em = em.reshape(count, bs.STEPS, bs.CLASSES)
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(meta["letters"]):
        kk = bs.key(ch)
        if kk and len(kk) == 1:
            letter_class[ord(kk) - 97] = slot
    main = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main.has(w)})
    pairs = set(find_pairs(contexts, words))
    idx = [i for i in sorted(pairs) if i + 1 in pairs]
    jobs = ((em[i : i + 3], letter_class, bs.context_words(contexts[i]), alpha, margin, k) for i in idx)
    with mp.Pool(workers, initializer=_init, initargs=(bs.LEXICON, missing, ngram)) as pool:
        res = pool.map(_triple, jobs, chunksize=16)
    kept = [(i, r) for i, r in zip(idx, res) if r is not None]
    print(f"\n{name}: {len(kept):,} runs of three swipes; margin {margin}, triple over top {k}×{k}")
    for pos in range(3):
        t = np.array([words[i + pos] for i, _ in kept])
        a = np.array([r[0][pos] for _, r in kept])
        b = np.array([r[1][pos] for _, r in kept])
        fixed = ((a != t) & (b == t)).sum()
        broken = ((a == t) & (b != t)).sum()
        print(f"  word {pos + 1}: pairs {100 * (a == t).mean():.2f} % → + triple {100 * (b == t).mean():.2f} % "
              f"(changed {(a != b).sum():,}: fixed {fixed:,}, broken {broken:,})")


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
    parser.add_argument("--triples", action="store_true", help="three-swipe lookback instead (item 23, point 3)")
    parser.add_argument("--margin", type=float, default=1.0, help="for --triples")
    parser.add_argument("--k", type=int, default=8, help="for --triples: candidates of the first two swipes")
    args = parser.parse_args()
    if args.triples:
        for name in args.sets:
            run_triples(name, args.model, args.limit, args.workers, args.alpha, args.margin, args.k, args.ngram)
        return
    for name in args.sets:
        run_set(name, args.model, args.limit, args.workers, args.alpha, args.k1, args.k2, args.examples, args.ngram)


if __name__ == "__main__":
    main()
