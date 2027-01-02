"""Evaluates a neural context model checkpoint against, and blended with, the n-gram table (0.5).

    uv run python -m cursive_train.lm_eval rank runs/lm-64/<time>/best.pt
    uv run python -m cursive_train.lm_eval swipes runs/lm-64/<time>/best.pt [--model multilayout] [--sets swipe1-dev]
    uv run python -m cursive_train.lm_eval queries runs/lm-64/<time>/best.pt <queries.jsonl> <scores.tsv>
    uv run python -m cursive_train.lm_eval ends runs/lm-256x4-end/<time>/best.pt [--cases 5000]

Each takes `--int8`: the weights rounded as the 8-bit Core ML export stores them.

`rank`: on the clean words of the autocorrect evaluation set (`typo_eval.py`), how often each model
ranks the right word above its one-edit dictionary neighbours from the context alone (strict wins),
and log-linear blends. `swipes`: top-1 in context with the Python beam search (`beamsearch.py`),
the n-gram score blended with ours. `queries`: scores the autocorrect evaluation's context queries
(`AutocorrectTuningTests.dumpContextQueries`) for `blendASecondContextModel`. `ends` (2026-11-28):
for a model trained with `end_token`, on the held-out tails of the token shards (`lm_train`'s
validation split), how often the last word of a sentence beats its one-edit neighbours from the
context alone, then with the evidence that the sentence ends after it, log P(w | context) +
log P(end | context, w), as typed punctuation would give the keyboard ("the." → "three."); and the
same evidence against the middle of sentences, log P(not end | context, w), as a guard. The yardstick numbers
(FUTO's model, 2026-11-24, `docs/decisions.md`): rank 79.0 → 82.9 %, swipes +0.1, autocorrect +1.
"""

import argparse
import json
import multiprocessing as mp
import string
import time
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from .lm_data import VOCAB, classify_unk, load_vocab
from .lm_model import BOS, PAD, UNKNOWN, ContextLM
from .morph_unk import compile_morph_classifier, is_morph_special
from .paths import DATA_DIR, TRAINING_DIR

REPO = TRAINING_DIR.parent
AUTOCORRECT_SET = DATA_DIR / "eval" / "autocorrect" / "c4-00063.tsv"
NGRAM = REPO / "CursiveKeyboard" / "Lexicon" / "en-US.ngram"
LEXICON = REPO / "CursiveKeyboard" / "Lexicon" / "en-US.lexicon"
WEIGHTS = [0.2, 0.3, 0.5, 0.7]
FLOOR = -14.0


def quantize_int8(model: torch.nn.Module):
    """Rounds every weight matrix as the Core ML int8 export stores it (`lm_export --precision int8`:
    per output channel, symmetric), so the evaluations measure the 8-bit model."""
    with torch.no_grad():
        for p in model.parameters():
            if p.dim() >= 2 and p.numel() >= 2048:
                scale = p.abs().amax(dim=1, keepdim=True).clamp_min(1e-12) / 127
                p.copy_((p / scale).round().clamp(-127, 127) * scale)


class Scorer:
    """log P(next word | the sentence so far) from a checkpoint, on the CPU (`int8`: with the
    weights rounded as the 8-bit export stores them)."""

    def __init__(self, checkpoint: Path, int8: bool = False):
        torch.set_num_threads(1)
        state = torch.load(checkpoint, map_location="cpu", weights_only=False)
        cfg = state["config"]
        self.n_specials = int(cfg.get("n_specials", 9 if cfg.get("morph_unk") else 3))
        self.morph_unk = bool(cfg.get("morph_unk", self.n_specials > 3))
        self.vocab_size = int(cfg.get("vocab") or state["model"]["embed.weight"].shape[0])
        self.model = ContextLM(vocab=self.vocab_size, dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"], mlp=cfg["mlp"],
                               context=cfg["context"], n_specials=self.n_specials)
        self.model.load_state_dict(state["model"])
        if int8:
            quantize_int8(self.model)
        self.model.eval()
        self.context = cfg["context"]
        vocab_file = checkpoint.parent / "vocab.txt" if (checkpoint.parent / "vocab.txt").exists() else VOCAB
        vocab_words = vocab_file.read_text(encoding="utf-8").split("\n") if vocab_file.exists() else []
        self.ids = {w: i for i, w in enumerate(vocab_words) if w} if vocab_words else load_vocab(vocab_file)
        specials = vocab_words[:self.n_specials]
        if len(specials) == self.n_specials and self.n_specials > 3 and is_morph_special(specials[3]):
            self._classify_unk = compile_morph_classifier(specials)
        else:
            self._classify_unk = classify_unk
        self.cache: dict[tuple, torch.Tensor] = {}

    def word_id(self, word: str) -> int | None:
        folded = word.replace("’", "'")
        i = self.ids.get(folded.lower())
        if i is None and ("İ" in folded or "I" in folded):
            i = self.ids.get(folded.replace("İ", "i").replace("I", "ı").lower())
        return i if i is not None and i >= self.n_specials else None

    def token_id(self, word: str, is_sentence_start: bool = False) -> int:
        found = self.word_id(word)
        return found if found is not None else (self._classify_unk(word, is_sentence_start) if self.morph_unk else UNKNOWN)

    @torch.no_grad()
    def distribution(self, context: list[str]) -> torch.Tensor:
        key = tuple(context) if self.morph_unk else tuple(w.lower() for w in context)
        if key not in self.cache:
            ids = [BOS] + [
                self.token_id(w, is_sentence_start=(idx == 0 and len(context) < self.context))
                for idx, w in enumerate(context)
            ]
            ids = ids[-self.context:]
            tokens = torch.full((1, self.context), PAD, dtype=torch.long)
            tokens[0, self.context - len(ids):] = torch.tensor(ids)
            logits = self.model(tokens)[0, -1]
            logits[:self.n_specials] = -1e9
            self.cache[key] = torch.log_softmax(logits, 0)
            if len(self.cache) > 4096:
                self.cache.pop(next(iter(self.cache)))
        return self.cache[key]

    def score(self, context: list[str], word: str) -> float | None:
        i = self.word_id(word)
        return float(self.distribution(context)[i]) if i is not None else None


