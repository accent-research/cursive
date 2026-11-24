"""Scores the autocorrect evaluation's context queries with FUTO's context model (2026-11-24).

Measurement only: FUTO's weights (FUTO Model Weights License) are never shipped or trained on.
Needs ExecuTorch's Python runtime in its own environment, outside the repo:

    uv venv ~/.cache/cursive-executorch/.venv && uv pip install --python ~/.cache/cursive-executorch/.venv/bin/python executorch numpy
    ~/.cache/cursive-executorch/.venv/bin/python -I training/futo_lm_score_queries.py <repo> <queries.jsonl> <scores.tsv>

The queries come from `AutocorrectTuningTests.dumpContextQueries` (CURSIVE_AUTOCORRECT_DUMP); the
scores go to `blendASecondContextModel` (CURSIVE_AUTOCORRECT_BLEND). Next-word scores are
h · E0[id] + b0[id]; row = vocabulary line + 1."""
import sys, json, torch
from pathlib import Path
from executorch.runtime import Runtime
repo, dump, out = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
d = repo / "ThirdParty/FUTOSwipe"
prog = Runtime.get().load_program(str(d / "chosen_planarian_context_lm.pte"))
vocab = [l.rstrip("\n") for l in open(d / "chosen_planarian_vocab.txt")]
idx = {w: i + 1 for i, w in enumerate(vocab) if i + 1 < 32768}
fwd = prog.load_method("forward"); E0, b0, _, _ = prog.load_method("get_embeddings").execute([])
def fid(w):
    w = w.replace("’", "'")
    return idx.get(w) or idx.get(w.lower()) or idx.get(w.capitalize()) or (idx.get("I" + w[1:]) if w[:1] == "i" else None)
cache = {}
def dist(ctx):
    k = tuple(ctx)
    if k in cache: return cache[k]
    ids = [fid(w) for w in ctx]
    while None in ids: ids = ids[ids.index(None) + 1:]
    r = None
    if ids:
        ids = ids[-16:]
        tok = torch.zeros((1, 16), dtype=torch.int64)
        for i, v in enumerate(ids): tok[0, 16 - len(ids) + i] = v
        h = fwd.execute([tok, torch.zeros((1, 16, 2), dtype=torch.int64)])[0][0, -1]
        r = torch.log_softmax(E0 @ h + b0, 0)
    cache[k] = r
    return r
n = 0
with open(out, "w") as f:
    for line in open(dump):
        q = json.loads(line); row, ctx = q["row"], q["context"]
        lp = dist(ctx)
        if lp is not None:
            for w in q["words"]:
                i = fid(w)
                if i: f.write(f"{row}\t{w}\t{float(lp[i]):.4f}\n"); n += 1
        for pair in q["pairs"]:
            a, b = pair.split(" ")
            lp2 = dist(ctx + [a]); i = fid(b)
            if lp2 is not None and i: f.write(f"{row}\t{pair}\t{float(lp2[i]):.4f}\n"); n += 1
print("scored", n)
