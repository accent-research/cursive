"""Hard negatives for the encoder (data source 1 of the look-alike work, design-notes item 23):
per word, the words our own search confuses it with, from candidates mined with the shipped
encoder (`rerank mine`, `data/rerank/train-multilayout.npz`, training swipes only).

    uv run python -m cursive_train.negatives [--k 8] [--within 4.0]

A candidate counts as a confusion of the true word when the search ranked it above the truth, or
within `--within` of the truth's score. Words are counted over all their swipes and the most
frequent `--k` kept. Writes `data/negatives/table.json` ({word: [negatives]}), used by
`train.py` with a config's `hard_negatives`.
"""

import argparse
import json
from collections import Counter, defaultdict

import numpy as np

from .paths import DATA_DIR

MINED = DATA_DIR / "rerank" / "train-multilayout.npz"
OUT = DATA_DIR / "negatives" / "table.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--k", type=int, default=8)
    parser.add_argument("--within", type=float, default=4.0)
    args = parser.parse_args()
    d = np.load(MINED, allow_pickle=False)
    words, cands = d["words"], d["candidates"]
    counts: dict[str, Counter] = defaultdict(Counter)
    for word, raw in zip(words, cands):
        c = json.loads(raw)
        truth = next((s for k, s, _ in c if k == word), None)
        for k, s, _ in c:
            if k == word:
                continue
            if truth is None or s >= truth - args.within:
                counts[word][k] += 1
    table = {w: [n for n, _ in c.most_common(args.k)] for w, c in counts.items() if c}
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(table, sort_keys=True))
    sizes = [len(v) for v in table.values()]
    covered = np.mean([w in table for w in words])
    print(f"{OUT.relative_to(DATA_DIR.parent)}: {len(table):,} words, {np.mean(sizes):.1f} negatives each; "
          f"{100 * covered:.1f} % of the mined swipes' words covered")


if __name__ == "__main__":
    main()
