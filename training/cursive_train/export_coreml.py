"""Export a checkpoint to Core ML and check it against PyTorch (phase 3 of `docs/training-plan.md`).

    uv run python -m cursive_train.export_coreml runs/<config>/<time>/best.pt [--name cursive-encoder]
        [--precision fp32|fp16] [--check 2000]

Writes `data/models/<name>.mlpackage` (gitignored): an ML Program with fixed shapes, the same
interface as FUTO's encoder in the keyboard — inputs `path` [1, 2, 64] (x row then y row, the
resampled swipe in the keyboard's letter frame), `keys` [1, 64, 2] (key centres), `mask` [1, 64]
(1 for a key slot in use, as float); output `log_probs` [1, 32, 65] (keys, then blank). Then runs
the first `--check` swipes of swipe-1 test through both and reports the largest difference in log
probability and how often the greedy (argmax) path differs. Checking needs macOS (Core ML).
"""

import argparse
import json
import platform
import time
from pathlib import Path

import numpy as np
import torch

from .data import POINTS, STEPS
from .evalset import EVAL_DIR
from .layouts import MAX_KEYS
from .model import EncoderConfig, SwipeEncoder
from .paths import DATA_DIR, portable

MODELS_DIR = DATA_DIR / "models"


class Wrapped(torch.nn.Module):
    """Float mask in (Core ML inputs are numeric), log probabilities out."""

    def __init__(self, model: SwipeEncoder):
        super().__init__()
        self.model = model

    def forward(self, path, keys, mask):
        return self.model(path, keys, mask > 0.5)


def load(checkpoint: Path) -> tuple[SwipeEncoder, dict]:
    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    cfg = {k: tuple(v) if isinstance(v, list) else v for k, v in state["model_config"].items()}
    model = SwipeEncoder(EncoderConfig(**cfg))
    model.load_state_dict(state["model"])
    return model.eval(), state


