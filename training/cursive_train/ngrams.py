"""N-gram context model from C4 web text (phase 6, step c of `docs/training-plan.md`).

    uv run python -m cursive_train.ngrams count --shards 4 [--workers 4]   # stream, count, cache
    uv run python -m cursive_train.ngrams build --shards 4 [--min-bigram 2 --min-trigram 3]

`count` streams pinned C4 shards (`c4-shards.txt`: commit and SHA-256 per shard; ODC-By 1.0),
checks each against its SHA-256, and caches per-shard counts in `data/ngrams/counts/`. Text is
split into sentences and words the way the keyboard reads the text before the cursor
(`SwipeContext`: letters, digits and inner apostrophes; lowercased here), mapped to the
vocabulary (the dictionary word list `ThirdParty/Dictionary/en-US.tsv`, lowercased; other words
become <unk>), and each sentence starts with <s>. **Contamination filter:** documents sharing
any 8-word sequence with the evaluation prompts (FUTO's Wikipedia sentences: swipe-1 test and
dev, swipe-5) are dropped, so in-context scores don't flatter the model.

`build` merges the cached shards, prunes rare pairs and triples, and writes
`data/ngrams/c4-<shards>.ngram` (format below) with stupid-backoff scores: the trigram's relative
frequency c(uvw)/c(uv), else 0.4 × c(vw)/c(v), else 0.4² × c(w)/N. Scores are stored as negative
natural logs in steps of `STEP` nats (one byte each).

File format (little-endian; read by `NGramModel` in CursiveKeyboardKit, memory-mapped):
  header: magic b"CNG1", u32 version (1), u32 V, u32 bigram entries, u32 trigram contexts,
          u32 trigram entries, f32 step, u32 vocab blob bytes
  vocab:  u32 offsets[V + 1], then the words' UTF-8 bytes, sorted bytewise (id = position;
          "<s>" and "<unk>" are words too), padded to 4 bytes
  unigrams: u8 q[V], padded to 4 bytes
  bigrams:  u32 start[V + 1] (by first word), u32 word[nb], u8 q[nb], padded
  trigrams: u64 context[nc] (u << 32 | v, sorted), u32 start[nc + 1], u32 word[nt], u8 q[nt], padded
"""

import argparse
import hashlib
import json
import multiprocessing as mp
import re
import struct
import time
import subprocess
import zlib
from pathlib import Path

import numpy as np

from .paths import DATA_DIR, DATASET_DIR, TRAINING_DIR

SHARD_LIST = TRAINING_DIR / "c4-shards.txt"
C4_URL = "https://huggingface.co/datasets/allenai/c4/resolve/{commit}/en/c4-train.{shard}-of-01024.json.gz"
WORD_LIST = TRAINING_DIR.parent / "ThirdParty" / "Dictionary" / "en-US.tsv"
NGRAM_DIR = DATA_DIR / "ngrams"
COUNTS_DIR = NGRAM_DIR / "counts"

START, UNK = "<s>", "<unk>"
BITS = 20  # word id bits in packed keys (V < 2^20)
WINDOW = 8  # contamination check: shared 8-word sequences
STEP = 0.1  # nats per quantisation step
BACKOFF = float(np.log(0.4))
CHUNK_TOKENS = 8_000_000

SENTENCE = re.compile(r"(?<=[.!?])[\"')\]]*\s+|\n+")
TOKEN = re.compile(r"[^\W_]+(?:'[^\W_]+)*")


def shards() -> tuple[str, list[tuple[str, str]]]:
    lines = SHARD_LIST.read_text().splitlines()
    commit = re.search(r"commit ([0-9a-f]{40})", lines[0]).group(1)
    return commit, [tuple(line.split()[:2]) for line in lines[1:] if line.strip()]


