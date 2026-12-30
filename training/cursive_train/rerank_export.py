"""Export a `RelativeReranker` checkpoint (T2.3b) to Core ML and verify parity against PyTorch.

    uv run python -m cursive_train.rerank_export runs/rerank-rel/<time>/best.pt
        [--name cursive-reranker] [--precision fp16|fp32] [--check 500]
        [--eval-npz data/rerank-rel/eval-swipe1-test.npz]
        [--dump-swift-fixture /tmp/rerank_parity_fixture.json --fixture-count 50]

Writes `data/models/<name>-<precision>.mlpackage` (gitignored): an ML Program with fixed shapes:
  - `letter_feats`: [16, 24, 14] float32
  - `letter_mask`:  [16, 24] float32 (1.0 valid, 0.0 padded)
  - `cand_feats`:   [16, 6] float32
  - output `scores`: [16] float32
"""

from __future__ import annotations

import argparse
import json
import math
import platform
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from .evalset import EVAL_DIR
from .layouts import MAX_KEYS
from .paths import DATA_DIR, portable
from .rerank_rel import (
    CANDIDATES,
    CAND_FEATS,
    LETTER_FEATS,
    MAX_LETTERS,
    MINED_DIR,
    RelativeReranker,
    _candidate_letter_features,
    _path_kinematics,
    letter_classes,
    se2_key_pitch,
)

MODELS_DIR = DATA_DIR / "models"


class TraceableRelativeReranker(nn.Module):
    """Branch-free export wrapper matching `RelativeReranker.eval()` numerically."""

    def __init__(self, model: RelativeReranker):
        super().__init__()
        self.letter_in = model.letter_in
        self.register_buffer("pos_weight", model.pos.weight[:MAX_LETTERS].detach().clone())
        self.register_buffer("slot0", torch.zeros(1, MAX_LETTERS, dtype=torch.float32))
        self.slot0[0, 0] = 1.0
        self.layers = model.encoder.layers
        self.heads = int(self.layers[0].self_attn.num_heads)
        self.width = int(model.letter_in.out_features)
        self.head_dim = self.width // self.heads
        self.scale = float(self.head_dim ** -0.5)
        self.cand_in = model.cand_in
        self.head_in = model.head[0]
        self.head_out = model.head[3]

    def forward(
        self,
        letter_feats: torch.Tensor,  # [16, 24, 14]
        letter_mask: torch.Tensor,   # [16, 24] float (0 or 1)
        cand_feats: torch.Tensor,    # [16, 6]
    ) -> torch.Tensor:               # [16]
        x = self.letter_in(letter_feats) + self.pos_weight
        mask_f = (letter_mask > 0.5).to(x.dtype)
        has_any = mask_f.sum(dim=-1, keepdim=True) > 0.5
        slot0 = self.slot0.to(x.dtype).expand_as(mask_f)
        safe_mask = torch.where(has_any, mask_f, slot0)
        attn_bias = (1.0 - safe_mask).unsqueeze(1).unsqueeze(2) * -1e4

        for layer in self.layers:
            u = layer.norm1(x)
            qkv = F.linear(u, layer.self_attn.in_proj_weight, layer.self_attn.in_proj_bias)
            q, k, v = qkv.chunk(3, dim=-1)
            q = q.view(CANDIDATES, MAX_LETTERS, self.heads, self.head_dim).transpose(1, 2)
            k = k.view(CANDIDATES, MAX_LETTERS, self.heads, self.head_dim).transpose(1, 2)
            v = v.view(CANDIDATES, MAX_LETTERS, self.heads, self.head_dim).transpose(1, 2)
            attn = torch.matmul(q, k.transpose(-2, -1)) * self.scale + attn_bias
            probs = torch.softmax(attn, dim=-1)
            ctx = torch.matmul(probs, v).transpose(1, 2).contiguous().view(CANDIDATES, MAX_LETTERS, self.width)
            x = x + layer.self_attn.out_proj(ctx)
            x = x + layer.linear2(F.gelu(layer.linear1(layer.norm2(x))))

        w = mask_f.unsqueeze(-1)
        mean_pool = (x * w).sum(dim=1) / w.sum(dim=1).clamp(min=1.0)
        raw_max = (x + (1.0 - w) * -1e4).amax(dim=1)
        max_pool = raw_max * has_any.to(x.dtype)
        cand_h = self.cand_in(cand_feats)
        h_cat = torch.cat([mean_pool, max_pool, cand_h], dim=-1)
        return self.head_out(F.gelu(self.head_in(h_cat))).squeeze(-1)


def load_reranker(checkpoint: Path) -> tuple[RelativeReranker, dict]:
    state = torch.load(checkpoint, map_location="cpu", weights_only=False)
    model = RelativeReranker(
        width=int(state.get("width", 96)),
        layers=int(state.get("layers", 2)),
        heads=int(state.get("heads", 4)),
        ffn=int(state.get("ffn", 256)),
        dropout=0.0,
    )
    model.load_state_dict(state["model"])
    return model.eval(), state


