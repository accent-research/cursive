"""Autocorrect evaluation set from public text (2026-11-24, the noisy-channel refactor).

Sentences from a pinned C4 shard the context model never counted (`c4-shards.txt`, shard 00063;
the model uses the first 16, the dictionary 4), with one thumb-style typo put into a word, or no
typo at all (to count correct words wrongly changed). Never the user's own typing.

    uv run python -m cursive_train.typo_eval [--rows 20000]

Writes `data/eval/autocorrect/c4-00063.tsv`: text before the word (from the sentence start),
what was typed, what was meant (two words for a space-bar slip or a join), and the kind of typo.
`AutocorrectEvaluationTests` reads it (`TEST_RUNNER_CURSIVE_AUTOCORRECT_EVAL`).

The typo kinds and their shares are a guess at how thumbs mistype, matching the edits
autocorrect looks for: a neighbouring key, two letters swapped, a letter dropped, a letter added
(a neighbour or a doubled letter), a letter by the space bar for the space, two words joined,
and a contraction without its apostrophe.
"""

import argparse
import gzip
import hashlib
import json
import random
import re
import urllib.request
from pathlib import Path

from .ngrams import C4_URL, SENTENCE, shards
from .paths import DATA_DIR

SHARD = "00063"
CACHE = Path.home() / ".cache" / "cursive-c4"
OUT = DATA_DIR / "eval" / "autocorrect" / f"c4-{SHARD}.tsv"
SEED = 20261124

ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
# Letters a thumb aiming for the space bar hits (the bottom row's middle, as in the keyboard).
SPACE_NEIGHBOURS = "xcvbnm"
KINDS = {"neighbour": 40, "swap": 10, "drop": 15, "insert": 15, "spacebar": 7, "join": 8, "apostrophe": 5}
WORD = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
CLEAN_SENTENCE = re.compile(r"[A-Za-z][A-Za-z ,;:'\"()\-]*[.!?]")


def neighbours() -> dict[str, str]:
    position = {c: (r, i + 0.5 * r) for r, row in enumerate(ROWS) for i, c in enumerate(row)}
    return {
        c: "".join(d for d, (r2, x2) in position.items() if d != c and abs(r2 - r) <= 1 and abs(x2 - x) <= 1.0)
        for c, (r, x) in position.items()
    }


NEAR = neighbours()


def fetch() -> Path:
    commit, pinned = shards()
    sha = dict(pinned)[SHARD]
    path = CACHE / f"c4-train.{SHARD}-of-01024.json.gz"
    if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == sha:
        return path
    CACHE.mkdir(parents=True, exist_ok=True)
    partial = path.with_suffix(".part")
    urllib.request.urlretrieve(C4_URL.format(commit=commit, shard=SHARD), partial)
    if hashlib.sha256(partial.read_bytes()).hexdigest() != sha:
        raise SystemExit(f"shard {SHARD}: SHA-256 mismatch")
    partial.rename(path)
    return path


def sentences(path: Path, wanted: int, rng: random.Random) -> list[str]:
    found: list[str] = []
    seen: set[str] = set()
    with gzip.open(path, "rt") as f:
        for line in f:
            for s in SENTENCE.split(json.loads(line)["text"]):
                s = s.strip().replace("’", "'")
                words = s.split()
                if 5 <= len(words) <= 30 and CLEAN_SENTENCE.fullmatch(s) and s not in seen:
                    seen.add(s)
                    found.append(s)
            if len(found) >= wanted * 3:
                break
    rng.shuffle(found)
    return found


def mistype(word: str, kind: str, rng: random.Random) -> str | None:
    letters = list(word)
    spots = [i for i, c in enumerate(letters) if c.lower() in NEAR]
    if kind == "neighbour" and spots:
        i = rng.choice(spots)
        c = rng.choice(NEAR[letters[i].lower()])
        letters[i] = c.upper() if letters[i].isupper() else c
    elif kind == "swap" and len(word) >= 3:
        pairs = [i for i in range(len(word) - 1) if letters[i] != letters[i + 1] and "'" not in letters[i : i + 2]]
        if not pairs:
            return None
        i = rng.choice(pairs)
        letters[i], letters[i + 1] = letters[i + 1], letters[i]
    elif kind == "drop" and len(word) >= 4:
        i = rng.choice(range(1, len(word)))
        del letters[i]
    elif kind == "insert" and len(word) >= 3 and spots:
        i = rng.choice(spots)
        extra = letters[i].lower() if rng.random() < 0.4 else rng.choice(NEAR[letters[i].lower()])
        letters.insert(i + 1, extra)
    else:
        return None
    typed = "".join(letters)
    return typed if typed != word else None


def make(n_rows: int) -> list[tuple[str, str, str, str]]:
    rng = random.Random(SEED)
    rows: list[tuple[str, str, str, str]] = []
    kinds = list(KINDS)
    weights = [KINDS[k] for k in kinds]
    pool = sentences(fetch(), n_rows, rng)
    for s in pool:
        if len(rows) >= n_rows:
            break
        found = list(WORD.finditer(s))
        clean = len(rows) % 2 == 0
        if clean:
            m = rng.choice(found)
            rows.append((s[: m.start()], m.group(), m.group(), "clean"))
            continue
        kind = rng.choices(kinds, weights)[0]
        if kind in ("spacebar", "join"):
            pairs = [(a, b) for a, b in zip(found, found[1:]) if s[a.end() : b.start()] == " "
                     and "'" not in a.group() + b.group()]
            if not pairs:
                continue
            a, b = rng.choice(pairs)
            glue = rng.choice(SPACE_NEIGHBOURS) if kind == "spacebar" else ""
            rows.append((s[: a.start()], a.group() + glue + b.group(), a.group() + " " + b.group(), kind))
        elif kind == "apostrophe":
            withs = [m for m in found if "'" in m.group()]
            if not withs:
                continue
            m = rng.choice(withs)
            rows.append((s[: m.start()], m.group().replace("'", ""), m.group(), kind))
        else:
            candidates = [m for m in found if len(m.group()) >= 2 and "'" not in m.group()]
            rng.shuffle(candidates)
            for m in candidates:
                if typed := mistype(m.group(), kind, rng):
                    rows.append((s[: m.start()], typed, m.group(), kind))
                    break
    return rows


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rows", type=int, default=20000)
    args = parser.parse_args()
    rows = make(args.rows)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w") as f:
        f.write("# before\ttyped\tmeant\tkind (typo_eval.py, C4 shard %s, seed %d)\n" % (SHARD, SEED))
        for row in rows:
            f.write("\t".join(row) + "\n")
    counts: dict[str, int] = {}
    for row in rows:
        counts[row[3]] = counts.get(row[3], 0) + 1
    print(OUT, len(rows), counts)


if __name__ == "__main__":
    main()
