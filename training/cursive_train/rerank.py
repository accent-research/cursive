"""Re-ranking decoder (plan: docs/training-plan.md → Re-ranking decoder, 2026-11-14).

The word search keeps 16 candidates; this model rescores them from the encoder's hidden states
(the encoder stays frozen). Each candidate's letters go in as their keys' centres through the
encoder's cosine basis, so it is layout-free like the encoder. Trained with a softmax over the
true word and hard negatives: the words our own search ranks near it.

    # 1. Mine candidates for training swipes (encoder + search, many CPU workers)
    uv run python -m cursive_train.rerank mine --source swipe1-train --fraction 0.3
    # 2. Mine candidates with final scores for the evaluation sets (in context)
    uv run python -m cursive_train.rerank mine-eval --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
    # 3. Train, then score: β tuned on swipe1-dev, reported on the test sets
    uv run python -m cursive_train.rerank train --epochs 4
"""
import argparse
import json
import multiprocessing as mp
import time
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from . import beamsearch as bs
from .data import SwipeSet, select
from .evalset import EVAL_DIR
from .layouts import LAYOUT_NAMES, MAX_KEYS, load_all, layout_table
from .model import EncoderConfig, SwipeEncoder
from .paths import DATA_DIR, RUNS_DIR, TRAINING_DIR

CANDIDATES = 16
MAX_LETTERS = 24
MINED_DIR = DATA_DIR / "rerank"
EVAL_SETS = ("swipe1-dev", "swipe1-test", "kasroz", "clearflow")
ENCODER = TRAINING_DIR / "runs/multilayout/20261112T231649Z/best.pt"


def pick_device(name: str | None) -> torch.device:
    if name:
        return torch.device(name)
    return torch.device("cuda" if torch.cuda.is_available() else "mps" if torch.backends.mps.is_available() else "cpu")


def load_encoder(path: Path, device: torch.device) -> SwipeEncoder:
    state = torch.load(path, map_location="cpu", weights_only=False)
    cfg = {k: tuple(v) if isinstance(v, list) else v for k, v in state["model_config"].items()}
    model = SwipeEncoder(EncoderConfig(**cfg))
    model.load_state_dict(state["model"])
    return model.to(device).eval()


# MARK: - The model


class Reranker(nn.Module):
    """Scores candidate words for a swipe: letters (as key centres) attend to the encoder's
    32 hidden steps; mean-pooled to one number per candidate."""

    def __init__(self, hidden: int, basis: int, width: int = 128, layers: int = 2, heads: int = 4):
        super().__init__()
        self.letter = nn.Linear(basis, width)
        self.position = nn.Embedding(MAX_LETTERS, width)
        self.memory = nn.Linear(hidden, width)
        self.step = nn.Embedding(bs.STEPS, width)
        layer = nn.TransformerDecoderLayer(width, heads, 4 * width, dropout=0.1, batch_first=True, norm_first=True)
        self.decoder = nn.TransformerDecoder(layer, layers)
        self.out = nn.Linear(width, 1)

    def forward(self, hidden, letters, mask):
        """hidden [B, 32, H]; letters [B, C, L, N²] (basis of each letter's key); mask [B, C, L]."""
        b, c, length, _ = letters.shape
        memory = self.memory(hidden) + self.step.weight
        memory = memory.unsqueeze(1).expand(-1, c, -1, -1).reshape(b * c, bs.STEPS, -1)
        tokens = self.letter(letters) + self.position.weight[:length]
        flat_mask = mask.reshape(b * c, length)
        x = self.decoder(tokens.reshape(b * c, length, -1), memory, tgt_key_padding_mask=~flat_mask)
        weights = flat_mask.unsqueeze(-1).to(x.dtype)
        pooled = (x * weights).sum(1) / weights.sum(1).clamp(min=1)
        return self.out(pooled).view(b, c)


def letter_inputs(words: list[list[str]], keys: np.ndarray, letters: str) -> tuple[np.ndarray, np.ndarray]:
    """Candidate words → [B, C, L, 2] key centres and [B, C, L] mask, for one layout."""
    index = {ch: i for i, ch in enumerate(letters)}
    b, c = len(words), max(len(w) for w in words)
    out = np.zeros((b, c, MAX_LETTERS, 2), dtype=np.float32)
    mask = np.zeros((b, c, MAX_LETTERS), dtype=bool)
    for i, cands in enumerate(words):
        for j, word in enumerate(cands):
            slots = [index[ch] for ch in word[:MAX_LETTERS] if ch in index]
            out[i, j, : len(slots)] = keys[slots, :2]
            mask[i, j, : len(slots)] = True
    return out, mask