def vocabulary() -> list[str]:
    words = {line.split("\t", 1)[0].replace("’", "'").lower() for line in WORD_LIST.read_text().splitlines() if line}
    words = {w for w in words if TOKEN.fullmatch(w)}
    return sorted(words | {START, UNK}, key=lambda w: w.encode())


def tokens(text: str) -> list[list[str]]:
    text = text.replace("’", "'").replace("‘", "'")
    return [found for s in SENTENCE.split(text) if (found := TOKEN.findall(s.lower()))]


def window_hashes(ids: np.ndarray, start: int, unk: int) -> np.ndarray:
    """Hashes of every WINDOW-word run without <s> or <unk> (uint64, wrapping arithmetic)."""
    n = len(ids) - WINDOW + 1
    if n <= 0:
        return np.zeros(0, dtype=np.uint64)
    h = np.zeros(n, dtype=np.uint64)
    bad = np.zeros(n, dtype=bool)
    mult = np.uint64(1_000_003)
    with np.errstate(over="ignore"):
        for k in range(WINDOW):
            part = ids[k : k + n]
            h = h * mult + part.astype(np.uint64)
            bad |= (part == start) | (part == unk)
    return h[~bad]


def eval_hashes(index: dict[str, int]) -> np.ndarray:
    sentences = set()
    for path in [DATASET_DIR / "test.jsonl", DATASET_DIR / "dev.jsonl", DATASET_DIR / "swipe-5" / "swipe5.jsonl"]:
        if path.exists():
            with path.open() as f:
                for line in f:
                    if s := json.loads(line).get("sentence"):
                        sentences.add(s)
    start, unk = index[START], index[UNK]
    out = [window_hashes(np.array([index.get(w, unk) for w in sent], dtype=np.int64), start, unk)
           for s in sentences for sent in tokens(s)]
    return np.unique(np.concatenate(out))


def pack(*cols: np.ndarray) -> np.ndarray:
    key = np.zeros(len(cols[0]), dtype=np.int64)
    for c in cols:
        key = (key << BITS) | c.astype(np.int64)
    return key


def unique_counts(keys: np.ndarray, weights: np.ndarray | None = None) -> tuple[np.ndarray, np.ndarray]:
    order = np.argsort(keys, kind="stable")
    keys = keys[order]
    w = np.ones(len(keys), dtype=np.int64) if weights is None else weights[order]
    if len(keys) == 0:
        return keys, w
    edge = np.flatnonzero(np.r_[True, keys[1:] != keys[:-1]])
    return keys[edge], np.add.reduceat(w, edge)


class Counter:
    def __init__(self, vocab_size: int, start: int):
        self.uni = np.zeros(vocab_size, dtype=np.int64)
        self.start = start
        self.bi: list[tuple] = []
        self.tri: list[tuple] = []

    def add(self, ids: np.ndarray):
        self.uni += np.bincount(ids, minlength=len(self.uni))
        a, b, c = ids[:-2], ids[1:-1], ids[2:]
        ok2 = ids[1:] != self.start
        self.bi.append(unique_counts(pack(ids[:-1][ok2], ids[1:][ok2])))
        ok3 = (b != self.start) & (c != self.start)
        self.tri.append(unique_counts(pack(a[ok3], b[ok3], c[ok3])))
        if len(self.tri) >= 4:  # bound memory: fold the chunks so far into one
            self.bi = [self.merge(self.bi, 1)]
            self.tri = [self.merge(self.tri, 1)]

    @staticmethod
    def merge(parts, minimum: int):
        keys = np.concatenate([p[0] for p in parts]) if parts else np.zeros(0, np.int64)
        counts = np.concatenate([p[1] for p in parts]) if parts else np.zeros(0, np.int64)
        keys, counts = unique_counts(keys, counts)
        keep = counts >= minimum
        return keys[keep], counts[keep]


