"""Tunes the word search's constants for our encoder and n-gram table together (2026-11-14).

Coordinate search on `swipe1-dev` in context (never reported): each round tries every constant
scaled up and down and keeps any change that raises top-1; the step halves when a round finds
nothing. The test sets are scored once at the end with the best constants, next to the shipped
ones. Usage:
    uv run python -m cursive_train.tune_search --model multilayout --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
"""
import argparse
import json
import multiprocessing as mp
import time
from pathlib import Path

import numpy as np

from .beamsearch import ENCODER_ONLY, score_set

TUNED = ["gamma", "lam", "beta", "double", "capitalized", "alpha"]


def top(ranks: np.ndarray, k: int) -> float:
    return float((ranks < k).mean() * 100)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--ngram", type=Path, required=True)
    parser.add_argument("--alpha", type=float, default=0.4)
    parser.add_argument("--rounds", type=int, default=6)
    parser.add_argument("--workers", type=int, default=mp.cpu_count())
    parser.add_argument("--out", type=Path, default=Path("runs/search-tune.json"))
    args = parser.parse_args()

    def run(values: dict, sets=("swipe1-dev",)) -> dict:
        params = {k: v for k, v in values.items() if k != "alpha"}
        return {s: score_set(s, args.model, None, args.workers, args.ngram, values["alpha"], params=params) for s in sets}

    best = dict(ENCODER_ONLY, alpha=args.alpha)
    t = time.time()
    best_top1 = top(run(best)["swipe1-dev"], 1)
    print(f"start: dev top-1 {best_top1:.2f} % ({time.time() - t:.0f} s per evaluation)", flush=True)
    step = 0.25
    history = []
    for round_ in range(args.rounds):
        improved = False
        for name in TUNED:
            for factor in (1 + step, 1 - step):
                trial = dict(best)
                trial[name] = best[name] * factor
                score = top(run(trial)["swipe1-dev"], 1)
                history.append({"round": round_, "name": name, "value": trial[name], "top1": score})
                print(f"round {round_} {name} {trial[name]:.4f}: {score:.2f} %", flush=True)
                if score > best_top1 + 0.005:
                    best, best_top1, improved = trial, score, True
                    print(f"  kept ({best_top1:.2f} %)", flush=True)
                    break
        if not improved:
            step /= 2
            print(f"no gain: step {step}", flush=True)
            if step < 0.03:
                break

    tests = ("swipe1-test", "kasroz", "clearflow")
    shipped = run(dict(ENCODER_ONLY, alpha=args.alpha), tests)
    tuned = run(best, tests)
    summary = {"best": best, "dev_top1": best_top1, "history": history, "tests": {}}
    for s in tests:
        row = {f"{name} top-{k}": top(r[s], k) for name, r in (("shipped", shipped), ("tuned", tuned)) for k in (1, 3, 10)}
        summary["tests"][s] = row
        print(s, " ".join(f"{k} {v:.2f}" for k, v in row.items()), flush=True)
    args.out.write_text(json.dumps(summary, indent=2))
    print("best:", json.dumps(best), flush=True)


if __name__ == "__main__":
    main()
