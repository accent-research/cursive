"""Re-ranking decoder (plan: docs/training-plan.md → Re-ranking decoder, 2026-11-14).

The word search keeps 16 candidates; this model rescores them from the encoder's hidden states
(the encoder stays frozen), each candidate's letters as their keys' centres through the
encoder's cosine basis (layout-free, like the encoder), plus the search's own evidence for it:
its score, its context-model log probability and its rank. Trained with a softmax over the
search's own candidates, in context, on every layout (the rare ones repeated).

    uv run python -m cursive_train.data swipe1-train            # cache with prompt sentences (once)
    uv run python -m cursive_train.rerank mine --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
    uv run python -m cursive_train.rerank mine-eval --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
    uv run python -m cursive_train.rerank train --epochs 8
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
from .data import DISTANCE_CODE, LANGUAGES, SwipeSet, select
from .evalset import EVAL_DIR
from .layouts import LAYOUT_NAMES, MAX_KEYS, load_all, layout_table
from .model import EncoderConfig, SwipeEncoder
from .paths import DATA_DIR, RUNS_DIR, TRAINING_DIR

CANDIDATES = 16
MAX_LETTERS = 24
FEATURES = 4  # score − best score, context log prob / 14, has context, rank / 16
MINED_DIR = DATA_DIR / "rerank"
EVAL_SETS = ("swipe1-dev", "swipe1-test", "kasroz", "clearflow")
ENCODER = TRAINING_DIR / "runs/multilayout/20261112T231649Z/best.pt"
# Training sources: a share of swipe-1 (QWERTY), and swipe-5's English swipes on the other
# layouts except KASROZ and ClearFlow (held out for the test sets, as for the encoder).
TRAIN_SOURCES = (
    ("swipe1-train", {"fraction": 0.4}),
    ("swipe5", {"exclude_layouts": ["qwerty", "kasroz", "clearflow"], "languages": ["en"],
                "max_distance": DISTANCE_CODE - 1}),
    ("swipe5", {"layouts": ["qwerty"], "languages": ["en"], "max_distance": DISTANCE_CODE - 1}),
)
RARE_LAYOUT_REPEAT = 10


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
    """Scores the search's candidates for a swipe: letters (as key centres) attend to the
    encoder's 32 hidden steps; the pooled result and the search's own evidence give one score."""

    def __init__(self, hidden: int, basis: int, width: int = 128, layers: int = 2, heads: int = 4):
        super().__init__()
        self.letter = nn.Linear(basis, width)
        self.position = nn.Embedding(MAX_LETTERS, width)
        self.memory = nn.Linear(hidden, width)
        self.step = nn.Embedding(bs.STEPS, width)
        layer = nn.TransformerDecoderLayer(width, heads, 4 * width, dropout=0.1, batch_first=True, norm_first=True)
        self.decoder = nn.TransformerDecoder(layer, layers)
        self.features = nn.Linear(FEATURES, width)
        self.out = nn.Sequential(nn.Linear(2 * width, width), nn.GELU(), nn.Linear(width, 1))

    def forward(self, hidden, letters, mask, features):
        """hidden [B, 32, H]; letters [B, C, L, N²]; mask [B, C, L]; features [B, C, FEATURES]."""
        b, c, length, _ = letters.shape
        memory = self.memory(hidden) + self.step.weight
        memory = memory.unsqueeze(1).expand(-1, c, -1, -1).reshape(b * c, bs.STEPS, -1)
        tokens = self.letter(letters) + self.position.weight[:length]
        flat_mask = mask.reshape(b * c, length)
        x = self.decoder(tokens.reshape(b * c, length, -1), memory, tgt_key_padding_mask=~flat_mask)
        weights = flat_mask.unsqueeze(-1).to(x.dtype)
        pooled = (x * weights).sum(1) / weights.sum(1).clamp(min=1)
        joined = torch.cat([pooled, self.features(features.reshape(b * c, FEATURES))], dim=-1)
        return self.out(joined).view(b, c)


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


def feature_rows(cands: list) -> np.ndarray:
    """[C, FEATURES] for one swipe's candidates [(key, score, context log prob | None), …]."""
    best = cands[0][1] if cands else 0.0
    rows = np.zeros((len(cands), FEATURES), dtype=np.float32)
    for j, (_, score, context) in enumerate(cands):
        rows[j] = [max(score - best, -30.0) / 10, (max(context, -14.0) / 14) if context is not None else 0.0,
                   1.0 if context is not None else 0.0, j / CANDIDATES]
    return rows


# MARK: - Mining candidates


_W: dict = {}