def count_shard(args) -> str:
    shard, sha, commit = args
    out = COUNTS_DIR / f"{shard}.npz"
    if out.exists():
        return f"{shard}: cached"
    started = time.time()
    vocab = vocabulary()
    index = {w: i for i, w in enumerate(vocab)}
    start, unk = index[START], index[UNK]
    contaminated = eval_hashes(index)
    counter = Counter(len(vocab), start)
    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    pending, buffer, docs_seen, docs_dropped = b"", [], 0, 0
    buffered = 0

    def flush():
        nonlocal buffer, buffered
        if buffer:
            counter.add(np.concatenate(buffer))
        buffer, buffered = [], 0

    def handle(line: bytes):
        nonlocal docs_seen, docs_dropped, buffered
        docs_seen += 1
        ids = []
        for sent in tokens(json.loads(line)["text"]):
            ids.append(start)
            ids.extend(index.get(w, unk) for w in sent)
        if not ids:
            return
        arr = np.array(ids, dtype=np.int64)
        hashes = window_hashes(arr, start, unk)
        hit = contaminated[np.minimum(np.searchsorted(contaminated, hashes), len(contaminated) - 1)] == hashes
        if hit.any():
            docs_dropped += 1
            return
        buffer.append(arr)
        buffered += len(arr)
        if buffered >= CHUNK_TOKENS:
            flush()

    url = C4_URL.format(commit=commit, shard=shard)
    # curl (with retries) streams the shard; the SHA-256 is checked at the end.
    with subprocess.Popen(["curl", "-sSfL", "--retry", "5", url], stdout=subprocess.PIPE) as curl:
        response = curl.stdout
        while chunk := response.read(1 << 20):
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
    flush()
    if digest.hexdigest() != sha:
        raise SystemExit(f"{shard}: SHA-256 mismatch ({digest.hexdigest()} != {sha})")
    # Per-shard pruning (singletons dropped) keeps the cache small; `build` prunes again.
    bi_keys, bi_counts = Counter.merge(counter.bi, 2)
    tri_keys, tri_counts = Counter.merge(counter.tri, 2)
    COUNTS_DIR.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".tmp.npz")
    np.savez(tmp, uni=counter.uni, bi_keys=bi_keys, bi_counts=bi_counts, tri_keys=tri_keys, tri_counts=tri_counts,
             meta=np.array([docs_seen, docs_dropped, int(counter.uni.sum())]))
    tmp.rename(out)
    return (f"{shard}: {counter.uni.sum():,} tokens, {docs_seen:,} docs ({docs_dropped} dropped as overlapping the "
            f"evaluation sentences), {len(bi_keys):,} pairs, {len(tri_keys):,} triples, {time.time() - started:.0f} s")


def count(n: int, workers: int):
    commit, pinned = shards()
    jobs = [(shard, sha, commit) for shard, sha in pinned[:n]]
    with mp.Pool(workers) as pool:
        for message in pool.imap_unordered(count_shard, jobs):
            print(message, flush=True)


def quantise(logp: np.ndarray) -> np.ndarray:
    return np.clip(np.round(-logp / STEP), 0, 255).astype(np.uint8)


def pad(b: bytes) -> bytes:
    return b + b"\0" * (-len(b) % 4)


