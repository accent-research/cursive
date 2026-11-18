"""Phrases in one swipe (design-notes item 23, point 4): "inshort" swiped without lifting →
"in short". Would adding common word pairs to the search as entries find such swipes, and
what would it cost ordinary one-word swipes?

    uv run python -m cursive_train.phrases [--pairs 50000] [--limit N]

Public FUTO data only. The data has no phrase swipes, so they're made by joining two consecutive
real swipes of one typist (swipe-1 test) into one path: the second swipe's points follow the first's
after a short glide (`--glide` ms), then resampled and encoded like any swipe. Real swipes are
continuous at the joint and carry no lift, so this is an approximation.

Phrase entries: the `--pairs` most likely word pairs from the n-gram table (P(w1)·P(w2|w1)), keyed
by their letters ("inshort"), with a dictionary frequency mapped from that probability (fitted
from the lexicon's own words) less a penalty (swept). In context a phrase gets α·(LM(w1|before) +
LM(w2|before, w1)), a word α·LM(w|before), as the keyboard ranks.
Reported per penalty: on real one-word swipes (swipe-1 test), top-1 in context and how often a
phrase comes first; on joined swipes, how often the phrase is in the list and comes first.
"""

import argparse
import json
import math
import multiprocessing as mp
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from .data import _context, resample
from .evalset import EVAL_DIR
from .layouts import MAX_KEYS
from .ngrams import lexicon_vocabulary
from .pairs import FLOOR, NGRAM, find_pairs
from .paths import DATA_DIR, TRAINING_DIR
from .rerank import emissions, load_encoder, pick_device

CHECKPOINT = TRAINING_DIR / "runs" / "multilayout" / "20261112T231649Z" / "best.pt"
PENALTIES = [0.0, 2.0, 4.0, 6.0, 8.0, 12.0]

_W: dict = {}


class PhraseTrie(bs.Trie):
    @classmethod
    def from_entries(cls, items: list[tuple[str, str, int]]) -> "PhraseTrie":
        """(letters key, spelling, frequency) entries."""
        children, letters, entries = [[]], [255], [[]]
        index: dict[tuple[int, int], int] = {}
        for k, spelling, freq in items:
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
            entries[node].append((spelling, freq))
        for i in range(len(children)):
            children[i].sort(key=lambda n: letters[n])
        return cls(children, letters, entries)


def phrase_entries(ngram: bs.NGram, count: int) -> list[tuple[str, str, int]]:
    """The `count` likeliest word pairs, with lexicon-scale frequencies."""
    ids, _, _ = lexicon_vocabulary(bs.LEXICON)
    words = {i: w for w, i in ids.items()}
    trie = bs.Trie.load(bs.LEXICON)
    # Lexicon frequency ≈ a + b · unigram log prob, fitted over the dictionary's words.
    xs, ys = [], []
    for node in trie.entries:
        for spelling, freq in node:
            i = ids.get(spelling.lower())
            if i is not None:
                xs.append(ngram.uni[i])
                ys.append(freq)
    b, a = np.polyfit(xs, ys, 1)
    first = np.repeat(np.arange(len(ngram.bi_start) - 1), np.diff(ngram.bi_start))
    logp = ngram.uni[first] + ngram.BACKOFF * 0 + ngram.bi_book[ngram.bi_code]
    order = np.argsort(-logp)
    out = []
    for n in order:
        w1, w2 = words.get(int(first[n])), words.get(int(ngram.bi_word[n]))
        if not w1 or not w2:
            continue
        k1, k2 = bs.key(w1), bs.key(w2)
        if not k1 or not k2:
            continue
        freq = int(np.clip(round(a + b * logp[n]), 0, 255))
        out.append((k1 + k2, f"{w1} {w2}", freq))
        if len(out) == count:
            break
    print(f"  {len(out):,} phrases, frequency = {a:.1f} + {b:.2f} · log P; e.g. " +
          ", ".join(f"{s} ({f})" for _, s, f in out[:6]), flush=True)
    return out


def _init(extra: list[str], ngram: Path, phrases):
    _W["main"] = bs.Trie.load(bs.LEXICON)
    _W["extra"] = bs.Trie.build(extra) if extra else None
    _W["ngram"] = bs.NGram(ngram, bs.LEXICON)
    _W["phrases"] = PhraseTrie.from_entries(phrases)


def _lm(word: str, context: list[str]) -> float:
    first, second = _W["ngram"].context(context)
    return max(_W["ngram"].score(word, first, second), FLOOR)