def _init(lexicon: Path, ngram: Path | None, extra: list[str]):
    _W["trie"] = bs.Trie.load(lexicon)
    _W["extra"] = bs.Trie.build(extra) if extra else None
    _W["ngram"] = bs.NGram(ngram, lexicon) if ngram else None


def _candidates(job):
    """The search's top distinct keys for one swipe, best first, as (key, score, context log
    prob or None); in context when the swipe has one, as the keyboard ranks them."""
    lp, letter_class, context, alpha = job
    cands = bs.search(_W["trie"], lp, letter_class, bs.ENCODER_ONLY)
    if _W["extra"] is not None:
        cands += bs.search(_W["extra"], lp, letter_class, bs.ENCODER_ONLY)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    scored = [(s, score, None) for s, _, _, _, score in cands]
    if _W["ngram"] is not None and context is not None:
        first, second = _W["ngram"].context(context)
        scored = []
        for s, _, _, _, score in cands:
            lm = _W["ngram"].score(s, first, second)
            scored.append((s, score + alpha * max(lm, -14.0), lm))
        scored.sort(key=lambda c: c[1], reverse=True)
    out, seen = [], set()
    for spelling, score, lm in scored:
        k = bs.key(spelling)
        if k and k not in seen:
            seen.add(k)
            out.append((k, float(score), None if lm is None else float(lm)))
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
    classes = [letter_classes(layouts[name].letters) for name in LAYOUT_NAMES]
    start = time.time()
    all_points, all_layouts, all_words, all_cands = [], [], [], []
    for source, spec in TRAIN_SOURCES:
        if source == "swipe1-train":
            spec = spec | {"fraction": args.fraction}
        data = select(SwipeSet.load(source), spec, seed=args.seed)
        if args.limit:
            data = data.subset(np.arange(min(args.limit, len(data))))
        points = data.points.transpose(0, 2, 1).astype(np.float32)
        lay = data.layout.astype(np.int64)
        lps = emissions(encoder, points, table[lay], kmask[lay], device)
        labels, lengths = data.padded_labels()
        words = ["".join(layouts[LAYOUT_NAMES[l]].letters[k] for k in row[:n]) for row, n, l in zip(labels, lengths, lay)]
        contexts = data.contexts()
        ctx = [bs.context_words(t) for t in contexts] if contexts is not None else [None] * len(data)
        jobs = ((lps[i], classes[lay[i]], ctx[i], args.alpha) for i in range(len(data)))
        with mp.Pool(args.workers, initializer=_init, initargs=(bs.LEXICON, args.ngram, [])) as pool:
            mined = pool.map(_candidates, jobs, chunksize=256)
        found = np.mean([w in [k for k, *_ in c] for c, w in zip(mined, words)])
        print(f"{source} {spec}: {len(data):,} swipes, true word among candidates {found:.1%}, "
              f"context {'yes' if contexts is not None else 'no'}", flush=True)
        all_points.append(points)
        all_layouts.append(lay)
        all_words += words
        all_cands += mined
    MINED_DIR.mkdir(parents=True, exist_ok=True)
    out = MINED_DIR / "train-multilayout.npz"
    np.savez_compressed(out, points=np.concatenate(all_points), layout=np.concatenate(all_layouts),
                        words=np.array(all_words), candidates=np.array([json.dumps(c) for c in all_cands]))
    print(f"{out.name}: {len(all_words):,} swipes, {time.time() - start:.0f} s", flush=True)


def mine_eval(args):
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    main_trie = bs.Trie.load(bs.LEXICON)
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
        # Each set's words the dictionary lacks are searched too, as the Swift harness does.
        missing = sorted({w for w in words if not main_trie.has(w)})
        jobs = ((lps[i], classes, contexts[i], args.alpha) for i in range(count))
        with mp.Pool(args.workers, initializer=_init, initargs=(bs.LEXICON, args.ngram, missing)) as pool:
            mined = pool.map(_candidates, jobs, chunksize=64)
        MINED_DIR.mkdir(parents=True, exist_ok=True)
        (MINED_DIR / f"eval-{name}.json").write_text(json.dumps({
            "words": [bs.key(w) or w for w in words], "candidates": mined,
            "layout": meta["layout"], "letters": meta["letters"]}))
        top1 = np.mean([bool(c) and c[0][0] == (bs.key(w) or w) for c, w in zip(mined, words)])
        print(f"{name}: {count:,} swipes, search top-1 in context {top1:.2%}", flush=True)


# MARK: - Training and scoring


