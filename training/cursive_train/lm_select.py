"""Picks conversational sentences out of C4 for the context model (2026-11-26; user: "Let's pursue
conversational curation").

    uv run python -m cursive_train.lm_select score runs/lm-256x4/<time>/best.pt [--shards 1] [--device cuda]
    uv run python -m cursive_train.lm_select sample [--per 12]
    uv run python -m cursive_train.lm_select build [--min-score 0]

Cross-entropy difference (Moore & Lewis 2010): each sentence of the tokenised C4 shards
(`lm_data tokenize`, CURSIVE_LM_DATA) is scored by how much likelier a model of mobile text finds it
than a model of C4 does, per word,

    score = mean over words of [ log P_mobile(w | h) − log P_c4(w | h) ],

with Vertanen & Kristensson's CC BY 4.0 mobile-text 3-gram (forum, Twitter and blog text; `--arpa`)
as the mobile model and our neural context model (trained on C4) as the C4 model. Words either model
doesn't know (<unk>, or outside the 3-gram's 64K) are skipped; sentences need ≥ `MIN_WORDS` scored
words. Only the first `context` words of a sentence are scored (the neural model's window). High
scores read like chat, low like web boilerplate. `score` writes runs/select/<shard>.npz (sentence
start offsets in the shard and scores); `sample` prints score percentiles and sentences from each
band, to pick a cut-off by reading. `build` copies the sentences scoring at least `--min-score`
(0, the top ~5 %, chosen by reading the bands, 2026-11-27) into one array, `SELECTED`, for
`lm_train`'s `selected` mix; sentences in a shard's validation tail (`lm_train`'s `val_fraction`) are
left out, so the general validation set stays unseen.
"""

import argparse
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

from . import lm_eval as le
from .conversation_eval import Arpa
from .lm_data import BOS, PAD, TOKENS_DIR, UNKNOWN
from .paths import DATA_DIR, TRAINING_DIR

ARPA = DATA_DIR / "conversational" / "lm_mobile_word_3gram_small.arpa.gz"
OUT = TRAINING_DIR / "runs" / "select"
SELECTED = TOKENS_DIR / "selected" / "conversational.npy"
MIN_WORDS = 4
BATCH = 256


def sentences(arr: np.ndarray):
    starts = np.flatnonzero(arr == BOS)
    ends = np.append(starts[1:], len(arr))
    return starts, ends


class Mobile:
    """Per-word log P from the ARPA model, with back-off, for our word ids."""

    def __init__(self, arpa: Arpa, words: list[str]):
        self.a = arpa
        self.map = np.array([arpa.index.get(w, -1) for w in words])
        self.bi = {h: dict(zip(w.tolist(), lp.tolist())) for h, (w, lp) in arpa.bi.items()}
        self.tri = {h: dict(zip(w.tolist(), lp.tolist())) for h, (w, lp) in arpa.tri.items()}

    def logp(self, h1: int | None, h2: int, w: int) -> float:
        if h1 is not None:
            t = self.tri.get((h1, h2))
            if t is not None and w in t:
                return t[w]
        bo2 = self.a.bi_bo.get((h1, h2), 0.0) if h1 is not None else 0.0
        b = self.bi.get(h2)
        if b is not None and w in b:
            return b[w] + bo2
        return float(self.a.uni[w] + self.a.uni_bo[h2] + bo2)


