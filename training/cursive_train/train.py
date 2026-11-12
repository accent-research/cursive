"""Train the swipe encoder from a JSON config (training/configs/*.json).

    uv run python -m cursive_train.train configs/smoke.json [--max-steps N] [--device mps]

Writes runs/<config name>/<UTC time>/: manifest.json (git commit, dataset revision, config,
seed, hardware, per-epoch metrics, wall time), log.jsonl, last.pt and best.pt.
"""

import argparse
import json
import math
import platform
import subprocess
import time
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

from .augment import augment
from .data import STEPS, SwipeSet, select
from .layouts import LAYOUT_NAMES, MAX_KEYS, layout_table, load_all
from .model import EncoderConfig, SwipeEncoder, parameter_count
from .paths import DATASET_DIR, RUNS_DIR, TRAINING_DIR

DEFAULTS = {
    "seed": 1,
    "epochs": 120,
    "batch_size": 1024,
    "lr": 1e-3,
    "min_lr": 2e-5,
    "warmup": 0.05,  # share of all steps
    "betas": [0.9, 0.999],
    "weight_decay": 1e-4,
    "clip": 1.0,
    "emit_alpha": 0.05,
    "augment": True,
    "model": {},
    "eval_every": 1,  # epochs
}


def pick_device(name: str | None) -> torch.device:
    if name:
        return torch.device(name)
    if torch.cuda.is_available():  # also ROCm
        return torch.device("cuda")
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


class DeviceSet:
    """A selection of swipes held on the training device."""

    def __init__(self, sets: list[SwipeSet], device: torch.device, table, mask, rows):
        pts = np.concatenate([s.points for s in sets])
        labels, lengths = zip(*(s.padded_labels() for s in sets))
        self.points = torch.from_numpy(pts).to(device)
        self.labels = torch.from_numpy(np.concatenate(labels)).to(device)
        self.lengths = torch.from_numpy(np.concatenate(lengths)).to(device)
        self.layout = torch.from_numpy(np.concatenate([s.layout for s in sets]).astype(np.int64)).to(device)
        self.table, self.mask, self.rows = table, mask, rows

    def __len__(self):
        return len(self.points)

    def batch(self, idx):
        lay = self.layout[idx]
        return self.points[idx], self.table[lay], self.mask[lay], self.rows[lay], self.labels[idx], self.lengths[idx]


def load_split(specs: list[dict], seed: int, device, table, mask, rows) -> tuple[DeviceSet, dict]:
    sets, counts = [], {}
    for spec in specs:
        chosen = select(SwipeSet.load(spec["source"]), spec, seed)
        key = spec["source"] if spec["source"] not in counts else f"{spec['source']}#{len(counts)}"
        counts[key] = len(chosen)
        sets.append(chosen)
    return DeviceSet(sets, device, table, mask, rows), counts


def losses(model, points, keys, mask, labels, lengths, emit_alpha):
    log_probs, gate = model(points.transpose(1, 2), keys[..., :2], mask, return_gate=True)
    ctc = F.ctc_loss(
        log_probs.transpose(0, 1), labels, torch.full_like(lengths, STEPS), lengths,
        blank=MAX_KEYS, reduction="none", zero_infinity=True,
    )
    emit = (lengths.to(gate.dtype) - gate.sum(1)).clamp(min=0) ** 2
    return ctc, emit, log_probs


def greedy_correct(log_probs, labels, lengths) -> torch.Tensor:
    """Per sample: does the greedy CTC path (argmax, repeats merged, blanks dropped) equal the label?"""
    best = log_probs.argmax(-1)  # [B, T]
    keep = torch.ones_like(best, dtype=torch.bool)
    keep[:, 1:] = best[:, 1:] != best[:, :-1]
    keep &= best != MAX_KEYS
    out = []
    for row, k, lab, n in zip(best.cpu(), keep.cpu(), labels.cpu(), lengths.cpu()):
        out.append(torch.equal(row[k], lab[:n]))
    return torch.tensor(out)


@torch.no_grad()
def evaluate(model, data: DeviceSet, batch_size: int, emit_alpha: float) -> dict:
    model.eval()
    total_ctc = total_emit = correct = 0.0
    for start in range(0, len(data), batch_size):
        idx = torch.arange(start, min(start + batch_size, len(data)), device=data.points.device)
        pts, keys, mask, _, labels, lengths = data.batch(idx)
        ctc, emit, log_probs = losses(model, pts, keys, mask, labels, lengths, emit_alpha)
        total_ctc += ctc.sum().item()
        total_emit += emit.sum().item()
        correct += greedy_correct(log_probs, labels, lengths).sum().item()
    model.train()
    n = len(data)
    return {"val_ctc": total_ctc / n, "val_emit": total_emit / n, "val_greedy_top1": correct / n}


def lr_at(step: int, total: int, cfg: dict) -> float:
    warm = max(1, int(cfg["warmup"] * total))
    if step < warm:
        return cfg["lr"] * (step + 1) / warm
    progress = (step - warm) / max(1, total - warm)
    return cfg["min_lr"] + 0.5 * (cfg["lr"] - cfg["min_lr"]) * (1 + math.cos(math.pi * progress))


