"""Context models of several sizes with random weights, for timing and memory on the phone (0.5).

    uv run python -m cursive_train.lm_bench [--out ../CursiveTests/ContextBenchmark] [--shapes 128x2 256x2 ...]

Time and memory depend on a model's shape and precision, not on its training, so these stand in for
models not trained yet. Writes `Bench<width>x<layers><FP16|INT8>.mlpackage` per shape and precision
(`lm_export.convert`: fp16, and fp16 with 8-bit weights) and times each on the Mac's CPU. The phone
side is `CursiveTests/ContextModelBenchmarkTests` (`scripts/benchmark-context-models.sh`).
"""

import argparse
import shutil
import time
from pathlib import Path

import numpy as np
import torch

from .lm_export import convert, package_size
from .lm_model import BOS, PAD, ContextLM, parameter_count
from .paths import TRAINING_DIR

SHAPES = ["64x2", "128x2", "128x4", "256x2", "256x4", "384x2", "512x2"]
PRECISIONS = ["fp16", "int8"]


def mac_timing(package: Path, context: int, calls: int = 200) -> tuple[float, float]:
    import coremltools as ct

    model = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    rng = np.random.default_rng(1)
    times = []
    for i in range(calls + 5):
        tokens = np.full((1, context), PAD, dtype=np.int32)
        n = 1 + i % context
        tokens[0, -n:] = rng.integers(3, 32768, n)
        tokens[0, -n] = BOS
        t = time.perf_counter()
        model.predict({"tokens": tokens})
        if i >= 5:
            times.append(time.perf_counter() - t)
    times.sort()
    return 1000 * times[len(times) // 2], 1000 * times[int(len(times) * 0.95)]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out", type=Path, default=TRAINING_DIR.parent / "CursiveTests" / "ContextBenchmark")
    parser.add_argument("--shapes", nargs="*", default=SHAPES)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    torch.manual_seed(1)
    print("model\tparameters\tMB\tmac_p50_ms\tmac_p95_ms", flush=True)
    for shape in args.shapes:
        width, layers = (int(x) for x in shape.split("x"))
        model = ContextLM(dim=width, layers=layers, heads=max(1, width // 32)).eval()
        for precision in PRECISIONS:
            name = f"Bench{width}x{layers}{precision.upper()}"
            out = args.out / f"{name}.mlpackage"
            shutil.rmtree(out, ignore_errors=True)
            mlmodel = convert(model, precision)
            mlmodel.user_defined_metadata.update({"width": str(width), "layers": str(layers),
                                                  "precision": precision})
            mlmodel.save(str(out))
            p50, p95 = mac_timing(out, model.context)
            print(f"{name}\t{parameter_count(model)}\t{package_size(out) / 1e6:.2f}\t{p50:.2f}\t{p95:.2f}", flush=True)


if __name__ == "__main__":
    main()
