"""Train the neural context model (0.5) from a JSON config (training/configs/lm-*.json).

    uv run python -m cursive_train.lm_train configs/lm-smoke.json [--device cuda] [--max-steps N]

Reads the word ids `lm_data tokenize` wrote (CURSIVE_LM_DATA), the last `val_fraction` of each shard
held out. Writes runs/<config name>/<UTC time>/: manifest.json (git commit, config, parameter count,
validation log), best.pt (lowest validation loss). Loss: next-word cross-entropy at every position of
random windows, never predicting <pad>, <s> or <unk>.

Sentence ends (2026-11-28, user: punctuation typed after a swiped word as evidence, "the." → "three."):
with `"end_token": true` the <s> that starts the next sentence is a target too, so the model learns
P(the sentence ends | the words so far). Word probabilities are still read renormalised without it
(the keyboard and `lm_eval` mask <s>), so `val_loss` stays the words-only loss, comparable with
earlier runs; `end_loss` is the cross-entropy at the sentence ends, and their token-weighted mean,
`all_loss`, picks best.pt.

Fine-tuning (2026-11-27, conversational curation step 2): `init` starts from a checkpoint's weights
(a path relative to training/); `selected` mixes in one more token array, `{"path": …, "share": 0.7}`
(relative to CURSIVE_LM_DATA; `lm_select build` writes it): that share of each batch comes from it,
the rest from the general shards. Its last `val_fraction` is held out too; the log then has
`val_loss` (general), `sel_loss` (selected) and their mean, `mix_loss`, which picks best.pt.
"""

import argparse
import json
import math
import shutil
import subprocess
import time
from datetime import UTC, datetime
from pathlib import Path

import numpy as np
import torch
from torch.nn import functional as F

from .lm_data import TOKENS_DIR, VOCAB
from .lm_model import BOS, PAD, UNKNOWN, ContextLM, parameter_count
from .paths import RUNS_DIR, TRAINING_DIR

DEFAULTS = {
    "dim": 64, "layers": 2, "heads": 4, "mlp": None, "context": 16, "dropout": 0.0,
    "vocab": 32768,
    "window": 32, "batch": 256, "steps": 20000, "lr": 3e-3, "warmup": 500, "weight_decay": 0.01,
    "shards": 15, "val_fraction": 0.005, "val_batches": 50, "eval_every": 1000, "seed": 1,
    "init": None, "selected": None, "end_token": False, "morph_unk": False, "n_specials": None,
}


def pick_device(name: str | None) -> torch.device:
    if name:
        return torch.device(name)
    if torch.cuda.is_available():
        return torch.device("cuda")
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


class Windows:
    """Random windows of `window + 1` word ids from memory-mapped shards."""

    def __init__(self, arrays: list[np.ndarray], window: int, seed: int):
        self.arrays = [a for a in arrays if len(a) > window + 1]
        self.window = window
        lengths = np.array([len(a) - window - 1 for a in self.arrays], dtype=np.float64)
        self.weights = lengths / lengths.sum()
        self.rng = np.random.default_rng(seed)

    def batch(self, size: int) -> np.ndarray:
        shards = self.rng.choice(len(self.arrays), size=size, p=self.weights)
        out = np.empty((size, self.window + 1), dtype=np.int64)
        for row, s in enumerate(shards):
            a = self.arrays[s]
            start = self.rng.integers(0, len(a) - self.window - 1)
            out[row] = a[start: start + self.window + 1]
        return out


def load_shards(count: int, val_fraction: float) -> tuple[list[np.ndarray], list[np.ndarray]]:
    files = sorted(TOKENS_DIR.glob("*.npy"))[:count]
    if not files:
        raise SystemExit(f"no token files in {TOKENS_DIR}: run `lm_data tokenize` (or set CURSIVE_LM_DATA)")
    train, val = [], []
    for path in files:
        a = np.load(path, mmap_mode="r")
        cut = int(len(a) * (1 - val_fraction))
        train.append(a[:cut])
        val.append(a[cut:])
    return train, val


