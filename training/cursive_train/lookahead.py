"""How much could the words *after* a swipe fix it? A ceiling for look-ahead rescoring (2026-11-26;
user: "decrease error at the expense of larger models"; `breakdown.py` found about half the misses
are words the surrounding text has to decide).

    uv run python -m cursive_train.lookahead runs/lm-256x4/<time>/best.pt [--sets swipe1-test kasroz clearflow]

Public FUTO data only. Each swipe is ranked as at the shipped blend (`breakdown.py`: encoder, n-gram
table, our context model at 0.7, α 0.4). Then, with the next k words of the prompt sentence known
(the *true* words: a ceiling, since the keyboard would see what it decoded), each candidate c gets

    score(c) + α · Σ_t blend(LM(next_t | before, c, next_<t))

and the word is revised when the best rescored candidate beats the first choice, rescored, by more
than a margin (in nats). Prints top-1 before and after, fixed and broken, per k and margin, over
the swipes that have at least one following word (the rest can't change).
"""

import argparse
import json
import multiprocessing as mp
import time
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from . import lm_eval as le
from .lm_model import BOS, PAD, UNKNOWN

WEIGHT = 0.7
ALPHA = 0.4
KS = [1, 2, 3]
MARGINS = [0.0, 0.5, 1.0, 2.0]
WINDOW = 8.0  # candidates further than this (nats) below the first can't plausibly win


@torch.no_grad()
def batch_scores(scorer, contexts: list[list[str]], words: list[str]) -> list[float | None]:
    """log P(word | context) for many (context, word) pairs in one forward pass."""
    n = scorer.context
    tokens = torch.full((len(contexts), n), PAD, dtype=torch.long)
    for row, context in enumerate(contexts):
        ids = ([BOS] + [scorer.word_id(w) or UNKNOWN for w in context])[-n:]
        tokens[row, n - len(ids):] = torch.tensor(ids)
    logits = scorer.model(tokens)[:, -1]
    logits[:, [PAD, BOS, UNKNOWN]] = -1e9
    lp = torch.log_softmax(logits, 1)
    out = []
    for row, word in enumerate(words):
        i = scorer.word_id(word)
        out.append(float(lp[row, i]) if i is not None else None)
    return out


def _job(job):
    lp, target, letter_class, before, after = job
    cands = bs.search(bs._W["main"], lp, letter_class, bs.ENCODER_ONLY)
    if bs._W["extra"] is not None:
        cands += bs.search(bs._W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    if not cands:
        return None
    ngram = bs._W["ngram"]
    scorer = le._W["scorer"]
    first, second = ngram.context(before)
    base = []
    for s, _, _, _, score in cands:
        n = max(ngram.score(s, first, second), le.FLOOR)
        ours = scorer.score(before, s) if before else None
        base.append(score + ALPHA * le.blend(n, ours, WEIGHT))
    order = np.argsort(base)[::-1]
    words = [cands[i][0] for i in order]
    base = [base[i] for i in order]
    keep = [i for i in range(len(words)) if base[0] - base[i] <= WINDOW]
    words, base = [words[i] for i in keep], [base[i] for i in keep]
    right0 = bs.key(words[0]) == target
    if not after:
        return right0, None
    k_max = min(max(KS), len(after))
    # One forward pass for every candidate and every following word.
    contexts, nexts, owners = [], [], []
    for c, word in enumerate(words):
        seq = before + [word]
        for t in range(k_max):
            contexts.append(seq + after[:t])
            nexts.append(after[t])
            owners.append((c, t))
    ours = batch_scores(scorer, contexts, nexts)
    gain = np.zeros((len(words), k_max))
    for (c, t), o, nxt in zip(owners, ours, nexts):
        seq = (before + [words[c]] + after[:t])
        f, s = ngram.context(seq)
        n = max(ngram.score(nxt, f, s), le.FLOOR)
        gain[c, t] = ALPHA * le.blend(n, o, WEIGHT)
    cum = np.cumsum(gain, axis=1)
    out = {}
    for k in KS:
        kk = min(k, k_max)
        total = np.array(base) + cum[:, kk - 1]
        best = int(np.argmax(total))
        lead = total[best] - total[0]
        out[k] = (bs.key(words[best]) == target, lead, best != 0)
    return right0, out


def run(checkpoint: Path, name: str, workers: int):
    folder = bs.EVAL_DIR / name
    meta = json.loads((folder / "meta.json").read_text())
    count = meta["count"]
    words = (folder / "words.txt").read_text().split("\n")[:count]
    raw = (folder / "context.txt").read_text().split("\n")[:count]
    em = np.fromfile(folder / "emissions-multilayout.f32", dtype="<f4", count=count * bs.STEPS * bs.CLASSES)
    em = em.reshape(count, bs.STEPS, bs.CLASSES)
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(meta["letters"]):
        k = bs.key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
    # The words after each swipe: from the last swipe of the same prompt sentence.
    afters = []
    for i in range(count):
        j = i
        while j + 1 < count and raw[j + 1].startswith(raw[i]) and len(raw[j + 1]) > len(raw[i]):
            j += 1
        before = bs.context_words(raw[i])
        if j == i:
            afters.append((before, []))
            continue
        tail = bs.context_words(raw[j])[len(before):] + [words[j]]
        afters.append((before, tail[1:1 + max(KS)] if tail else []))
    main = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main.has(w)})
    jobs = ((em[i], bs.key(words[i]), letter_class, afters[i][0], afters[i][1]) for i in range(count))
    started = time.time()
    with mp.Pool(workers, initializer=le._init, initargs=(checkpoint, bs.LEXICON, missing)) as pool:
        results = [r for r in pool.imap(_job, jobs, chunksize=32) if r is not None]
    with_after = [r for r in results if r[1] is not None]
    base_all = sum(r[0] for r in results)
    n = len(with_after)
    base = sum(r[0] for r in with_after)
    print(f"\n{name}: {len(results)} swipes ({time.time() - started:.0f} s), top-1 {100 * base_all / len(results):.2f} %; "
          f"{n} with a following word, top-1 among them {100 * base / n:.2f} %")
    for k in KS:
        for m in MARGINS:
            fixed = broken = 0
            for right0, out in with_after:
                right, lead, changed = out[k]
                if not changed or lead <= m:
                    continue
                fixed += right and not right0
                broken += right0 and not right
            after_all = base_all + fixed - broken
            print(f"  next {k} word(s), margin {m:3.1f}: fixed {fixed:4d}, broken {broken:4d}, "
                  f"top-1 overall {100 * base_all / len(results):.2f} → {100 * after_all / len(results):.2f} %")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    parser.add_argument("--workers", type=int, default=8)
    args = parser.parse_args()
    for name in args.sets:
        run(args.checkpoint.resolve(), name, args.workers)


if __name__ == "__main__":
    main()