def export(checkpoint: Path, name: str, precision: str) -> Path:
    import coremltools as ct

    model, state = load_reranker(checkpoint)
    wrapped = TraceableRelativeReranker(model).eval()
    example = (
        torch.zeros(CANDIDATES, MAX_LETTERS, LETTER_FEATS, dtype=torch.float32),
        torch.ones(CANDIDATES, MAX_LETTERS, dtype=torch.float32),
        torch.zeros(CANDIDATES, CAND_FEATS, dtype=torch.float32),
    )
    with torch.no_grad():
        traced = torch.jit.trace(wrapped, example)
    started = time.time()
    compute_precision = ct.precision.FLOAT16 if precision == "fp16" else ct.precision.FLOAT32
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="letter_feats", shape=(CANDIDATES, MAX_LETTERS, LETTER_FEATS), dtype=np.float32),
            ct.TensorType(name="letter_mask", shape=(CANDIDATES, MAX_LETTERS), dtype=np.float32),
            ct.TensorType(name="cand_feats", shape=(CANDIDATES, CAND_FEATS), dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="scores", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=compute_precision,
        minimum_deployment_target=ct.target.iOS18,
    )
    n_params = sum(p.numel() for p in model.parameters())
    mlmodel.short_description = "Cursive candidate-relative swipe reranker over top-16 CTC survivors."
    mlmodel.user_defined_metadata.update({
        "checkpoint": portable(checkpoint),
        "epoch": str(state.get("epoch", "")),
        "beta": str(float(state.get("beta", 1.0))),
        "precision": precision,
        "parameters": str(n_params),
        "width": str(int(state.get("width", 96))),
        "layers": str(int(state.get("layers", 2))),
        "heads": str(int(state.get("heads", 4))),
        "ffn": str(int(state.get("ffn", 256))),
    })
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    out = MODELS_DIR / f"{name}-{precision}.mlpackage"
    mlmodel.save(str(out))
    size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
    print(f"{out.relative_to(DATA_DIR.parent)}: {size / 1e6:.2f} MB, {n_params:,} params, "
          f"beta={state.get('beta', 1.0)}, converted in {time.time() - started:.1f} s", flush=True)
    return out


def check(checkpoint: Path, package: Path, eval_npz: Path, count: int) -> dict:
    import coremltools as ct

    model, state = load_reranker(checkpoint)
    wrapped = TraceableRelativeReranker(model).eval()
    beta = float(state.get("beta", 1.0))
    data = np.load(eval_npz, allow_pickle=False)
    n = min(count, len(data["letter_feats"]))
    lf = data["letter_feats"][:n].astype(np.float32)
    lm_bool = data["letter_mask"][:n].astype(bool)
    lm_f = lm_bool.astype(np.float32)
    cf = data["cand_feats"][:n].astype(np.float32)
    present = data["present"][:n].astype(bool)
    base_scores = data["base_scores"][:n].astype(np.float32)

    with torch.no_grad():
        ref = model(
            torch.from_numpy(lf),
            torch.from_numpy(lm_bool),
            torch.from_numpy(cf),
        ).numpy()
        traced_out = np.stack([
            wrapped(torch.from_numpy(lf[i]), torch.from_numpy(lm_f[i]), torch.from_numpy(cf[i])).numpy()
            for i in range(n)
        ])
    wrap_diff = float(np.abs(ref[present] - traced_out[present]).max())
    print(f"wrapper vs RelativeReranker on {n} swipes: max |diff| {wrap_diff:.2e}", flush=True)
    if wrap_diff >= 1e-4:
        raise SystemExit(f"FAIL: wrapper divergence {wrap_diff:.2e} >= 1e-4")

    mlmodel = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    cm_out = np.empty((n, CANDIDATES), dtype=np.float32)
    seconds = []
    for i in range(n):
        t0 = time.perf_counter()
        res = mlmodel.predict({
            "letter_feats": lf[i],
            "letter_mask": lm_f[i],
            "cand_feats": cf[i],
        })["scores"]
        seconds.append(time.perf_counter() - t0)
        cm_out[i] = res

    cm_diff = float(np.abs(ref[present] - cm_out[present]).max())
    ref_top1 = np.argmax(np.where(present, base_scores + beta * ref, -1e9), axis=1)
    cm_top1 = np.argmax(np.where(present, base_scores + beta * cm_out, -1e9), axis=1)
    agree = int((ref_top1 == cm_top1).sum())
    pct = 100.0 * agree / max(n, 1)
    ms = np.array(seconds[10:] or seconds) * 1000.0
    summary = {
        "count": n,
        "wrap_max_diff": wrap_diff,
        "coreml_max_diff": cm_diff,
        "top1_agree": agree,
        "top1_agree_pct": pct,
        "p50_ms": float(np.percentile(ms, 50)),
        "p95_ms": float(np.percentile(ms, 95)),
    }
    print(
        f"{package.name} (cpu) vs PyTorch on {n} swipes: max |diff| {cm_diff:.4f}, "
        f"top-1 agree {agree}/{n} ({pct:.2f}%), "
        f"predict p50 {summary['p50_ms']:.2f} ms, p95 {summary['p95_ms']:.2f} ms on {platform.machine()} "
        f"(Python overhead included)",
        flush=True,
    )
    return summary