def blend(ngram: float, ours: float | None, weight: float) -> float:
    return ngram if ours is None else (1 - weight) * ngram + weight * max(ours, FLOOR)


def rank(checkpoint: Path, limit: int | None, int8: bool = False):
    scorer = Scorer(checkpoint, int8)
    ng = bs.NGram(NGRAM, LEXICON)
    words = set()
    for line in open(REPO / "ThirdParty" / "Dictionary" / "en-US.tsv"):
        w = line.split("\t", 1)[0]
        if w.isalpha() and w.islower() and scorer.word_id(w) is not None and ng.id(w) != ng.unk:
            words.add(w)

    def neighbours(w):
        out = set()
        for i in range(len(w) + 1):
            for c in string.ascii_lowercase:
                out.add(w[:i] + c + w[i:])
            if i < len(w):
                out.add(w[:i] + w[i + 1:])
                for c in string.ascii_lowercase:
                    out.add(w[:i] + c + w[i + 1:])
                if i + 1 < len(w):
                    out.add(w[:i] + w[i + 1] + w[i] + w[i + 2:])
        out.discard(w)
        return [x for x in out if x in words]

    names = ["ngram", "ours"] + [f"blend {w}" for w in WEIGHTS]
    wins = dict.fromkeys(names, 0)
    oov_wins = dict.fromkeys(names, 0)
    n = 0
    n_oov = 0
    for line in open(AUTOCORRECT_SET):
        if line.startswith("#"):
            continue
        before, _, meant, kind = line.rstrip("\n").split("\t")
        if kind != "clean" or meant not in words or len(meant) < 3:
            continue
        cands = [meant] + neighbours(meant)
        ctx = bs.context_words(before)
        if len(cands) < 2 or not ctx:
            continue
        has_oov = any(scorer.word_id(w) is None for w in ctx)
        first, second = ng.context(ctx)
        ns = [ng.score(c, first, second) for c in cands]
        os_ = [scorer.score(ctx, c) for c in cands]
        lists = {"ngram": ns, "ours": os_}
        lists |= {f"blend {w}": [blend(a, b, w) for a, b in zip(ns, os_)] for w in WEIGHTS}
        for name in names:
            s = lists[name]
            won = all(s[0] > x for x in s[1:])
            wins[name] += won
            if has_oov:
                oov_wins[name] += won
        n += 1
        if has_oov:
            n_oov += 1
        if limit and n >= limit:
            break
    print(f"rank: {n} words with near misses; right word ranked first: "
          + ", ".join(f"{k} {100 * v / n:.1f} %" for k, v in wins.items()), flush=True)
    if n_oov > 0:
        print(f"rank (OOV context): {n_oov} words; right word ranked first: "
              + ", ".join(f"{k} {100 * v / n_oov:.1f} %" for k, v in oov_wins.items()), flush=True)