def register_ops():
    """Torch ops coremltools lacks, built from MIL ops."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch.ops import _get_inputs
    from coremltools.converters.mil.frontend.torch.torch_op_registry import _TORCH_OPS_REGISTRY, register_torch_op

    if "log_sigmoid" not in _TORCH_OPS_REGISTRY:
        @register_torch_op
        def log_sigmoid(context, node):  # log σ(x) = −softplus(−x)
            x = _get_inputs(context, node, expected=1)[0]
            context.add(mb.mul(x=mb.softplus(x=mb.mul(x=x, y=-1.0)), y=-1.0, name=node.name))


def export(checkpoint: Path, name: str, precision: str) -> Path:
    import coremltools as ct

    register_ops()

    model, state = load(checkpoint)
    wrapped = Wrapped(model).eval()
    example = (torch.rand(1, 2, POINTS), torch.rand(1, MAX_KEYS, 2), torch.ones(1, MAX_KEYS))
    with torch.no_grad():
        traced = torch.jit.trace(wrapped, example)
    started = time.time()
    def fp16_op_selector(op) -> bool:
        if op.op_type == "conv" and getattr(op, "groups", None) is not None and op.groups.val == 6:
            return False
        return op.op_type in {"conv", "linear", "matmul"}

    precision_cfg = (
        ct.transform.FP16ComputePrecision(op_selector=fp16_op_selector)
        if precision == "fp16"
        else ct.precision.FLOAT32
    )
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="path", shape=(1, 2, POINTS), dtype=np.float32),
            ct.TensorType(name="keys", shape=(1, MAX_KEYS, 2), dtype=np.float32),
            ct.TensorType(name="mask", shape=(1, MAX_KEYS), dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="log_probs", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=precision_cfg,
        minimum_deployment_target=ct.target.iOS18,
    )
    mlmodel.short_description = "Cursive swipe encoder: CTC log probabilities over key slots, then blank."
    mlmodel.user_defined_metadata.update({
        "checkpoint": portable(checkpoint), "epoch": str(state.get("epoch")), "precision": precision,
        "model_config": json.dumps(model.cfg.to_dict()),
    })
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    out = MODELS_DIR / f"{name}-{precision}.mlpackage"
    mlmodel.save(str(out))
    size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
    print(f"{out.relative_to(DATA_DIR.parent)}: {size / 1e6:.2f} MB, converted in {time.time() - started:.0f} s")
    return out


def check(checkpoint: Path, package: Path, count: int, units: str):
    import coremltools as ct

    model, _ = load(checkpoint)
    compute = {"all": ct.ComputeUnit.ALL, "cpu": ct.ComputeUnit.CPU_ONLY, "ne": ct.ComputeUnit.CPU_AND_NE}[units]
    mlmodel = ct.models.MLModel(str(package), compute_units=compute)
    folder = EVAL_DIR / "swipe1-test"
    total = json.loads((folder / "meta.json").read_text())["count"]
    count = min(count, total)
    points = np.fromfile(folder / "points.f32", dtype="<f4").reshape(total, 2, POINTS)[:count]
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(1, MAX_KEYS, 2)
    mask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(np.float32).reshape(1, MAX_KEYS)
    with torch.no_grad():
        ref = Wrapped(model)(torch.from_numpy(points), torch.from_numpy(keys).expand(count, -1, -1),
                             torch.from_numpy(mask).expand(count, -1)).numpy()
    worst, greedy_diff, seconds = 0.0, 0, []
    valid = mask[0] > 0.5
    classes = np.r_[np.flatnonzero(valid), MAX_KEYS]  # used key slots and blank
    for i in range(count):
        start = time.perf_counter()
        out = mlmodel.predict({"path": points[i : i + 1], "keys": keys, "mask": mask})["log_probs"][0]
        seconds.append(time.perf_counter() - start)
        a, b = out[:, classes], ref[i][:, classes]
        # Compare where it matters: log probabilities above e^-10.
        big = (a > -10) | (b > -10)
        worst = max(worst, float(np.abs(a - b)[big].max()))
        greedy_diff += int((a.argmax(-1) != b.argmax(-1)).any())
    ms = np.array(seconds[10:] or seconds) * 1000
    print(f"{package.name} ({units}) vs PyTorch on {count} swipes: largest log-prob difference {worst:.3f} "
          f"(where either is above e^-10), greedy path differs on {greedy_diff} ({greedy_diff / count:.2%}); "
          f"predict p50 {np.percentile(ms, 50):.2f} ms, p95 {np.percentile(ms, 95):.2f} ms on {platform.machine()} "
          f"(Python call overhead included)")


def emit(package: Path, name: str, units: str, sets: list[str]):
    """Core ML's own emissions for the evaluation sets (`emissions-<name>.f32`), to score the
    converted model through the Swift harness like any other."""
    import coremltools as ct

    compute = {"all": ct.ComputeUnit.ALL, "cpu": ct.ComputeUnit.CPU_ONLY, "ne": ct.ComputeUnit.CPU_AND_NE}[units]
    mlmodel = ct.models.MLModel(str(package), compute_units=compute)
    for set_name in sets:
        folder = EVAL_DIR / set_name
        count = json.loads((folder / "meta.json").read_text())["count"]
        points = np.fromfile(folder / "points.f32", dtype="<f4").reshape(count, 2, POINTS)
        keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(1, MAX_KEYS, 2)
        mask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(np.float32).reshape(1, MAX_KEYS)
        out = np.empty((count, STEPS, MAX_KEYS + 1), dtype="<f4")
        for i in range(count):
            out[i] = mlmodel.predict({"path": points[i : i + 1], "keys": keys, "mask": mask})["log_probs"][0]
        out.tofile(folder / f"emissions-{name}.f32")
        (folder / f"emissions-{name}.json").write_text(json.dumps({"package": package.name, "units": units}) + "\n")
        print(f"{set_name}: emissions-{name}.f32 from {package.name} ({units}, {count:,} swipes)")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--name", default="cursive-encoder")
    parser.add_argument("--precision", choices=["fp16", "fp32"], default="fp32")
    parser.add_argument("--check", type=int, default=2000, help="swipes to compare (0: skip)")
    parser.add_argument("--units", choices=["all", "cpu", "ne"], default="all")
    parser.add_argument("--emit", help="also write Core ML emissions-<EMIT>.f32 for the evaluation sets")
    parser.add_argument("--sets", nargs="*", default=["swipe1-test", "kasroz", "clearflow"])
    args = parser.parse_args()
    package = export(args.checkpoint, args.name, args.precision)
    if args.check and platform.system() == "Darwin":
        check(args.checkpoint, package, args.check, args.units)
    if args.emit:
        emit(package, args.emit, args.units, args.sets)


if __name__ == "__main__":
    main()