def basis_of(encoder: SwipeEncoder, centres: torch.Tensor) -> torch.Tensor:
    """[..., 2] key centres → [..., N²] cosine basis (the encoder's own, eq. 1)."""
    shape = centres.shape[:-1]
    return encoder.basis(centres.reshape(1, -1, 2)).reshape(*shape, -1)


def batch_inputs(groups: list[list], layout_idx: np.ndarray, layouts, encoder, device):
    """Candidate lists (padded to CANDIDATES) → letters, mask, features, candidate mask."""
    n = len(groups)
    letters = np.zeros((n, CANDIDATES, MAX_LETTERS, 2), dtype=np.float32)
    mask = np.zeros((n, CANDIDATES, MAX_LETTERS), dtype=bool)
    feats = np.zeros((n, CANDIDATES, FEATURES), dtype=np.float32)
    present = np.zeros((n, CANDIDATES), dtype=bool)
    for row, cands in enumerate(groups):
        feats[row, : len(cands)] = feature_rows(cands)
        present[row, : len(cands)] = True
    for lay in np.unique(layout_idx):
        rows = np.flatnonzero(layout_idx == lay)
        layout = layouts[LAYOUT_NAMES[lay]]
        words = [[k for k, *_ in groups[r]] + [""] * (CANDIDATES - len(groups[r])) for r in rows]
        l, m = letter_inputs(words, layout.keys, layout.letters)
        letters[rows], mask[rows] = l, m
    t = lambda a: torch.from_numpy(a).to(device)
    return basis_of(encoder, t(letters)), t(mask), t(feats), t(present)


def score_set(model, encoder, name: str, device, layouts):
    """Per swipe: search scores, model scores (aligned), and the true word's index (-1 if absent)."""
    data = json.loads((MINED_DIR / f"eval-{name}.json").read_text())
    folder = EVAL_DIR / name
    count = len(data["words"])
    points = np.fromfile(folder / "points.f32", dtype="<f4")[: count * 128].reshape(count, 2, 64)
    lay = LAYOUT_NAMES.index(data["layout"])
    searched, decoded, truth = [], [], []
    model.eval()
    for start in range(0, count, 512):
        idx = list(range(start, min(start + 512, count)))
        groups = [data["candidates"][i] for i in idx]
        letters, mask, feats, _ = batch_inputs(groups, np.full(len(idx), lay), layouts, encoder, device)
        with torch.no_grad():
            h = encoder.hidden(torch.from_numpy(points[start : start + len(idx)]).to(device))
            s = model(h, letters, mask, feats)
        for row, i in enumerate(idx):
            cands = data["candidates"][i]
            searched.append(np.array([c[1] for c in cands], dtype=np.float32))
            decoded.append(s[row, : len(cands)].float().cpu().numpy())
            keys = [c[0] for c in cands]
            truth.append(keys.index(data["words"][i]) if data["words"][i] in keys else -1)
    return searched, decoded, truth


BETAS = (0, 0.25, 0.5, 1, 2, 4, 8, float("inf"))  # ∞: the model's score alone


def top_k(searched, decoded, truth, beta: float, k: int) -> float:
    hits = 0
    for s, d, t in zip(searched, decoded, truth):
        if t < 0 or len(s) == 0:
            continue
        final = d if beta == float("inf") else s + beta * d
        hits += t in np.argsort(-final)[:k]
    return 100 * hits / len(truth)