@torch.no_grad()
def ends(checkpoint: Path, cases: int, shards: int = 15, val_fraction: float = 0.005, seed: int = 1):
    from .lm_data import TOKENS_DIR
    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    cfg = state["config"]
    n_specials = int(cfg.get("n_specials", 9 if cfg.get("morph_unk") else 3))
    vocab_size = int(cfg.get("vocab") or state["model"]["embed.weight"].shape[0])
    model = ContextLM(vocab=vocab_size, dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"], mlp=cfg["mlp"],
                      context=cfg["context"], n_specials=n_specials)
    model.load_state_dict(state["model"])
    model.eval()
    n_ctx = cfg["context"]
    vocab_file = checkpoint.parent / "vocab.txt" if (checkpoint.parent / "vocab.txt").exists() else VOCAB
    words = [w for w in vocab_file.read_text().split("\n")]
    ids = {w: i for i, w in enumerate(words) if w}

    def neighbours(w):
        out = set()
        for i in range(len(w) + 1):
            for c in string.ascii_lowercase:
                out.add(w[:i] + c + w[i:])
            if i < len(w):
                out.add(w[:i] + w[i + 1:])
                for c in string.ascii_lowercase:
                    out.add(w[:i] + c + w[i + 1:])
                if i + 1 < len(w):
                    out.add(w[:i] + w[i + 1] + w[i] + w[i + 2:])
        out.discard(w)
        return [ids[x] for x in out if x in ids and ids[x] >= n_specials]

    def batch_logits(contexts: list[list[int]]) -> torch.Tensor:
        tokens = torch.full((len(contexts), n_ctx), PAD, dtype=torch.long)
        for r, c in enumerate(contexts):
            c = c[-n_ctx:]
            tokens[r, n_ctx - len(c):] = torch.tensor(c)
        return model(tokens)[:, -1].float()

    def word_scores(logits):
        masked = logits.clone()
        masked[:n_specials] = -1e9
        return torch.log_softmax(masked, 0)

    def end_scores(logits):
        masked = logits.clone()
        masked[..., PAD] = -1e9
        masked[..., 2:n_specials] = -1e9
        full = torch.log_softmax(masked, -1)
        return full[..., BOS], torch.log1p(-full[..., BOS].exp().clamp(max=1 - 1e-6))

    rng = np.random.default_rng(seed)
    files = sorted(TOKENS_DIR.glob("*.npy"))[:shards]
    tails = [np.load(f, mmap_mode="r") for f in files]
    tails = [a[int(len(a) * (1 - val_fraction)):] for a in tails]
    tallies = {"final": [0, 0, 0], "middle": [0, 0, 0]}  # cases, words only, with end evidence
    started = time.time()
    while min(t[0] for t in tallies.values()) < cases:
        a = tails[rng.integers(len(tails))]
        i = int(rng.integers(1, len(a) - 1))
        target = int(a[i])
        if target < n_specials or len(words[target]) < 3 or not words[target].isalpha():
            continue
        start = i
        while start > 0 and a[start] != BOS:
            start -= 1
        if a[start] != BOS or i - start < 2:
            continue  # at least one word of context after <s>
        kind = "final" if a[i + 1] == BOS else "middle"
        if tallies[kind][0] >= cases:
            continue
        cands = [target] + neighbours(words[target])
        if len(cands) < 2:
            continue
        ctx = [int(x) for x in a[start:i]]
        if any(2 <= x < n_specials for x in ctx):
            continue
        ws = word_scores(batch_logits([ctx])[0])[cands]
        end, not_end = end_scores(batch_logits([ctx + [c] for c in cands]))
        evidence = ws + (end if kind == "final" else not_end)
        t = tallies[kind]
        t[0] += 1
        t[1] += bool((ws[0] > ws[1:]).all())
        t[2] += bool((evidence[0] > evidence[1:]).all())
    for kind, (n, plain, with_end) in tallies.items():
        what = "end" if kind == "final" else "not end"
        print(f"ends {kind}: {n} words with near misses ({time.time() - started:.0f} s); right word ranked first: "
              f"words only {100 * plain / n:.2f} %, with '{what}' {100 * with_end / n:.2f} %", flush=True)


_W: dict = {}


def _init(checkpoint, lexicon, missing, int8=False, centres=None):
    bs._init(lexicon, missing, NGRAM, centres)
    _W["scorer"] = Scorer(checkpoint, int8)


def _rank_swipe(job):
    lp, target, letter_class, context, alpha = job[:5]
    p = job[5] if len(job) > 5 else bs.ENCODER_ONLY
    pts = job[6] if len(job) > 6 else None
    cands = bs.search(bs._W["main"], lp, letter_class, p)
    if bs._W["extra"] is not None:
        cands += bs.search(bs._W["extra"], lp, letter_class, p)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    if bs._W.get("template") is not None and pts is not None:
        cands = bs._W["template"].score_candidates(pts, cands)
    ctx = bs._W["ngram"].context(context)
    scorer = _W["scorer"]
    out = []
    for weight in [0.0] + WEIGHTS:
        scored = []
        for s, _, _, _, score in cands:
            if len(ctx) == 3:
                n = max(bs._W["ngram"].score(s, ctx[1], ctx[2], ctx[0]), FLOOR)
            else:
                n = max(bs._W["ngram"].score(s, ctx[0], ctx[1]), FLOOR)
            ours = scorer.score(context, s) if weight and context else None
            scored.append((score + alpha * blend(n, ours, weight), s))
        scored.sort(reverse=True)
        out.append(int(bool(scored) and bs.key(scored[0][1]) == target))
    return out