@torch.no_grad()
def score_shard(path: Path, scorer, mobile: Mobile, device: str):
    arr = np.load(path, mmap_mode="r")
    starts, ends = sentences(arr)
    n = scorer.context
    out_scores = np.full(len(starts), np.nan, dtype=np.float32)
    model = scorer.model.to(device)
    start_id = mobile.a.start
    unk_a = mobile.a.unk
    for b0 in range(0, len(starts), BATCH):
        idx = range(b0, min(b0 + BATCH, len(starts)))
        rows = np.full((len(idx), n), PAD, dtype=np.int64)
        lens = []
        for r, i in enumerate(idx):
            seq = np.asarray(arr[starts[i]:min(ends[i], starts[i] + n + 1)], dtype=np.int64)  # <s> + up to n words
            k = len(seq) - 1
            lens.append(k)
            rows[r, : min(n, len(seq))] = seq[:n]
        tokens = torch.from_numpy(rows).to(device)
        logits = model(tokens)[:, :-1].float()
        logits[..., :scorer.n_specials] = -1e9
        nxt = torch.from_numpy(rows[:, 1:]).to(device)
        ours_all = (
            -F.cross_entropy(logits.reshape(-1, logits.size(-1)), nxt.reshape(-1), reduction="none")
            .reshape(len(idx), n - 1)
            .cpu()
            .numpy()
        )
        del logits, tokens, nxt
        if device == "mps" and (b0 // BATCH) % 32 == 0:
            torch.mps.empty_cache()
        for r, i in enumerate(idx):
            k = lens[r]
            if k < MIN_WORDS:
                continue
            seq = np.asarray(arr[starts[i]:starts[i] + k + 1], dtype=np.int64)
            words = seq[1:]
            # neural: position p predicts token p+1; the last word (if the sentence fills the window) is unscored
            m = min(k, n - 1)
            ours = ours_all[r]
            total, count = 0.0, 0
            h1, h2 = None, start_id
            for p in range(m):
                w = int(words[p])
                aw = int(mobile.map[w]) if w >= scorer.n_specials else -1
                if aw >= 0:
                    total += mobile.logp(h1, h2, aw) - float(ours[p])
                    count += 1
                h1, h2 = h2, (aw if aw >= 0 else unk_a)
            if count >= MIN_WORDS:
                out_scores[i] = total / count
    return starts, ends, out_scores


def score(args):
    OUT.mkdir(parents=True, exist_ok=True)
    scorer = le.Scorer(args.checkpoint.resolve())
    torch.set_num_threads(args.threads)
    words = [w for w, _ in sorted(scorer.ids.items(), key=lambda x: x[1])]
    started = time.time()
    mobile = Mobile(Arpa(args.arpa), words)
    print(f"mobile model loaded ({time.time() - started:.0f} s)", flush=True)
    files = sorted(TOKENS_DIR.glob("*.npy"))[: args.shards]
    for path in files:
        out = OUT / f"{path.stem}.npz"
        if out.exists():
            print(f"{path.stem}: done before")
            continue
        t = time.time()
        starts, ends, s = score_shard(path, scorer, mobile, args.device)
        # Again here: the folder sync removed the still-empty folder while the first shard ran
        # (2026-11-26).
        OUT.mkdir(parents=True, exist_ok=True)
        np.savez(out, starts=starts, ends=ends, scores=s)
        ok = s[~np.isnan(s)]
        print(f"{path.stem}: {len(s):,} sentences, {len(ok):,} scored, {time.time() - t:.0f} s; "
              f"score p50 {np.median(ok):.2f}, p90 {np.percentile(ok, 90):.2f}, p99 {np.percentile(ok, 99):.2f}",
              flush=True)


def default_device() -> str:
    if torch.cuda.is_available():
        return "cuda"
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def sample(args):
    from .lm_data import load_vocab
    vocab = load_vocab()
    words = {i: w for w, i in vocab.items()}
    n_specials = 9 if words.get(3) == "<unk-cap>" else 3
    for out in sorted(OUT.glob("*.npz"))[:1]:
        z = np.load(out)
        arr = np.load(TOKENS_DIR / f"{out.stem}.npy", mmap_mode="r")
        s, starts, ends = z["scores"], z["starts"], z["ends"]
        ok = np.flatnonzero(~np.isnan(s))
        order = ok[np.argsort(s[ok])[::-1]]
        rng = np.random.default_rng(1)
        print(f"{out.stem}: {len(ok):,} scored sentences")
        for lo, hi in [(0, 0.01), (0.01, 0.05), (0.05, 0.10), (0.10, 0.25), (0.25, 0.50), (0.50, 0.90), (0.90, 1.0)]:
            band = order[int(lo * len(order)):max(int(hi * len(order)), int(lo * len(order)) + 1)]
            print(f"\n== top {100 * lo:g}–{100 * hi:g} % (score {s[band[-1]]:.2f} to {s[band[0]]:.2f})")
            for i in rng.choice(band, min(args.per, len(band)), replace=False):
                seq = arr[starts[i] + 1:ends[i]]
                print("  ", " ".join(words.get(int(t), "?") if int(t) >= n_specials else words.get(int(t), "<unk>") for t in seq[:30]))


def build(args):
    from .lm_train import DEFAULTS
    parts, count, total = [], 0, 0
    for out in sorted(OUT.glob("*.npz")):
        z = np.load(out)
        arr = np.load(TOKENS_DIR / f"{out.stem}.npy", mmap_mode="r")
        cut = int(len(arr) * (1 - DEFAULTS["val_fraction"]))
        starts, ends = z["starts"], z["ends"]  # read once: indexing an NpzFile reloads the array
        s = np.nan_to_num(z["scores"], nan=-np.inf)
        keep = np.flatnonzero((s >= args.min_score) & (ends <= cut))
        total += len(s)
        count += len(keep)
        data = np.asarray(arr)
        parts.extend(data[starts[i]:ends[i]].copy() for i in keep)
        print(f"{out.stem}: {len(keep):,} of {len(s):,} sentences", flush=True)
    rng = np.random.default_rng(1)
    order = rng.permutation(len(parts))  # mixed across shards, so the held-out tail isn't one shard
    out = np.concatenate([parts[i] for i in order]).astype(np.uint16)
    SELECTED.parent.mkdir(parents=True, exist_ok=True)
    np.save(SELECTED, out)
    words = int((out != BOS).sum())
    print(f"{count:,} of {total:,} sentences ({100 * count / total:.1f} %), {words:,} words -> {SELECTED}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("score")
    p.add_argument("checkpoint", type=Path)
    p.add_argument("--arpa", type=Path, default=ARPA)
    p.add_argument("--shards", type=int, default=1)
    p.add_argument("--threads", type=int, default=8)
    p.add_argument("--device", default=default_device())
    p = sub.add_parser("sample")
    p.add_argument("--per", type=int, default=12)
    p = sub.add_parser("build")
    p.add_argument("--min-score", type=float, default=0.0)
    args = parser.parse_args()
    {"score": score, "sample": sample, "build": build}[args.cmd](args)


if __name__ == "__main__":
    main()