def dump_swift_fixture(
    package: Path,
    eval_npz: Path,
    out_path: Path,
    fixture_count: int,
    eval_set: str = "swipe1-test",
    emissions_name: str = "multilayout-kinematics-pause",
    eval_dir: Path = EVAL_DIR,
) -> None:
    import coremltools as ct

    data = np.load(eval_npz, allow_pickle=False)
    folder = eval_dir / eval_set
    meta = json.loads((folder / "meta.json").read_text())
    total = int(meta["count"])
    points = np.fromfile(folder / "points.f32", dtype="<f4")[: total * 128].reshape(total, 2, 64)
    keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(MAX_KEYS, 2)
    mask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(bool)
    emissions_path = folder / f"emissions-{emissions_name}.f32"
    emissions = np.fromfile(emissions_path, dtype="<f4")[: total * 32 * 65].reshape(total, 32, 65)
    cls_map = letter_classes(meta["letters"])
    pitch = se2_key_pitch(keys, mask)

    mlmodel = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    beta = float(mlmodel.user_defined_metadata.get("beta", 1.0))

    cases = []
    for i in range(min(fixture_count, total)):
        cands = json.loads(str(data["candidates"][i]))
        lf = data["letter_feats"][i].astype(np.float32)
        lm = data["letter_mask"][i].astype(np.float32)
        cf = data["cand_feats"][i].astype(np.float32)
        present = data["present"][i].astype(bool)
        # Re-verify first candidate matches raw feature extractor
        xy, rel_speed, cos_turn = _path_kinematics(points[i])
        re_lf, _, _ = _candidate_letter_features(cands[0][0], emissions[i], xy, rel_speed, cos_turn, keys, mask, cls_map, pitch)
        if not np.allclose(re_lf, lf[0], atol=1e-4):
            raise SystemExit(f"fixture mismatch on swipe {i}: max diff {np.abs(re_lf - lf[0]).max()}")
        scores = mlmodel.predict({
            "letter_feats": lf,
            "letter_mask": lm,
            "cand_feats": cf,
        })["scores"].astype(np.float32)
        n_c = int(present.sum())
        cases.append({
            "index": i,
            "letters": meta["letters"],
            "points": [round(float(x), 7) for x in points[i].reshape(-1)],
            "keys": [round(float(x), 7) for x in keys.reshape(-1)],
            "mask": [bool(x) for x in mask],
            "emissions": [round(float(x), 6) for x in emissions[i].reshape(-1)],
            "candidates": [
                {"word": w, "score": float(s), "lm": None if lm_v is None else float(lm_v)}
                for w, s, lm_v in cands[:n_c]
            ],
            "pitch": float(pitch),
            "letter_feats": [float(x) for x in lf[:n_c].reshape(-1)],
            "letter_mask": [float(x) for x in lm[:n_c].reshape(-1)],
            "cand_feats": [float(x) for x in cf[:n_c].reshape(-1)],
            "scores": [float(x) for x in scores[:n_c]],
        })
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps({"beta": beta, "cases": cases}) + "\n")
    print(f"wrote {len(cases)} parity fixture cases to {out_path} ({out_path.stat().st_size / 1e6:.2f} MB)", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--name", default="cursive-reranker")
    parser.add_argument("--precision", choices=("fp16", "fp32"), default="fp16")
    parser.add_argument("--check", type=int, default=500)
    parser.add_argument("--eval-npz", type=Path, default=MINED_DIR / "eval-swipe1-test.npz")
    parser.add_argument("--dump-swift-fixture", type=Path)
    parser.add_argument("--fixture-count", type=int, default=50)
    parser.add_argument("--eval-set", default="swipe1-test")
    parser.add_argument("--eval-dir", type=Path, default=EVAL_DIR)
    parser.add_argument("--emissions-name", default="multilayout-kinematics-pause")
    args = parser.parse_args()

    package = export(args.checkpoint, args.name, args.precision)
    if args.check > 0:
        check(args.checkpoint, package, args.eval_npz, args.check)
    if args.dump_swift_fixture:
        dump_swift_fixture(
            package, args.eval_npz, args.dump_swift_fixture,
            args.fixture_count, args.eval_set, args.emissions_name, args.eval_dir,
        )


if __name__ == "__main__":
    main()