def git_state() -> dict:
    def run(*args):
        return subprocess.run(["git", *args], cwd=TRAINING_DIR, capture_output=True, text=True).stdout.strip()

    # fileMode off: the folder sync doesn't sync the executable bit, so a synced copy shows mode changes
    return {"commit": run("rev-parse", "HEAD"),
            "dirty": bool(run("-c", "core.fileMode=false", "status", "--porcelain", "--", "."))}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("config", type=Path)
    parser.add_argument("--device")
    parser.add_argument("--max-steps", type=int, help="stop early (timing runs)")
    args = parser.parse_args()

    raw = json.loads(args.config.read_text())
    cfg = DEFAULTS | raw
    torch.manual_seed(cfg["seed"])
    np.random.seed(cfg["seed"])
    device = pick_device(args.device)

    layouts = load_all()
    table_np, mask_np = layout_table(layouts)
    table = torch.from_numpy(table_np).to(device)
    mask = torch.from_numpy(mask_np).to(device)
    rows = torch.tensor([layouts[n].rows for n in LAYOUT_NAMES], device=device)

    train, train_counts = load_split(cfg["train"], cfg["seed"], device, table, mask, rows)
    dev, dev_counts = load_split(cfg["dev"], cfg["seed"], device, table, mask, rows)

    model_cfg = EncoderConfig(**{k: tuple(v) if isinstance(v, list) else v for k, v in cfg["model"].items()})
    model = SwipeEncoder(model_cfg).to(device)
    decay = [p for p in model.parameters() if p.ndim > 1]
    no_decay = [p for p in model.parameters() if p.ndim <= 1]
    opt = torch.optim.AdamW(
        [{"params": decay, "weight_decay": cfg["weight_decay"]}, {"params": no_decay, "weight_decay": 0.0}],
        lr=cfg["lr"], betas=tuple(cfg["betas"]),
    )

    steps_per_epoch = len(train) // cfg["batch_size"]
    total_steps = steps_per_epoch * cfg["epochs"]
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = RUNS_DIR / args.config.stem / stamp
    run_dir.mkdir(parents=True)
    revision = (DATASET_DIR / "REVISION").read_text().strip() if (DATASET_DIR / "REVISION").exists() else None
    manifest = {
        "config_file": str(args.config),
        "config": cfg,
        "model": model_cfg.to_dict(),
        "parameters": parameter_count(model),
        "git": git_state(),
        "dataset_revision": revision,
        "train_counts": train_counts,
        "dev_counts": dev_counts,
        "hardware": {
            "device": str(device),
            "platform": platform.platform(),
            "machine": platform.machine(),
            "torch": torch.__version__,
            "gpu": torch.cuda.get_device_name() if device.type == "cuda" else None,
        },
        "started": stamp,
        "epochs": [],
    }

    def save_manifest():
        (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=1) + "\n")

    save_manifest()
    print(f"{manifest['parameters']:,} parameters, {len(train):,} train / {len(dev):,} dev swipes, "
          f"{steps_per_epoch} steps per epoch, device {device}, run {run_dir.relative_to(TRAINING_DIR)}")

    gen = torch.Generator(device=device).manual_seed(cfg["seed"])
    log = (run_dir / "log.jsonl").open("a")
    step, best, wall_start = 0, math.inf, time.time()
    for epoch in range(cfg["epochs"]):
        epoch_start = time.time()
        perm = torch.randperm(len(train), device=device, generator=gen)
        sums = {"ctc": 0.0, "emit": 0.0}
        for i in range(steps_per_epoch):
            idx = perm[i * cfg["batch_size"] : (i + 1) * cfg["batch_size"]]
            pts, keys, kmask, krows, labels, lengths = train.batch(idx)
            if cfg["augment"]:
                pts, keys, labels = augment(pts, keys, kmask, krows, labels, lengths, gen)
            for group in opt.param_groups:
                group["lr"] = lr_at(step, total_steps, cfg)
            ctc, emit, _ = losses(model, pts, keys, kmask, labels, lengths, cfg["emit_alpha"])
            loss = ctc.mean() + cfg["emit_alpha"] * emit.mean()
            opt.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), cfg["clip"])
            opt.step()
            step += 1
            if step % 50 == 0:
                sums["ctc"], sums["emit"] = ctc.mean().item(), emit.mean().item()
                rate = (i + 1) / (time.time() - epoch_start)
                print(f"epoch {epoch + 1} step {i + 1}/{steps_per_epoch} ctc {sums['ctc']:.3f} "
                      f"emit {sums['emit']:.3f} lr {lr_at(step, total_steps, cfg):.2e} {rate:.1f} steps/s", flush=True)
            if args.max_steps and step >= args.max_steps:
                break
        epoch_time = time.time() - epoch_start
        record = {"epoch": epoch + 1, "step": step, "train_ctc": sums["ctc"], "train_emit": sums["emit"],
                  "epoch_seconds": round(epoch_time, 1)}
        if (epoch + 1) % cfg["eval_every"] == 0 or epoch + 1 == cfg["epochs"] or args.max_steps:
            record |= evaluate(model, dev, cfg["batch_size"], cfg["emit_alpha"])
        print(json.dumps(record), flush=True)
        log.write(json.dumps(record) + "\n")
        log.flush()
        manifest["epochs"].append(record)
        manifest["wall_seconds"] = round(time.time() - wall_start, 1)
        state = {"model": model.state_dict(), "model_config": model_cfg.to_dict(), "epoch": epoch + 1, "step": step}
        torch.save(state | {"optimizer": opt.state_dict()}, run_dir / "last.pt")
        if record.get("val_ctc", math.inf) < best:
            best = record["val_ctc"]
            torch.save(state, run_dir / "best.pt")
            manifest["best"] = record
        save_manifest()
        if args.max_steps and step >= args.max_steps:
            break
    log.close()


if __name__ == "__main__":
    main()