def swipes(checkpoint: Path, model: str, sets: list[str], workers: int, alpha: float = 0.4, int8: bool = False,
           swift_parity: bool = False):
    p = dict(bs.ENCODER_ONLY)
    p["uses_lookahead"] = swift_parity
    for name in sets:
        folder = bs.EVAL_DIR / name
        meta = json.loads((folder / "meta.json").read_text())
        count = meta["count"]
        words = (folder / "words.txt").read_text().split("\n")[:count]
        em = np.fromfile(folder / f"emissions-{model}.f32", dtype="<f4", count=count * bs.STEPS * bs.CLASSES)
        em = em.reshape(count, bs.STEPS, bs.CLASSES)
        letter_class: list[int | None] = [None] * 26
        for slot, ch in enumerate(meta["letters"]):
            k = bs.key(ch)
            if k and len(k) == 1:
                letter_class[ord(k) - 97] = slot
        main = bs.Trie.load(bs.LEXICON)
        missing = sorted({w for w in words if not main.has(w)})
        contexts = [bs.context_words(line) for line in (folder / "context.txt").read_text().split("\n")[:count]]
        centres = bs.load_centres(folder, meta["letters"]) if swift_parity else None
        points = (
            np.fromfile(folder / "points.f32", dtype="<f4", count=count * 2 * 64).reshape(count, 2, 64)
            if swift_parity else None
        )
        jobs = ((em[i], bs.key(words[i]), letter_class, contexts[i], alpha, p,
                 points[i] if points is not None else None) for i in range(count))
        started = time.time()
        with mp.Pool(workers, initializer=_init, initargs=(checkpoint, bs.LEXICON, missing, int8, centres)) as pool:
            res = np.array(pool.map(_rank_swipe, jobs, chunksize=64))
        mode = " (swift-parity)" if swift_parity else ""
        print(f"swipes {name}{mode} ({count} swipes, {time.time() - started:.0f} s), top-1 in context: "
              + ", ".join(f"{'n-gram' if not w else f'blend {w}'} {100 * res[:, k].mean():.2f} %"
                          for k, w in enumerate([0.0] + WEIGHTS)), flush=True)


def queries(checkpoint: Path, dump: Path, out: Path, int8: bool = False):
    scorer = Scorer(checkpoint, int8)
    n = 0
    with out.open("w") as f:
        for line in dump.open():
            q = json.loads(line)
            row, ctx = q["row"], q["context"]
            for w in q["words"]:
                s = scorer.score(ctx, w)
                if s is not None:
                    f.write(f"{row}\t{w}\t{s:.4f}\n")
                    n += 1
            for pair in q["pairs"]:
                first, second = pair.split(" ")
                s = scorer.score(ctx + [first], second)
                if s is not None:
                    f.write(f"{row}\t{pair}\t{s:.4f}\n")
                    n += 1
    print(f"queries: {n} scores written to {out}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    r = sub.add_parser("rank")
    r.add_argument("checkpoint", type=Path)
    r.add_argument("--limit", type=int)
    s = sub.add_parser("swipes")
    s.add_argument("checkpoint", type=Path)
    s.add_argument("--model", default="multilayout")
    s.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    s.add_argument("--workers", type=int, default=8)
    s.add_argument("--swift-parity", action="store_true")
    q = sub.add_parser("queries")
    q.add_argument("checkpoint", type=Path)
    q.add_argument("dump", type=Path)
    q.add_argument("out", type=Path)
    e = sub.add_parser("ends")
    e.add_argument("checkpoint", type=Path)
    e.add_argument("--cases", type=int, default=5000)
    for command in (r, s, q, e):
        command.add_argument("--int8", action="store_true", help="the 8-bit export's weights")
    args = parser.parse_args()
    if args.command == "rank":
        rank(args.checkpoint, args.limit, args.int8)
    elif args.command == "swipes":
        swipes(args.checkpoint, args.model, args.sets, args.workers, int8=args.int8,
               swift_parity=args.swift_parity)
    elif args.command == "ends":
        ends(args.checkpoint, args.cases)
    else:
        queries(args.checkpoint, args.dump, args.out, args.int8)


if __name__ == "__main__":
    main()