def build(n: int, min_bigram: int, min_trigram: int, out: Path | None):
    vocab = vocabulary()
    _, pinned = shards()
    parts = [np.load(COUNTS_DIR / f"{shard}.npz") for shard, _ in pinned[:n]]
    missing = [shard for shard, _ in pinned[:n] if not (COUNTS_DIR / f"{shard}.npz").exists()]
    if missing:
        raise SystemExit(f"not counted yet: {missing}")
    uni = sum(p["uni"] for p in parts)
    bi_keys, bi_counts = Counter.merge([(p["bi_keys"], p["bi_counts"]) for p in parts], min_bigram)
    tri_keys, tri_counts = Counter.merge([(p["tri_keys"], p["tri_counts"]) for p in parts], min_trigram)
    docs = sum(int(p["meta"][0]) for p in parts)
    dropped = sum(int(p["meta"][1]) for p in parts)
    mask = (1 << BITS) - 1
    V = len(vocab)
    start, unk = vocab.index(START), vocab.index(UNK)

    # Unigrams: <s> is never predicted; <unk> keeps its count (an unknown word's score).
    total = uni.sum() - uni[start]
    uni_logp = np.log(np.maximum(uni, 1) / total)
    uni_q = quantise(uni_logp)

    # Bigrams: c(vw) / c(v); the context count is v's unigram count.
    b_u, b_w = bi_keys >> BITS, bi_keys & mask
    bi_q = quantise(np.log(bi_counts / np.maximum(uni[b_u], 1)))
    bi_start = np.searchsorted(b_u, np.arange(V + 1)).astype(np.uint32)

    # Trigrams: c(uvw) / c(uv); context counts are the (unpruned per shard ≥ 2) pair counts.
    t_ctx, t_w = tri_keys >> BITS, tri_keys & mask
    all_bi_keys, all_bi_counts = Counter.merge([(p["bi_keys"], p["bi_counts"]) for p in parts], 1)
    pos = np.searchsorted(all_bi_keys, t_ctx)
    pos = np.minimum(pos, len(all_bi_keys) - 1)
    ctx_counts = np.where(all_bi_keys[pos] == t_ctx, all_bi_counts[pos], 0)
    ok = ctx_counts > 0
    t_ctx, t_w, tri_counts, ctx_counts = t_ctx[ok], t_w[ok], tri_counts[ok], ctx_counts[ok]
    tri_q = quantise(np.log(np.minimum(tri_counts / ctx_counts, 1.0)))
    contexts, first = np.unique(t_ctx, return_index=True)
    tri_start = np.r_[first, len(t_ctx)].astype(np.uint32)
    ctx64 = ((contexts >> BITS) << 32) | (contexts & mask)

    blob = b"".join(w.encode() for w in vocab)
    offsets = np.r_[0, np.cumsum([len(w.encode()) for w in vocab])].astype("<u4")
    header = b"CNG1" + struct.pack("<IIIIIfI", 1, V, len(bi_keys), len(contexts), len(t_w), STEP, len(blob))
    body = [
        pad(header), offsets.tobytes(), pad(blob), pad(uni_q.tobytes()),
        bi_start.astype("<u4").tobytes(), b_w.astype("<u4").tobytes(), pad(bi_q.tobytes()),
        ctx64.astype("<u8").tobytes(), tri_start.astype("<u4").tobytes(), t_w.astype("<u4").tobytes(),
        pad(tri_q.tobytes()),
    ]
    out = out or NGRAM_DIR / f"c4-{n}shards-b{min_bigram}-t{min_trigram}.ngram"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(b"".join(body))
    print(f"{out.relative_to(TRAINING_DIR)}: {out.stat().st_size / 1e6:.1f} MB; {V:,} words, {total:,} tokens from "
          f"{docs:,} documents ({dropped:,} dropped as overlapping the evaluation sentences); {len(bi_keys):,} pairs "
          f"(≥ {min_bigram}), {len(t_w):,} triples (≥ {min_trigram}) in {len(contexts):,} contexts; "
          f"unknown words {uni[unk] / total:.2%} of tokens")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("count", help="stream C4 shards and cache their counts")
    p.add_argument("--shards", type=int, default=4)
    p.add_argument("--workers", type=int, default=4)
    p = sub.add_parser("build", help="merge cached counts into an .ngram file")
    p.add_argument("--shards", type=int, default=4)
    p.add_argument("--min-bigram", type=int, default=2)
    p.add_argument("--min-trigram", type=int, default=3)
    p.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "count":
        count(args.shards, args.workers)
    else:
        build(args.shards, args.min_bigram, args.min_trigram, args.out)


if __name__ == "__main__":
    main()
