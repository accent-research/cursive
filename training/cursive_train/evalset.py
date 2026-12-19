"""Evaluation sets for the binding comparison (phase 1): the same swipes go through the app's
Swift beam search and lexicon for FUTO's encoder and ours (`CursiveTests/SwipeModelEvaluationTests`).

    uv run python -m cursive_train.evalset export                   # the sets, once
    uv run python -m cursive_train.evalset emit runs/reproduce/<time>/best.pt [--name ours]

Writes `data/eval/<set>/` (gitignored, public FUTO data only):
- `points.f32`: [N, 2, 64] little-endian float32, x row then y row (the encoder input, as
  `SwipeDecoderEngine.runEncoder` takes it), in the dataset's frame, which is the frame FUTO's
  encoder was trained in.
- `keys.f32`: [64, 2] key centres; `mask.u8`: [64] valid key slots.
- `words.txt`: one target per line, the label's letters (lowercase a–z, punctuation dropped).
- `context.txt`: one line per swipe, the prompt sentence's text before the word (empty at a
  sentence start), for scoring in context the way the keyboard reads the text before the cursor.
- `distance.f32`: [N] FUTO's `distance` per swipe (path to ideal-path distance; ≥ 100000 are codes).
- `meta.json`: count, layout, letters (key slot k is letters[k]), the selection used.
- `emissions-<name>.f32`: [N, 32, 65] log probabilities from one of our checkpoints (`emit`).
"""

import argparse
import json
import os
from pathlib import Path

import numpy as np
import torch

from .data import DISTANCE_CODE, STEPS, SwipeSet, select
from .layouts import LAYOUT_NAMES, MAX_KEYS, load_layout
from .model import EncoderConfig, SwipeEncoder
from .paths import DATA_DIR, TRAINING_DIR

EVAL_DIR = Path(os.environ.get("CURSIVE_EVAL_DIR", DATA_DIR / "eval")).expanduser()

# The plan's three accuracy targets (docs/training-plan.md → Targets). swipe-1 test is used
# as published (FUTO filtered it; its ~2 % distance codes stay). The swipe-5 sets keep English
# swipes without distance codes (dual-finger and the undocumented ones).
SETS = {
    "swipe1-test": ("swipe1-test", {}),
    # For tuning search and context weights (never for reporting): a fifth of swipe-1 dev.
    "swipe1-dev": ("swipe1-dev", {"fraction": 0.2}),
    "kasroz": ("swipe5", {"layouts": ["kasroz"], "languages": ["en"], "max_distance": DISTANCE_CODE - 1}),
    "clearflow": ("swipe5", {"layouts": ["clearflow"], "languages": ["en"], "max_distance": DISTANCE_CODE - 1}),
}


def export(names: list[str]):
    for name in names:
        source, spec = SETS[name]
        data = select(SwipeSet.load(source), spec, seed=0)
        layouts = {int(i) for i in np.unique(data.layout)}
        assert len(layouts) == 1, f"{name}: one layout per set"
        layout = load_layout(LAYOUT_NAMES[layouts.pop()])
        out = EVAL_DIR / name
        out.mkdir(parents=True, exist_ok=True)
        data.points.transpose(0, 2, 1).astype("<f4").tofile(out / "points.f32")
        keys = np.zeros((MAX_KEYS, 2), dtype="<f4")
        keys[: len(layout.letters)] = layout.keys[:, :2]
        keys.tofile(out / "keys.f32")
        mask = np.zeros(MAX_KEYS, dtype=np.uint8)
        mask[: len(layout.letters)] = 1
        mask.tofile(out / "mask.u8")
        labels, lengths = data.padded_labels()
        words = ["".join(layout.letters[k] for k in row[:n]) for row, n in zip(labels, lengths)]
        (out / "words.txt").write_text("\n".join(words) + "\n")
        contexts = data.contexts()
        assert contexts is not None, f"{source}: cache has no context, rebuild it (python -m cursive_train.data {source})"
        (out / "context.txt").write_text("\n".join(contexts) + "\n")
        data.distance.astype("<f4").tofile(out / "distance.f32")
        meta = {"count": len(data), "layout": layout.name, "letters": layout.letters, "source": source,
                "selection": spec}
        (out / "meta.json").write_text(json.dumps(meta, indent=1) + "\n")
        print(f"{name}: {len(data):,} swipes, {len(set(words)):,} distinct words, layout {layout.name}")


@torch.no_grad()
def emit(checkpoint: Path, name: str, device: str | None, names: list[str]):
    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    cfg = {k: tuple(v) if isinstance(v, list) else v for k, v in state["model_config"].items()}
    model = SwipeEncoder(EncoderConfig(**cfg))
    model.load_state_dict(state["model"])
    dev = torch.device(device or ("cuda" if torch.cuda.is_available() else
                                  "mps" if torch.backends.mps.is_available() else "cpu"))
    model.to(dev).eval()
    for set_name in names:
        folder = EVAL_DIR / set_name
        count = json.loads((folder / "meta.json").read_text())["count"]
        points = torch.from_numpy(np.fromfile(folder / "points.f32", dtype="<f4").reshape(count, 2, -1))
        keys = torch.from_numpy(np.fromfile(folder / "keys.f32", dtype="<f4").reshape(1, MAX_KEYS, 2)).to(dev)
        mask = torch.from_numpy(np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(bool).reshape(1, MAX_KEYS)).to(dev)
        out = np.empty((count, STEPS, MAX_KEYS + 1), dtype="<f4")
        for start in range(0, count, 4096):
            batch = points[start : start + 4096].to(dev)
            n = len(batch)
            out[start : start + n] = model(batch, keys.expand(n, -1, -1), mask.expand(n, -1)).float().cpu().numpy()
        out.tofile(folder / f"emissions-{name}.f32")
        (folder / f"emissions-{name}.json").write_text(json.dumps({
            "checkpoint": str(checkpoint.resolve().relative_to(TRAINING_DIR.resolve())
                              if checkpoint.resolve().is_relative_to(TRAINING_DIR.resolve()) else str(checkpoint)),
            "epoch": state.get("epoch"), "step": state.get("step"),
        }, indent=1) + "\n")
        print(f"{set_name}: emissions-{name}.f32 ({count:,} swipes, epoch {state.get('epoch')})")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("export", help="write the evaluation sets")
    p.add_argument("sets", nargs="*", default=list(SETS))
    p = sub.add_parser("emit", help="run one of our checkpoints over the sets")
    p.add_argument("checkpoint", type=Path)
    p.add_argument("--name", default="ours", help="emissions-<name>.f32 (letters, digits, - and _)")
    p.add_argument("--device")
    p.add_argument("--sets", nargs="*", default=list(SETS))
    args = parser.parse_args()
    if args.command == "export":
        export(args.sets)
    else:
        emit(args.checkpoint, args.name, args.device, args.sets)


if __name__ == "__main__":
    main()