# MARK: - Mining candidates


_W: dict = {}


def _init(lexicon: Path, ngram: Path | None):
    _W["trie"] = bs.Trie.load(lexicon)
    _W["ngram"] = bs.NGram(ngram, lexicon) if ngram else None


def _candidates(job):
    """Top distinct keys for one swipe as (key, score), best first; in context if given."""
    lp, letter_class, context, alpha = job
    cands = bs.search(_W["trie"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    if _W["ngram"] is not None and context is not None:
        first, second = _W["ngram"].context(context)
        cands = [(s, f, n, ctc, score + alpha * max(_W["ngram"].score(s, first, second), -14.0))
                 for s, f, n, ctc, score in cands]
        cands.sort(key=lambda c: c[4], reverse=True)
    out, seen = [], set()
    for spelling, *_, score in cands:
        k = bs.key(spelling)
        if k and k not in seen:
            seen.add(k)
            out.append((k, float(score)))
        if len(out) == CANDIDATES:
            break
    return out


@torch.no_grad()
def emissions(encoder, points: np.ndarray, keys: np.ndarray, mask: np.ndarray, device) -> np.ndarray:
    out = []
    for start in range(0, len(points), 4096):
        p = torch.from_numpy(points[start : start + 4096]).to(device)
        n = len(p)
        k = torch.from_numpy(keys[start : start + n, :, :2]).to(device)
        m = torch.from_numpy(mask[start : start + n]).to(device)
        out.append(encoder(p, k, m).float().cpu().numpy())
    return np.concatenate(out)


def letter_classes(letters: str) -> list[int | None]:
    classes: list[int | None] = [None] * 26
    for slot, ch in enumerate(letters):
        if "a" <= ch <= "z":
            classes[ord(ch) - 97] = slot
    return classes


def mine(args):
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    layouts = load_all()
    table, kmask = layout_table(layouts)
    data = select(SwipeSet.load(args.source), {"fraction": args.fraction}, seed=args.seed)
    points = data.points.transpose(0, 2, 1).astype(np.float32)  # [N, 2, 64]
    lay = data.layout.astype(np.int64)
    start = time.time()
    lps = emissions(encoder, points, table[lay], kmask[lay], device)
    labels, lengths = data.padded_labels()
    words = ["".join(layouts[LAYOUT_NAMES[l]].letters[k] for k in row[:n]) for row, n, l in zip(labels, lengths, lay)]
    classes = [letter_classes(layouts[name].letters) for name in LAYOUT_NAMES]
    jobs = ((lps[i], classes[lay[i]], None, 0.0) for i in range(len(data)))
    with mp.Pool(args.workers, initializer=_init, initargs=(bs.LEXICON, None)) as pool:
        mined = pool.map(_candidates, jobs, chunksize=256)
    negatives = [[k for k, _ in c if k != w][: CANDIDATES - 1] for c, w in zip(mined, words)]
    MINED_DIR.mkdir(parents=True, exist_ok=True)
    out = MINED_DIR / f"{args.source}-{args.fraction}.npz"
    np.savez_compressed(out, points=points, layout=lay, words=np.array(words), negatives=np.array(
        ["\n".join(n) for n in negatives]))
    found = sum(w in [k for k, _ in c] for c, w in zip(mined, words)) / len(words)
    print(f"{out.name}: {len(words):,} swipes, true word among candidates {found:.1%}, {time.time() - start:.0f} s")


def mine_eval(args):
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    for name in args.sets:
        folder = EVAL_DIR / name
        meta = json.loads((folder / "meta.json").read_text())
        count = min(meta["count"], args.limit or meta["count"])
        points = np.fromfile(folder / "points.f32", dtype="<f4")[: count * 128].reshape(count, 2, 64)
        keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(MAX_KEYS, 2)
        kmask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(bool)
        keys4 = np.zeros((MAX_KEYS, 4), dtype=np.float32)
        keys4[:, :2] = keys
        lps = emissions(encoder, points, np.broadcast_to(keys4, (count, MAX_KEYS, 4)).copy(),
                        np.broadcast_to(kmask, (count, MAX_KEYS)).copy(), device)
        words = (folder / "words.txt").read_text().split("\n")[:count]
        contexts = [bs.context_words(t) for t in (folder / "context.txt").read_text().split("\n")[:count]]
        classes = letter_classes(meta["letters"])
        jobs = ((lps[i], classes, contexts[i], args.alpha) for i in range(count))
        main_trie = bs.Trie.load(bs.LEXICON)
        missing = sorted({w for w in words if not main_trie.has(w)})
        lexicon = bs.LEXICON
        with mp.Pool(args.workers, initializer=_init, initargs=(lexicon, args.ngram)) as pool:
            mined = pool.map(_candidates, jobs, chunksize=64)
        out = MINED_DIR / f"eval-{name}.json"
        MINED_DIR.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps({"words": [bs.key(w) or w for w in words], "candidates": mined,
                                   "layout": meta["layout"], "letters": meta["letters"],
                                   "missing_from_lexicon": len(missing)}))
        top1 = np.mean([bool(c) and c[0][0] == (bs.key(w) or w) for c, w in zip(mined, words)])
        print(f"{name}: {count:,} swipes, search top-1 {top1:.2%} (words not in the lexicon: {len(missing)})")


# MARK: - Training and scoring


def basis_of(encoder: SwipeEncoder, centres: torch.Tensor) -> torch.Tensor:
    """[..., 2] key centres → [..., N²] cosine basis (the encoder's own, eq. 1)."""
    shape = centres.shape[:-1]
    return encoder.basis(centres.reshape(1, -1, 2)).reshape(*shape, -1)


@torch.no_grad()
def hidden_of(encoder: SwipeEncoder, points: torch.Tensor) -> torch.Tensor:
    return encoder.hidden(points)


def score_set(model, encoder, name: str, device, limit: int | None = None):
    """Per swipe: search scores, decoder scores (aligned), and the true word's index (-1 if absent)."""
    data = json.loads((MINED_DIR / f"eval-{name}.json").read_text())
    folder = EVAL_DIR / name
    count = len(data["words"]) if not limit else min(limit, len(data["words"]))
    points = np.fromfile(folder / "points.f32", dtype="<f4")[: count * 128].reshape(count, 2, 64)
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(MAX_KEYS, 2)
    searched, decoded, truth = [], [], []
    model.eval()
    for start in range(0, count, 512):
        idx = range(start, min(start + 512, count))
        cands = [[k for k, _ in data["candidates"][i]] or [""] for i in idx]
        width = max(len(c) for c in cands)
        cands = [c + [""] * (width - len(c)) for c in cands]
        letters, mask = letter_inputs(cands, keys, data["letters"])
        with torch.no_grad():
            h = hidden_of(encoder, torch.from_numpy(points[start : start + len(idx)]).to(device))
            s = model(h, basis_of(encoder, torch.from_numpy(letters).to(device)), torch.from_numpy(mask).to(device))
        for row, i in enumerate(idx):
            n = len(data["candidates"][i])
            searched.append(np.array([sc for _, sc in data["candidates"][i]], dtype=np.float32))
            decoded.append(s[row, :n].float().cpu().numpy())
            keys_i = [k for k, _ in data["candidates"][i]]
            truth.append(keys_i.index(data["words"][i]) if data["words"][i] in keys_i else -1)
    return searched, decoded, truth


def top_k(searched, decoded, truth, beta: float, k: int) -> float:
    hits = 0
    for s, d, t in zip(searched, decoded, truth):
        if t < 0 or len(s) == 0:
            continue
        order = np.argsort(-(s + beta * d))
        hits += t in order[:k]
    return 100 * hits / len(truth)


def train(args):
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    for p in encoder.parameters():
        p.requires_grad_(False)
    layouts = load_all()
    mined = np.load(MINED_DIR / args.mined, allow_pickle=False)
    points = torch.from_numpy(mined["points"])
    lay = mined["layout"]
    words = [str(w) for w in mined["words"]]
    negatives = [str(n).split("\n") if str(n) else [] for n in mined["negatives"]]
    hidden_dim = encoder.cfg.head_width
    model = Reranker(hidden_dim, encoder.cfg.dct ** 2, width=args.width, layers=args.layers).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    steps = args.epochs * (len(words) // args.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=args.lr, total_steps=max(steps, 1), pct_start=0.05)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = RUNS_DIR / "rerank" / stamp
    run_dir.mkdir(parents=True, exist_ok=True)
    log = {"args": {k: str(v) for k, v in vars(args).items()}, "swipes": len(words),
           "parameters": sum(p.numel() for p in model.parameters()), "epochs": []}
    print(f"{len(words):,} training swipes, {log['parameters']:,} parameters, {steps:,} steps on {device}")
    rng = np.random.default_rng(0)
    step = 0
    for epoch in range(args.epochs):
        model.train()
        order = rng.permutation(len(words))
        total, seen, start = 0.0, 0, time.time()
        for b in range(0, len(order) - args.batch + 1, args.batch):
            idx = order[b : b + args.batch]
            groups, targets = [], []
            for i in idx:
                cands = [words[i]] + negatives[i][: CANDIDATES - 1]
                perm = rng.permutation(len(cands))
                groups.append([cands[p] for p in perm] + [""] * (CANDIDATES - len(cands)))
                targets.append(int(np.flatnonzero(perm == 0)[0]))
            # Each swipe's layout: group the batch's letters by layout.
            letters = np.zeros((len(idx), CANDIDATES, MAX_LETTERS, 2), dtype=np.float32)
            mask = np.zeros((len(idx), CANDIDATES, MAX_LETTERS), dtype=bool)
            for name_i in np.unique(lay[idx]):
                rows = np.flatnonzero(lay[idx] == name_i)
                layout = layouts[LAYOUT_NAMES[name_i]]
                l, m = letter_inputs([groups[r] for r in rows], layout.keys, layout.letters)
                letters[rows], mask[rows] = l, m
            h = hidden_of(encoder, points[idx].to(device))
            scores = model(h, basis_of(encoder, torch.from_numpy(letters).to(device)), torch.from_numpy(mask).to(device))
            scores = scores.masked_fill(~torch.from_numpy(mask.any(-1)).to(device), -1e4)
            loss = F.cross_entropy(scores, torch.tensor(targets, device=device))
            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            step += 1
            total += loss.item() * len(idx)
            seen += len(idx)
            if step % 200 == 0:
                print(f"epoch {epoch} step {step} loss {total / seen:.4f}", flush=True)
        # Dev: β swept on the dev fifth, in context.
        searched, decoded, truth = score_set(model, encoder, "swipe1-dev", device, args.eval_limit)
        betas = [0, 0.25, 0.5, 1, 2, 4, 8]
        dev = {b: top_k(searched, decoded, truth, b, 1) for b in betas}
        best = max(dev, key=dev.get)
        log["epochs"].append({"epoch": epoch, "loss": total / max(seen, 1), "seconds": time.time() - start,
                              "dev_top1": dev, "best_beta": best})
        print(f"epoch {epoch}: loss {total / max(seen, 1):.4f}, dev top-1 by β {dev}", flush=True)
        torch.save({"model": model.state_dict(), "width": args.width, "layers": args.layers,
                    "hidden": hidden_dim, "basis": encoder.cfg.dct ** 2, "beta": best, "epoch": epoch},
                   run_dir / "last.pt")
        (run_dir / "log.json").write_text(json.dumps(log, indent=1))
    beta = log["epochs"][-1]["best_beta"]
    for name in EVAL_SETS[1:]:
        if not (MINED_DIR / f"eval-{name}.json").exists():
            continue
        s, d, t = score_set(model, encoder, name, device)
        row = {f"top{k}": (top_k(s, d, t, 0, k), top_k(s, d, t, beta, k)) for k in (1, 3)}
        log.setdefault("tests", {})[name] = row
        print(f"{name}: top-1 {row['top1'][0]:.2f} → {row['top1'][1]:.2f} %, top-3 {row['top3'][0]:.2f} → {row['top3'][1]:.2f} % (β {beta})")
    (run_dir / "log.json").write_text(json.dumps(log, indent=1))


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("mine", "mine-eval", "train"):
        p = sub.add_parser(name)
        p.add_argument("--encoder", type=Path, default=ENCODER)
        p.add_argument("--device")
        p.add_argument("--workers", type=int, default=mp.cpu_count())
    sub.choices["mine"].add_argument("--source", default="swipe1-train")
    sub.choices["mine"].add_argument("--fraction", type=float, default=0.3)
    sub.choices["mine"].add_argument("--seed", type=int, default=0)
    sub.choices["mine-eval"].add_argument("--sets", nargs="*", default=list(EVAL_SETS))
    sub.choices["mine-eval"].add_argument("--ngram", type=Path, required=True)
    sub.choices["mine-eval"].add_argument("--alpha", type=float, default=0.4)
    sub.choices["mine-eval"].add_argument("--limit", type=int)
    t = sub.choices["train"]
    t.add_argument("--mined", default="swipe1-train-0.3.npz")
    t.add_argument("--epochs", type=int, default=4)
    t.add_argument("--batch", type=int, default=256)
    t.add_argument("--lr", type=float, default=1e-3)
    t.add_argument("--width", type=int, default=128)
    t.add_argument("--layers", type=int, default=2)
    t.add_argument("--eval-limit", type=int)
    args = parser.parse_args()
    {"mine": mine, "mine-eval": mine_eval, "train": train}[args.cmd](args)


if __name__ == "__main__":
    main()
