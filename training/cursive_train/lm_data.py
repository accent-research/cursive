"""Data for the neural context model (0.5; `docs/training-plan.md` → Neural context model for 0.5).

    uv run python -m cursive_train.lm_data vocab                 # data/lm/vocab.txt, from the n-gram counts
    uv run python -m cursive_train.lm_data tokenize --shards 16  # word ids per C4 shard, in CURSIVE_LM_DATA

`vocab`: the most common words in the pinned C4 shards that the app's dictionary has, lowercased like
the n-gram table, ranked by the unigram counts `ngrams count` cached (CURSIVE_NGRAM_COUNTS). Ids 0–2
are <pad>, <s> (a sentence start) and <unk>; words follow from id 3, most common first.

`tokenize`: streams the same pinned shards as the n-gram table (`c4-shards.txt`, SHA-256 checked),
drops documents sharing an 8-word run with the evaluation prompts (as `ngrams count` does), and writes
each shard's sentences as one uint16 array (`<shard>.npy`: <s> then the sentence's word ids, repeated)
to CURSIVE_LM_DATA (default data/lm/tokens; ~250 MB a shard: keep it out of a synced folder). Shard
00063 is never used: it's the autocorrect evaluation set (`typo_eval.py`).
"""

import argparse
import hashlib
import json
import os
import subprocess
import time
import zlib
from multiprocessing import Pool
from pathlib import Path

import numpy as np

from .ngrams import C4_URL, COUNTS_DIR, START, UNK, eval_hashes, shards, tokens, vocabulary, window_hashes
from .paths import DATA_DIR

LM_DIR = DATA_DIR / "lm"
VOCAB = LM_DIR / "vocab.txt"
TOKENS_DIR = Path(os.environ.get("CURSIVE_LM_DATA", LM_DIR / "tokens")).expanduser()
SPECIALS = ["<pad>", "<s>", "<unk>"]
PAD, BOS, UNKNOWN = 0, 1, 2
VOCAB_SIZE = 32768
HELD_OUT = {"00063"}


def build_vocab(size: int = VOCAB_SIZE) -> list[str]:
    ngram_vocab = vocabulary()
    counts = np.zeros(len(ngram_vocab), dtype=np.int64)
    files = sorted(COUNTS_DIR.glob("*.npz"))
    if not files:
        raise SystemExit(f"no n-gram counts in {COUNTS_DIR}: run `ngrams count` first (or set CURSIVE_NGRAM_COUNTS)")
    for path in files:
        with np.load(path) as z:
            counts += z["uni"].astype(np.int64)
    order = [i for i in np.argsort(-counts, kind="stable") if ngram_vocab[i] not in (START, UNK) and counts[i] > 0]
    chosen = order[: size - len(SPECIALS)]
    words_total = counts.sum() - counts[ngram_vocab.index(START)]
    print(f"{len(chosen):,} words from {len(files)} shards' counts cover "
          f"{100 * counts[chosen].sum() / words_total:.2f} % of word tokens")
    return SPECIALS + [ngram_vocab[i] for i in chosen]


def load_vocab() -> dict[str, int]:
    words = VOCAB.read_text().split("\n")
    return {w: i for i, w in enumerate(words) if w}


def tokenize_shard(args) -> str:
    shard, sha, commit = args
    out = TOKENS_DIR / f"{shard}.npy"
    if out.exists():
        return f"{shard}: cached"
    started = time.time()
    index = load_vocab()
    # The evaluation-overlap filter works on its own ids (any word→id map with <s> and <unk>).
    hash_index = dict(index)
    hash_index[START], hash_index[UNK] = BOS, UNKNOWN
    contaminated = eval_hashes(hash_index)
    parts, docs, dropped = [], 0, 0

    def handle(line: bytes):
        nonlocal docs, dropped
        docs += 1
        ids = []
        for sent in tokens(json.loads(line)["text"]):
            ids.append(BOS)
            ids.extend(index.get(w, UNKNOWN) for w in sent)
        if not ids:
            return
        arr = np.array(ids, dtype=np.int64)
        hashes = window_hashes(arr, BOS, UNKNOWN)
        if len(contaminated) and len(hashes):
            hit = contaminated[np.minimum(np.searchsorted(contaminated, hashes), len(contaminated) - 1)] == hashes
            if hit.any():
                dropped += 1
                return
        parts.append(arr.astype(np.uint16))

    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    pending = b""
    url = C4_URL.format(commit=commit, shard=shard)
    with subprocess.Popen(["curl", "-sSfL", "--retry", "5", url], stdout=subprocess.PIPE) as curl:
        while chunk := curl.stdout.read(1 << 20):
            digest.update(chunk)
            data = pending + inflate.decompress(chunk)
            while inflate.eof and inflate.unused_data:  # concatenated gzip members
                rest = inflate.unused_data
                inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
                data += inflate.decompress(rest)
            lines = data.split(b"\n")
            pending = lines.pop()
            for line in lines:
                if line:
                    handle(line)
    if curl.returncode or not inflate.eof:
        raise SystemExit(f"{shard}: download failed or ended early (curl exit {curl.returncode})")
    for line in (pending + inflate.flush()).split(b"\n"):
        if line:
            handle(line)
    if digest.hexdigest() != sha:
        raise SystemExit(f"{shard}: SHA-256 mismatch")
    ids = np.concatenate(parts)
    TOKENS_DIR.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".tmp.npy")
    np.save(tmp, ids)
    tmp.rename(out)
    unknown = float((ids == UNKNOWN).mean())
    return (f"{shard}: {len(ids):,} tokens ({100 * unknown:.2f} % unknown), {docs:,} docs ({dropped} dropped as "
            f"overlapping the evaluation prompts), {time.time() - started:.0f} s")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    v = sub.add_parser("vocab")
    v.add_argument("--size", type=int, default=VOCAB_SIZE)
    t = sub.add_parser("tokenize")
    t.add_argument("--shards", type=int, default=16)
    t.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    if args.command == "vocab":
        words = build_vocab(args.size)
        LM_DIR.mkdir(parents=True, exist_ok=True)
        VOCAB.write_text("\n".join(words) + "\n")
        print(f"wrote {VOCAB} ({len(words):,} entries)")
    else:
        if not VOCAB.exists():
            raise SystemExit(f"{VOCAB} missing: run `lm_data vocab` first")
        commit, pinned = shards()
        jobs = [(shard, sha, commit) for shard, sha in pinned[: args.shards] if shard not in HELD_OUT]
        with Pool(args.workers) as pool:
            for message in pool.imap_unordered(tokenize_shard, jobs):
                print(message, flush=True)


if __name__ == "__main__":
    main()
