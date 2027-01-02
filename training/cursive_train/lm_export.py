"""Export a context model checkpoint to Core ML and check it against PyTorch (0.5).

    uv run python -m cursive_train.lm_export runs/lm-64/<time>/best.pt [--name cursive-context] [--precision fp16|int8|fp32]

Writes `data/models/<name>-<precision>.mlpackage` (gitignored): an ML Program with a fixed shape,
input `tokens` [1, 16] (int32 word ids from `data/lm/vocab.txt`: the current sentence right-aligned,
<s> = 1 first, <pad> = 0 before it, <unk> = 2 for other words), output `log_probs` [1, 32768] (the
next word; <pad>, <s>, <unk> never). Then compares both on sentences from the autocorrect evaluation
set (largest difference in log probability, how often the top word differs) and times a call on the
CPU, the way the keyboard runs it. Checking needs macOS (Core ML). `int8`: fp16 compute with the
weights stored as 8-bit integers (per-channel linear, symmetric), about half the file and weight memory.
"""

import argparse
import json
import platform
import struct
import time
from pathlib import Path

import numpy as np
import torch

from .lm_eval import AUTOCORRECT_SET, Scorer
from .lm_model import BOS, PAD, UNKNOWN, ContextLM
from .morph_unk import count_specials
from .paths import DATA_DIR, portable
from . import beamsearch as bs

MODELS_DIR = DATA_DIR / "models"


class Wrapped(torch.nn.Module):
    def __init__(self, model: ContextLM, end_token: bool = False):
        super().__init__()
        self.model = model
        self.end_token = end_token

    def forward(self, tokens):
        return self.model.keyboard_log_probs(tokens.long(), end_token=self.end_token)


def convert(model: ContextLM, precision: str, end_token: bool = False):
    """The Core ML program for `model` (fp16, fp32, or fp16 with int8 weights)."""
    import coremltools as ct

    wrapped = Wrapped(model, end_token=end_token).eval()
    example = torch.zeros(1, model.context, dtype=torch.int32)
    example[0, -3:] = torch.tensor([BOS, 10, 20])
    with torch.no_grad():
        traced = torch.jit.trace(wrapped, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="tokens", shape=(1, model.context), dtype=np.int32)],
        outputs=[ct.TensorType(name="log_probs", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32 if precision == "fp32" else ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS18,
    )
    if precision == "int8":
        from coremltools.optimize import coreml as cto

        config = cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048))
        mlmodel = cto.linear_quantize_weights(mlmodel, config)
    return mlmodel


def package_size(path: Path) -> int:
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file())


def export(checkpoint: Path, name: str, precision: str) -> Path:
    scorer = Scorer(checkpoint)
    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    end_token = bool(state["config"].get("end_token", False))
    started = time.time()
    mlmodel = convert(scorer.model, precision, end_token=end_token)
    mlmodel.short_description = "Cursive context model: log P(next word | the sentence so far)."
    mlmodel.user_defined_metadata.update({
        "checkpoint": portable(checkpoint),
        "precision": precision,
        "end_token": str(end_token).lower(),
        "model_config": json.dumps(state["config"]),
    })
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    out = MODELS_DIR / f"{name}-{precision}.mlpackage"
    mlmodel.save(str(out))
    print(f"{out.relative_to(DATA_DIR.parent)}: {package_size(out) / 1e6:.2f} MB, converted in {time.time() - started:.0f} s")
    return out


CVOC_MAGIC = 0x434F5643  # "CVOC" little-endian
CVOC_VERSION = 1


def pack_cvoc(vocab_txt: Path, out_cvoc: Path, n_specials: int | None = None) -> Path:
    """Binary-pack `vocab_txt` into `CursiveContext-vocab.cvoc` matching `ContextVocab.swift`."""
    words = vocab_txt.read_text(encoding="utf-8").split("\n")
    if n_specials is None:
        n_specials = count_specials(words)
    encoded = [word.encode("utf-8") for word in words]
    pool = bytearray()
    offsets: list[int] = []
    lookup: list[int] = []
    for index, raw in enumerate(encoded):
        offsets.append(len(pool))
        pool.extend(raw)
        if index >= n_specials and raw:
            lookup.append(index)
    offsets.append(len(pool))
    lookup.sort(key=lambda idx: encoded[idx])

    header = struct.pack("<5I", CVOC_MAGIC, CVOC_VERSION, len(words), len(lookup), len(pool))
    offset_bytes = struct.pack(f"<{len(offsets)}I", *offsets)
    lookup_bytes = struct.pack(f"<{len(lookup)}I", *lookup)
    out_cvoc.parent.mkdir(parents=True, exist_ok=True)
    out_cvoc.write_bytes(header + offset_bytes + lookup_bytes + pool)
    return out_cvoc


def check(checkpoint: Path, package: Path, count: int, int8: bool = False):
    import coremltools as ct

    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    end_token = bool(state["config"].get("end_token", False))
    scorer = Scorer(checkpoint, int8)
    mlmodel = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    contexts = []
    for line in open(AUTOCORRECT_SET):
        if not line.startswith("#"):
            contexts.append(bs.context_words(line.split("\t", 1)[0]))
        if len(contexts) >= count:
            break
    worst, end_worst, differ, times = 0.0, 0.0, 0, []
    for ctx in contexts:
        ids = [BOS] + [
            scorer.token_id(w, is_sentence_start=(idx == 0 and len(ctx) < scorer.context))
            for idx, w in enumerate(ctx)
        ]
        ids = ids[-scorer.context:]
        tokens = np.full((1, scorer.context), PAD, dtype=np.int32)
        tokens[0, scorer.context - len(ids):] = ids
        ref = scorer.distribution(ctx).numpy()
        t = time.perf_counter()
        got = mlmodel.predict({"tokens": tokens})["log_probs"][0]
        times.append(time.perf_counter() - t)
        top = ref > -20  # compare where it matters
        worst = max(worst, float(np.abs(ref[top] - got[top]).max()))
        differ += int(ref[scorer.n_specials:].argmax() != got[scorer.n_specials:].argmax())
        if end_token:
            with torch.no_grad():
                ref_end = float(scorer.model.keyboard_log_probs(torch.from_numpy(tokens), end_token=True)[0, BOS])
            end_worst = max(end_worst, abs(ref_end - float(got[BOS])))
    times.sort()
    end_note = f", max end_token diff {end_worst:.4f}" if end_token else ""
    print(f"check: {len(contexts)} sentences, largest log-probability difference {worst:.4f}, top word differs on "
          f"{differ}{end_note}; Core ML CPU {1000 * times[len(times) // 2]:.2f} ms median, "
          f"{1000 * times[int(len(times) * 0.95)]:.2f} ms 95th percentile")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--name", default="cursive-context")
    parser.add_argument("--precision", choices=["fp16", "int8", "fp32"], default="fp16")
    parser.add_argument("--check", type=int, default=500)
    args = parser.parse_args()
    package = export(args.checkpoint, args.name, args.precision)
    if args.check and platform.system() == "Darwin" and AUTOCORRECT_SET.exists():
        check(args.checkpoint, package, args.check, args.precision == "int8")


if __name__ == "__main__":
    main()