def train(args):
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    for p in encoder.parameters():
        p.requires_grad_(False)
    layouts = load_all()
    mined = np.load(MINED_DIR / args.mined, allow_pickle=False)
    words = [str(w) for w in mined["words"]]
    cands = [json.loads(str(c)) for c in mined["candidates"]]
    # Only swipes whose word the search found: reranking can't fix the others.
    usable = np.array([w in [k for k, *_ in c] for c, w in zip(cands, words)])
    lay_all = mined["layout"]
    pool = np.flatnonzero(usable)
    rare = pool[lay_all[pool] != LAYOUT_NAMES.index("qwerty")]
    pool = np.concatenate([pool] + [rare] * (RARE_LAYOUT_REPEAT - 1))
    points = torch.from_numpy(mined["points"])
    hidden_dim = encoder.cfg.head_width
    model = Reranker(hidden_dim, encoder.cfg.dct ** 2, width=args.width, layers=args.layers).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    steps = args.epochs * (len(pool) // args.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=args.lr, total_steps=max(steps, 1), pct_start=0.05)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = RUNS_DIR / "rerank" / stamp
    run_dir.mkdir(parents=True, exist_ok=True)
    log = {"args": {k: str(v) for k, v in vars(args).items()}, "swipes": len(words), "usable": int(usable.sum()),
           "rare_layout_swipes": len(rare), "parameters": sum(p.numel() for p in model.parameters()), "epochs": []}
    print(f"{len(words):,} mined, {usable.sum():,} usable ({len(rare):,} on other layouts, ×{RARE_LAYOUT_REPEAT}), "
          f"{log['parameters']:,} parameters, {steps:,} steps on {device}", flush=True)
    rng = np.random.default_rng(0)
    best_dev, step = -1.0, 0
    for epoch in range(args.epochs):
        model.train()
        order = rng.permutation(pool)
        total, seen, start = 0.0, 0, time.time()
        for b in range(0, len(order) - args.batch + 1, args.batch):
            idx = order[b : b + args.batch]
            groups = [cands[i] for i in idx]
            targets = [[k for k, *_ in cands[i]].index(words[i]) for i in idx]
            letters, mask, feats, present = batch_inputs(groups, lay_all[idx], layouts, encoder, device)
            with torch.no_grad():
                h = encoder.hidden(points[idx].to(device))
            scores = model(h, letters, mask, feats).masked_fill(~present, -1e4)
            loss = F.cross_entropy(scores, torch.tensor(targets, device=device))
            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            step += 1
            total += loss.item() * len(idx)
            seen += len(idx)
            if step % 500 == 0:
                print(f"epoch {epoch} step {step} loss {total / seen:.4f}", flush=True)
        s, d, t = score_set(model, encoder, "swipe1-dev", device, layouts)
        dev = {str(beta): top_k(s, d, t, beta, 1) for beta in BETAS}
        best = max(dev, key=dev.get)
        log["epochs"].append({"epoch": epoch, "loss": total / max(seen, 1), "seconds": time.time() - start,
                              "dev_top1": dev, "best_beta": best})
        print(f"epoch {epoch}: loss {total / max(seen, 1):.4f}, {time.time() - start:.0f} s, dev top-1 by β {dev}", flush=True)
        state = {"model": model.state_dict(), "width": args.width, "layers": args.layers, "hidden": hidden_dim,
                 "basis": encoder.cfg.dct ** 2, "beta": best, "epoch": epoch}
        torch.save(state, run_dir / "last.pt")
        if dev[best] > best_dev:
            best_dev = dev[best]
            torch.save(state, run_dir / "best.pt")
        (run_dir / "log.json").write_text(json.dumps(log, indent=1))
    state = torch.load(run_dir / "best.pt", map_location=device, weights_only=False)
    model.load_state_dict(state["model"])
    beta = float(state["beta"])
    for name in EVAL_SETS[1:]:
        s, d, t = score_set(model, encoder, name, device, layouts)
        row = {f"top{k}": (top_k(s, d, t, 0, k), top_k(s, d, t, beta, k)) for k in (1, 3)}
        log.setdefault("tests", {})[name] = row
        print(f"{name}: top-1 {row['top1'][0]:.2f} → {row['top1'][1]:.2f} %, "
              f"top-3 {row['top3'][0]:.2f} → {row['top3'][1]:.2f} % (β {beta}, epoch {state['epoch']})", flush=True)
    (run_dir / "log.json").write_text(json.dumps(log, indent=1))


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("mine", "mine-eval", "train"):
        p = sub.add_parser(name)
        p.add_argument("--encoder", type=Path, default=ENCODER)
        p.add_argument("--device")
        p.add_argument("--workers", type=int, default=mp.cpu_count())
    for name in ("mine", "mine-eval"):
        sub.choices[name].add_argument("--ngram", type=Path, required=True)
        sub.choices[name].add_argument("--alpha", type=float, default=0.4)
    sub.choices["mine"].add_argument("--seed", type=int, default=0)
    sub.choices["mine"].add_argument("--fraction", type=float, default=0.4, help="share of swipe-1 train")
    sub.choices["mine"].add_argument("--limit", type=int, help="at most this many swipes per source (smoke tests)")
    sub.choices["mine-eval"].add_argument("--sets", nargs="*", default=list(EVAL_SETS))
    sub.choices["mine-eval"].add_argument("--limit", type=int)
    t = sub.choices["train"]
    t.add_argument("--mined", default="train-multilayout.npz")
    t.add_argument("--epochs", type=int, default=8)
    t.add_argument("--batch", type=int, default=256)
    t.add_argument("--lr", type=float, default=1e-3)
    t.add_argument("--width", type=int, default=128)
    t.add_argument("--layers", type=int, default=2)
    args = parser.parse_args()
    {"mine": mine, "mine-eval": mine_eval, "train": train}[args.cmd](args)


if __name__ == "__main__":
    main()
