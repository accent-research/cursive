"""Head-aligned WiSE-FT weight interpolation and dev/test sweep for ContextLM checkpoints.

    uv run python -m cursive_train.lm_wiseft interpolate <base.pt> <finetuned.pt> --out <out_dir> --taus 0.0 0.15 0.25 0.35 0.50 1.0
    uv run python -m cursive_train.lm_wiseft sweep <base.pt> <finetuned.pt> --out runs/lm-256x4-morph-end-chat/wiseft

Verifies matching architecture, `n_specials`, and `end_token` before interpolating so the
output head (`<unk-*>`, `<s>` sentence-end) stays strictly aligned across every tau.
"""

from __future__ import annotations

import argparse
import math
import shutil
import subprocess
import sys
from pathlib import Path

import torch

from .lm_data import VOCAB


def _n_specials(cfg: dict) -> int:
    return int(cfg.get("n_specials") or (9 if cfg.get("morph_unk") else 3))


def interpolate_state_dicts(base_sd: dict, ft_sd: dict, tau: float) -> dict:
    if set(base_sd.keys()) != set(ft_sd.keys()):
        raise ValueError("checkpoint state_dict keys do not match")
    out = {}
    alpha = float(tau)
    for key in base_sd:
        a = base_sd[key]
        b = ft_sd[key]
        if a.shape != b.shape:
            raise ValueError(f"shape mismatch for {key}: {a.shape} vs {b.shape}")
        if a.is_floating_point():
            out[key] = ((1.0 - alpha) * a.float() + alpha * b.float()).to(dtype=a.dtype)
        else:
            out[key] = a.clone()
    return out


def write_interpolated(base_path: Path, ft_path: Path, out_dir: Path, taus: list[float]) -> list[tuple[float, Path]]:
    base = torch.load(base_path, map_location="cpu", weights_only=False)
    ft = torch.load(ft_path, map_location="cpu", weights_only=False)
    b_cfg, f_cfg = base["config"], ft["config"]
    for field in ("dim", "layers", "heads", "context", "mlp"):
        if b_cfg.get(field) != f_cfg.get(field):
            raise SystemExit(f"architecture mismatch on {field}: {b_cfg.get(field)} vs {f_cfg.get(field)}")
    if _n_specials(b_cfg) != _n_specials(f_cfg):
        raise SystemExit(f"n_specials mismatch: {_n_specials(b_cfg)} vs {_n_specials(f_cfg)}")
    if bool(b_cfg.get("end_token", False)) != bool(f_cfg.get("end_token", False)):
        raise SystemExit(f"end_token mismatch: {b_cfg.get('end_token')} vs {f_cfg.get('end_token')}")

    vocab_src = base_path.parent / "vocab.txt" if (base_path.parent / "vocab.txt").exists() else VOCAB
    written: list[tuple[float, Path]] = []
    for tau in taus:
        tau_dir = out_dir / f"tau-{tau:.2f}"
        tau_dir.mkdir(parents=True, exist_ok=True)
        if vocab_src.exists():
            shutil.copyfile(vocab_src, tau_dir / "vocab.txt")
        merged = interpolate_state_dicts(base["model"], ft["model"], tau)
        cfg = dict(b_cfg)
        cfg["wiseft_tau"] = tau
        cfg["wiseft_base"] = str(base_path.name)
        cfg["wiseft_finetuned"] = str(ft_path.name)
        ckpt = tau_dir / "best.pt"
        torch.save({"model": merged, "config": cfg}, ckpt)
        written.append((tau, ckpt))
    return written


def _run_eval(args: list[str]) -> str:
    proc = subprocess.run([sys.executable, "-m", *args], check=True, capture_output=True, text=True)
    print(proc.stdout, end="", flush=True)
    if proc.stderr:
        print(proc.stderr, end="", file=sys.stderr, flush=True)
    return proc.stdout


def cmd_interpolate(args: argparse.Namespace) -> None:
    written = write_interpolated(args.base, args.finetuned, args.out, args.taus)
    for tau, path in written:
        print(f"wrote tau={tau:.2f} -> {path}", flush=True)


def cmd_sweep(args: argparse.Namespace) -> None:
    written = write_interpolated(args.base, args.finetuned, args.out, args.taus)
    print("=== Dev Selection Sweep ===", flush=True)
    for tau, ckpt in written:
        print(f"\n--- tau={tau:.2f} ({ckpt}) ---", flush=True)
        _run_eval(["cursive_train.lm_eval", "rank", str(ckpt), "--limit", str(args.rank_limit)])
        _run_eval(["cursive_train.lm_eval", "ends", str(ckpt), "--cases", str(args.end_cases)])
        _run_eval([
            "cursive_train.conversation_eval", str(ckpt),
            "--sets", "taskmaster", "--limit", str(args.conv_limit),
        ])
        if args.swipe_dev:
            _run_eval([
                "cursive_train.lm_eval", "swipes", str(ckpt),
                "--model", args.swipe_model, "--sets", "swipe1-dev",
                "--workers", str(args.workers), "--swift-parity",
            ])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("interpolate", "sweep"):
        p = sub.add_parser(name)
        p.add_argument("base", type=Path)
        p.add_argument("finetuned", type=Path)
        p.add_argument("--out", required=True, type=Path)
        p.add_argument("--taus", nargs="+", type=float, default=[0.0, 0.15, 0.25, 0.35, 0.50, 1.0])
        if name == "sweep":
            p.add_argument("--rank-limit", type=int, default=5000)
            p.add_argument("--end-cases", type=int, default=3000)
            p.add_argument("--conv-limit", type=int, default=400)
            p.add_argument("--swipe-model", default="multilayout-kinematics-pause")
            p.add_argument("--swipe-dev", action="store_true")
            p.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    if any(not math.isfinite(t) or t < 0.0 or t > 1.0 for t in args.taus):
        raise SystemExit("taus must be in [0, 1]")
    if args.cmd == "interpolate":
        cmd_interpolate(args)
    else:
        cmd_sweep(args)


if __name__ == "__main__":
    main()