def loss_of(model: ContextLM, batch: torch.Tensor, end_token: bool = False, n_specials: int = 3) -> tuple[torch.Tensor, int]:
    inputs, targets = batch[:, :-1], batch[:, 1:]
    keep = targets >= n_specials
    if end_token:
        keep = keep | (targets == BOS)
    hidden = model.hidden(inputs)[keep]
    logits = model.logits(hidden).float()
    return F.cross_entropy(logits, targets[keep]), int(keep.sum())


@torch.no_grad()
def validate_split(model: ContextLM, batches: list[torch.Tensor], n_specials: int = 3) -> tuple[float, float, int, int]:
    """Words-only loss (as without end tokens: <s> left out of the softmax) and the cross-entropy at
    sentence ends (<s> in the softmax), with their target counts."""
    model.eval()
    word_total, word_count, end_total, end_count = 0.0, 0, 0.0, 0
    for batch in batches:
        inputs, targets = batch[:, :-1], batch[:, 1:]
        hidden = model.hidden(inputs)  # logits only where scored, as in loss_of (full logits are 1 GB a batch)
        words = targets >= n_specials
        logits = model.logits(hidden[words]).float()
        logits[:, :n_specials] = -1e9
        word_total += float(F.cross_entropy(logits, targets[words], reduction="sum"))
        word_count += int(words.sum())
        ends = targets == BOS
        if ends.any():
            end_logits = model.logits(hidden[ends]).float()
            if n_specials > 3:
                end_logits[:, PAD] = -1e9
                end_logits[:, 2:n_specials] = -1e9
            end_total += float(F.cross_entropy(end_logits, targets[ends], reduction="sum"))
            end_count += int(ends.sum())
    model.train()
    return word_total / max(word_count, 1), end_total / max(end_count, 1), word_count, end_count


def validate(model: ContextLM, batches: list[torch.Tensor], n_specials: int = 3) -> float:
    return validate_split(model, batches, n_specials)[0]


def lr_at(step: int, cfg: dict) -> float:
    if step < cfg["warmup"]:
        return cfg["lr"] * (step + 1) / cfg["warmup"]
    progress = (step - cfg["warmup"]) / max(1, cfg["steps"] - cfg["warmup"])
    return cfg["lr"] * (0.05 + 0.95 * 0.5 * (1 + math.cos(math.pi * min(progress, 1.0))))