def _decode(job):
    """Top-1 key (letters, with a space for phrases) per penalty, in context."""
    lp, letter_class, before, alpha, penalties = job
    cands = bs.search(_W["main"], lp, letter_class, bs.ENCODER_ONLY)
    if _W["extra"] is not None:
        cands += bs.search(_W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    words = [(c[0], c[4] + alpha * _lm(c[0], before)) for c in cands]
    phrases = []
    for c in bs.search(_W["phrases"], lp, letter_class, bs.ENCODER_ONLY):
        w1, w2 = c[0].split(" ", 1)
        phrases.append((c[0], c[4] + alpha * (_lm(w1, before) + _lm(w2, before + [w1]))))
    best_word = max(words, key=lambda x: x[1], default=None)
    best_phrase = max(phrases, key=lambda x: x[1], default=None)
    out = []
    for p in penalties:
        if best_phrase is not None and (best_word is None or best_phrase[1] - p > best_word[1]):
            w1, w2 = best_phrase[0].split(" ", 1)
            out.append(f"{bs.key(w1)} {bs.key(w2)}")
        else:
            out.append(bs.key(best_word[0]) if best_word else None)
    return out


def joined_swipes(limit: int | None, glide: float):
    """Phrase swipes made from consecutive swipe-1 test pairs: (points [N, 64, 2], targets 'w1 w2', contexts)."""
    folder = EVAL_DIR / "swipe1-test"
    meta = json.loads((folder / "meta.json").read_text())
    words = (folder / "words.txt").read_text().split("\n")[: meta["count"]]
    contexts = (folder / "context.txt").read_text().split("\n")[: meta["count"]]
    pair_at = set(find_pairs(contexts, words))
    raw = []
    with (DATA_DIR / "swipe.futo.org" / "test.jsonl").open(encoding="utf-8") as f:
        j = 0
        for line in f:
            if j == len(words):
                break
            r = json.loads(line)
            pts = r.get("data") or []
            if len(pts) < 2 or r.get("dual_finger"):
                continue
            if _context(r) != contexts[j] or "".join(c for c in r["word"].lower() if "a" <= c <= "z") != words[j]:
                continue
            raw.append((np.array([p["t"] for p in pts], float), np.array([[p["x"], p["y"]] for p in pts], float)))
            j += 1
    pts, targets, ctx = [], [], []
    for i in sorted(pair_at):
        if limit and len(pts) >= limit:
            break
        (t1, xy1), (t2, xy2) = raw[i], raw[i + 1]
        t2 = t2 - t2[0] + t1[-1] + glide
        pts.append(resample(np.concatenate([t1, t2]), np.concatenate([xy1, xy2])))
        targets.append(f"{words[i]} {words[i + 1]}")
        ctx.append(contexts[i])
    return np.array(pts, dtype=np.float32), targets, ctx


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--pairs", type=int, default=50000)
    parser.add_argument("--limit", type=int, help="swipes of each kind")
    parser.add_argument("--glide", type=float, default=120.0, help="ms between the two swipes when joined")
    parser.add_argument("--workers", type=int, default=mp.cpu_count())
    parser.add_argument("--ngram", type=Path, default=NGRAM)
    parser.add_argument("--alpha", type=float, default=0.4)
    parser.add_argument("--device")
    args = parser.parse_args()
    phrases = phrase_entries(bs.NGram(args.ngram, bs.LEXICON), args.pairs)
    known = {s.split(" ")[0] + " " + s.split(" ")[1] for _, s, _ in phrases}
    known = {f"{bs.key(s.split(' ')[0])} {bs.key(s.split(' ')[1])}" for s in known}
    folder = EVAL_DIR / "swipe1-test"
    meta = json.loads((folder / "meta.json").read_text())
    letter_class: list[int | None] = [None] * 26
    for slot, ch in enumerate(meta["letters"]):
        k = bs.key(ch)
        if k and len(k) == 1:
            letter_class[ord(k) - 97] = slot
    n = min(meta["count"], args.limit or meta["count"])
    words = (folder / "words.txt").read_text().split("\n")[:n]
    contexts = (folder / "context.txt").read_text().split("\n")[:n]
    em = np.fromfile(folder / "emissions-multilayout.f32", dtype="<f4", count=n * bs.STEPS * bs.CLASSES)
    em = em.reshape(n, bs.STEPS, bs.CLASSES)
    # Joined phrase swipes, through the shipped encoder.
    jp, targets, jctx = joined_swipes(args.limit, args.glide)
    device = pick_device(args.device)
    encoder = load_encoder(CHECKPOINT, device)
    keys = np.zeros((MAX_KEYS, 4), dtype=np.float32)
    keys[:, :2] = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(MAX_KEYS, 2)
    kmask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(bool)
    with torch.no_grad():
        jem = emissions(encoder, jp.transpose(0, 2, 1).copy(), np.broadcast_to(keys, (len(jp), MAX_KEYS, 4)).copy(),
                        np.broadcast_to(kmask, (len(jp), MAX_KEYS)).copy(), device)
    main_trie = bs.Trie.load(bs.LEXICON)
    missing = sorted({w for w in words if not main_trie.has(w)})
    with mp.Pool(args.workers, initializer=_init, initargs=(missing, args.ngram, phrases)) as pool:
        single = pool.map(_decode, ((em[i], letter_class, bs.context_words(contexts[i]), args.alpha, PENALTIES)
                                    for i in range(n)), chunksize=64)
        joined = pool.map(_decode, ((jem[i], letter_class, bs.context_words(jctx[i]), args.alpha, PENALTIES)
                                    for i in range(len(jp))), chunksize=64)
    covered = np.array([t in known for t in targets])
    print(f"\none-word swipes (swipe-1 test): {n:,}; joined two-word swipes: {len(jp):,}, "
          f"{100 * covered.mean():.1f} % of their phrases among the {len(phrases):,} entries")
    for p_i, p in enumerate(PENALTIES):
        top = [s[p_i] for s in single]
        acc = np.mean([t == w for t, w in zip(top, words)])
        as_phrase = np.mean([t is not None and " " in t for t in top])
        jt = [s[p_i] for s in joined]
        hit = np.array([t == w for t, w in zip(jt, targets)])
        print(f"  penalty {p:>4}: one-word top-1 {100 * acc:.2f} % ({100 * as_phrase:.2f} % read as a phrase); "
              f"joined: phrase first {100 * hit.mean():.1f} % of all, {100 * hit[covered].mean():.1f} % of those in the list",
              flush=True)


if __name__ == "__main__":
    main()