def git_commit() -> str:
    try:
        return subprocess.check_output(["git", "rev-parse", "--short", "HEAD"], cwd=TRAINING_DIR, text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("config", type=Path)
    parser.add_argument("--device")
    parser.add_argument("--max-steps", type=int)
    args = parser.parse_args()
    cfg = DEFAULTS | json.loads(args.config.read_text())
    if args.max_steps:
        cfg["steps"] = args.max_steps
    device = pick_device(args.device)
    torch.manual_seed(cfg["seed"])
    train, val = load_shards(cfg["shards"], cfg["val_fraction"])
    sampler = Windows(train, cfg["window"], cfg["seed"])
    val_sampler = Windows(val, cfg["window"], cfg["seed"] + 1)
    val_batches = [torch.from_numpy(val_sampler.batch(cfg["batch"])).to(device) for _ in range(cfg["val_batches"])]
    sel_sampler, sel_val, sel_rows = None, None, 0
    if cfg["selected"]:
        a = np.load(TOKENS_DIR / cfg["selected"]["path"], mmap_mode="r")
        cut = int(len(a) * (1 - cfg["val_fraction"]))
        sel_sampler = Windows([a[:cut]], cfg["window"], cfg["seed"] + 2)
        sel_val_sampler = Windows([a[cut:]], cfg["window"], cfg["seed"] + 3)
        sel_val = [torch.from_numpy(sel_val_sampler.batch(cfg["batch"])).to(device) for _ in range(cfg["val_batches"])]
        sel_rows = round(cfg["batch"] * cfg["selected"]["share"])

    n_specials = int(cfg["n_specials"] or (9 if cfg["morph_unk"] else 3))
    cfg["n_specials"] = n_specials
    vocab_size = int(cfg.get("vocab") or 32768)
    cfg["vocab"] = vocab_size
    model = ContextLM(vocab=vocab_size, dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"], mlp=cfg["mlp"],
                      context=cfg["context"], dropout=cfg["dropout"], n_specials=n_specials).to(device)
    if cfg["init"]:
        model.load_state_dict(torch.load(TRAINING_DIR / cfg["init"], map_location=device)["model"])
    decay = [p for n, p in model.named_parameters() if p.dim() >= 2]
    no_decay = [p for n, p in model.named_parameters() if p.dim() < 2]
    optimizer = torch.optim.AdamW([{"params": decay, "weight_decay": cfg["weight_decay"]},
                                   {"params": no_decay, "weight_decay": 0.0}], lr=cfg["lr"], betas=(0.9, 0.98))
    amp = device.type == "cuda"

    stamp = datetime.now(UTC).strftime("%Y%m%d-%H%M%S")
    run_dir = RUNS_DIR / args.config.stem / stamp
    run_dir.mkdir(parents=True, exist_ok=True)
    if VOCAB.exists():
        shutil.copyfile(VOCAB, run_dir / "vocab.txt")
    manifest = {"config": cfg, "git": git_commit(), "device": str(device), "parameters": parameter_count(model),
                "train_tokens": int(sum(len(a) for a in train)), "log": []}

    def save_manifest():
        (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=1) + "\n")

    if cfg["init"] and (sel_val or cfg["end_token"]):
        with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
            val_loss, end_loss, _, _ = validate_split(model, val_batches, n_specials)
            manifest["start"] = {"val_loss": round(val_loss, 4), "end_loss": round(end_loss, 4)}
            if sel_val:
                manifest["start"]["sel_loss"] = round(validate(model, sel_val, n_specials), 4)
        print("start:", json.dumps(manifest["start"]), flush=True)
    save_manifest()
    print(f"{manifest['parameters']:,} parameters, {manifest['train_tokens']:,} training tokens, {device}", flush=True)
    best = float("inf")
    started = time.time()
    running = 0.0
    for step in range(cfg["steps"]):
        for group in optimizer.param_groups:
            group["lr"] = lr_at(step, cfg)
        rows = sampler.batch(cfg["batch"] - sel_rows)
        if sel_rows:
            rows = np.concatenate([rows, sel_sampler.batch(sel_rows)])
        batch = torch.from_numpy(rows).to(device, non_blocking=True)
        with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
            loss, _ = loss_of(model, batch, cfg["end_token"], n_specials)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        optimizer.step()
        running += float(loss)
        if device.type == "mps" and (step + 1) % 20 == 0:
            # The loss's row count changes every batch, and MPS's allocator keeps a block per size until
            # it runs out (2026-11-28, the CI machine: out of memory within 100 steps); CUDA's reuses them.
            torch.mps.empty_cache()
        if (step + 1) % 100 == 0:
            rate = (step + 1) / (time.time() - started)
            print(f"step {step + 1}/{cfg['steps']} loss {running / 100:.3f} lr {lr_at(step, cfg):.2e} "
                  f"{rate:.1f} steps/s", flush=True)
            running = 0.0
        if (step + 1) % cfg["eval_every"] == 0 or step + 1 == cfg["steps"]:
            with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
                val_loss, end_loss, words_n, ends_n = validate_split(model, val_batches, n_specials)
                sel_loss = validate(model, sel_val, n_specials) if sel_val else None
            record = {"step": step + 1, "val_loss": round(val_loss, 4), "val_ppl": round(math.exp(val_loss), 1),
                      "seconds": round(time.time() - started, 1)}
            pick = val_loss
            if cfg["end_token"]:
                pick = (val_loss * words_n + end_loss * ends_n) / max(words_n + ends_n, 1)
                record |= {"end_loss": round(end_loss, 4), "all_loss": round(pick, 4)}
            if sel_loss is not None:
                pick = (val_loss + sel_loss) / 2
                record |= {"sel_loss": round(sel_loss, 4), "sel_ppl": round(math.exp(sel_loss), 1),
                           "mix_loss": round(pick, 4)}
            manifest["log"].append(record)
            if pick < best:
                best = pick
                manifest["best"] = record
                torch.save({"model": model.state_dict(), "config": cfg}, run_dir / "best.pt")
            save_manifest()
            print(json.dumps(record), flush=True)
    print(f"done: best validation loss {best:.4f} (perplexity {math.exp(best):.1f}), {run_dir}", flush=True)


if __name__ == "__main__":
    main()
