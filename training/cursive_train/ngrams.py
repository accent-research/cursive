"""N-gram context model from C4 web text (phase 6, step c of `docs/training-plan.md`).

    uv run python -m cursive_train.ngrams count --shards 4 [--workers 4]   # download, count, cache
    uv run python -m cursive_train.ngrams build --shards 4 [--min-bigram 2 --min-trigram 3]

`count` downloads pinned C4 shards (`c4-shards.txt`: commit and SHA-256 per shard; ODC-By 1.0),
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
import os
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
# Per-shard counts are ~225 MB each: keep them out of a synced folder with CURSIVE_NGRAM_COUNTS.
COUNTS_DIR = Path(os.environ.get("CURSIVE_NGRAM_COUNTS", NGRAM_DIR / "counts")).expanduser()

START, UNK = "<s>", "<unk>"
BITS = 20  # word id bits in packed keys (V < 2^20)
ID_BITS = 18  # word id bits in the compact format's 3-byte entries (V < 2^18)
ID_MASK = (1 << ID_BITS) - 1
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


def vocabulary_digest(vocab: list[str]) -> str:
    """Fingerprint of the word list the counts are keyed to (ids are positions in it)."""
    return hashlib.sha256("\n".join(vocab).encode()).hexdigest()[:16]


def check_counts(z, shard: str, vocab: list[str]) -> None:
    """Cached counts are keyed by word ids from the word list they were counted with: refuse
    them once the dictionary has changed (they'd silently count the wrong words)."""
    stored = str(z["vocab"]) if "vocab" in z.files else "none"
    if stored != vocabulary_digest(vocab):
        raise SystemExit(f"{COUNTS_DIR / shard}.npz was counted with another word list ({stored}): the dictionary "
                         "changed, so count again into an empty CURSIVE_NGRAM_COUNTS folder")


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
        # All three, always: the counts depend on which sentences are left out.
        if not path.exists():
            raise SystemExit(f"{path} missing: run training/fetch-training-data.sh --eval")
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
    vocab = vocabulary()
    if out.exists():
        with np.load(out) as z:
            stored = str(z["vocab"]) if "vocab" in z.files else "none"
        if stored == vocabulary_digest(vocab):
            return f"{shard}: cached"
        # Counted with an older dictionary (its word ids no longer match): count it again.
        print(f"{shard}: counted with another word list ({stored}), counting again", flush=True)
    started = time.time()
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
    # The shard (~300 MB) is downloaded whole, then counted and deleted. Streaming it straight
    # into the counter failed on GitHub's smaller macOS runners: counting was slower than the
    # download, and the server cut the stalled streams (curl 92), 2026-12-05.
    part = COUNTS_DIR / f"{shard}.json.gz.part"
    COUNTS_DIR.mkdir(parents=True, exist_ok=True)
    part.unlink(missing_ok=True)  # a leftover from a stopped run; resuming applies only within this loop
    for attempt in range(5):
        curl = subprocess.run(["curl", "-sSfL", "--retry", "5", "--retry-all-errors", "-C", "-", "-o", part, url])
        if curl.returncode == 0:
            break
        time.sleep(10 * (attempt + 1))
    else:
        part.unlink(missing_ok=True)
        raise SystemExit(f"{shard}: download failed (curl exit {curl.returncode})")
    with open(part, "rb") as response:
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
    part.unlink()
    if not inflate.eof:
        raise SystemExit(f"{shard}: download ended early")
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
             meta=np.array([docs_seen, docs_dropped, int(counter.uni.sum())]), vocab=vocabulary_digest(vocab))
    tmp.rename(out)
    return (f"{shard}: {counter.uni.sum():,} tokens, {docs_seen:,} docs ({docs_dropped} dropped as overlapping the "
            f"evaluation sentences), {len(bi_keys):,} pairs, {len(tri_keys):,} triples, {time.time() - started:.0f} s")


TATOEBA = DATA_DIR / "tatoeba" / "eng_sentences.tsv.bz2"
# Tatoeba's weekly export (CC BY 2.0 FR; downloads.tatoeba.org/exports/per_language/eng/), as
# fetched for the 2026-11-12 experiment. The export changes weekly: a newer one needs a new pin.
TATOEBA_SHA = "1a2d75ac07aa5d035bff4e2bf053139dfd3b1f1645f6fd3d76fc852cc9ef6020"


def count_tatoeba():
    """Counts Tatoeba's English sentences (short everyday sentences, CC BY 2.0 FR) like a C4
    shard, as the extra source `tatoeba` for `build --extra tatoeba=WEIGHT`."""
    import bz2

    data = TATOEBA.read_bytes()
    if hashlib.sha256(data).hexdigest() != TATOEBA_SHA:
        raise SystemExit(f"{TATOEBA}: SHA-256 mismatch (a newer export? update TATOEBA_SHA)")
    vocab = vocabulary()
    index = {w: i for i, w in enumerate(vocab)}
    start, unk = index[START], index[UNK]
    contaminated = eval_hashes(index)
    counter = Counter(len(vocab), start)
    ids, dropped, sentences = [], 0, 0
    for line in bz2.decompress(data).decode().splitlines():
        fields = line.split("\t")
        if len(fields) < 3:
            continue
        sentences += 1
        sent = []
        for words in tokens(fields[2]):
            sent.append(start)
            sent.extend(index.get(w, unk) for w in words)
        arr = np.array(sent, dtype=np.int64)
        hashes = window_hashes(arr, start, unk)
        if len(hashes) and (contaminated[np.minimum(np.searchsorted(contaminated, hashes), len(contaminated) - 1)] == hashes).any():
            dropped += 1
            continue
        ids.append(arr)
    counter.add(np.concatenate(ids))
    bi_keys, bi_counts = Counter.merge(counter.bi, 1)
    tri_keys, tri_counts = Counter.merge(counter.tri, 1)
    COUNTS_DIR.mkdir(parents=True, exist_ok=True)
    np.savez(COUNTS_DIR / "tatoeba.npz", uni=counter.uni, bi_keys=bi_keys, bi_counts=bi_counts, tri_keys=tri_keys,
             tri_counts=tri_counts, meta=np.array([sentences, dropped, int(counter.uni.sum())]),
             vocab=vocabulary_digest(vocab))
    print(f"tatoeba: {sentences:,} sentences ({dropped} dropped as overlapping the evaluation sentences), "
          f"{counter.uni.sum():,} tokens, {len(bi_keys):,} pairs, {len(tri_keys):,} triples")


def count_shard_or_raise(args) -> str:
    # A worker that raises SystemExit dies without reporting back, and the pool then waits
    # forever (a CI run sat for two hours, 2026-12-05): turn it into an error the pool passes on.
    try:
        return count_shard(args)
    except SystemExit as e:
        raise RuntimeError(str(e)) from None


def count(n: int, workers: int):
    commit, pinned = shards()
    jobs = [(shard, sha, commit) for shard, sha in pinned[:n]]
    with mp.Pool(workers) as pool:
        for message in pool.imap_unordered(count_shard_or_raise, jobs):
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


def lloyd_codebook(values: np.ndarray, levels: int, iterations: int = 20) -> np.ndarray:
    """1-D k-means (Lloyd) codebook for the scores, started from quantiles."""
    sample = values if len(values) <= 2_000_000 else np.random.default_rng(0).choice(values, 2_000_000, replace=False)
    centres = np.quantile(sample, (np.arange(levels) + 0.5) / levels)
    for _ in range(iterations):
        edges = (centres[1:] + centres[:-1]) / 2
        code = np.searchsorted(edges, sample)
        sums = np.bincount(code, weights=sample, minlength=levels)
        counts = np.bincount(code, minlength=levels)
        centres = np.where(counts > 0, sums / np.maximum(counts, 1), centres)
        centres = np.sort(centres)
    return centres.astype(np.float32)


def encode(values: np.ndarray, codebook: np.ndarray) -> np.ndarray:
    edges = (codebook[1:] + codebook[:-1]) / 2
    return np.searchsorted(edges, values).astype(np.uint32)


def entries3(words: np.ndarray, codes: np.ndarray) -> bytes:
    """3-byte little-endian entries: word id in the low 18 bits, score code in the high 6."""
    packed = (words.astype(np.uint32) & ID_MASK) | (codes.astype(np.uint32) << ID_BITS)
    return packed.astype("<u4").view(np.uint8).reshape(-1, 4)[:, :3].tobytes()


def lexicon_vocabulary(path: Path) -> tuple[dict[str, int], int, int]:
    """Word ids shared with the app's dictionary (`CursiveKeyboardKit/Lexicon/LexiconFormat.swift`):
    a word's id is the global index of the first entry, in file order, whose spelling lowercased
    is the word (entries of one node are most frequent first, so "hill" and "Hill" share one id).
    Returns (word → id, entry count, pool size); `<s>` and `<unk>` take ids entryCount and +1."""
    data = path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    assert magic == 0x584C5643 and version in (1, 2), f"{path}: not a CVLX v1/v2 lexicon"
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        word = data[pool_at + offset : pool_at + offset + length].decode().replace("’", "'").lower()
        ids.setdefault(word, index)
    return ids, entries, pool


def prepare_shard(shard: str, remap: np.ndarray | None, tag: str, weight: float = 1.0) -> Path:
    folder = COUNTS_DIR / tag / (shard if weight == 1.0 else f"{shard}-x{weight:g}")
    if (folder / "done").exists():
        return folder
    folder.mkdir(parents=True, exist_ok=True)
    with np.load(COUNTS_DIR / f"{shard}.npz") as z:
        check_counts(z, shard, vocabulary())
        uni, parts = z["uni"], {"bi": (z["bi_keys"], z["bi_counts"]), "tri": (z["tri_keys"], z["tri_counts"])}
    if weight != 1.0:  # an extra source counted as if it were `weight` times as large
        uni = np.round(uni * weight).astype(np.int64)
        parts = {k: (keys, np.round(counts * weight).astype(np.int64)) for k, (keys, counts) in parts.items()}
    if remap is not None:
        new_uni = np.zeros(int(remap.max()) + 1, dtype=np.int64)
        np.add.at(new_uni, remap, uni)
        uni = new_uni
        mask = (1 << BITS) - 1
        for name, order in (("bi", 2), ("tri", 3)):
            keys, counts = parts[name]
            cols = [(keys >> (BITS * (order - 1 - k))) & mask for k in range(order)]
            parts[name] = unique_counts(pack(*(remap[c] for c in cols)), counts)
    np.save(folder / "uni.npy", uni)
    for name, (keys, counts) in parts.items():
        np.save(folder / f"{name}_keys.npy", keys)
        np.save(folder / f"{name}_counts.npy", counts)
    (folder / "done").touch()
    return folder


def merge_files(parts: list[tuple[Path, Path]], minimum: int, partitions: int = 32) -> tuple[np.ndarray, np.ndarray]:
    """Sums counts of the same key across shards (each sorted by key, memory-mapped), keeping keys
    with a total of at least `minimum`, one key range at a time to bound memory."""
    loaded = [(np.load(k, mmap_mode="r"), np.load(c, mmap_mode="r")) for k, c in parts]
    sample = np.asarray(loaded[0][0])
    bounds = np.unique(np.quantile(sample, np.linspace(0, 1, partitions + 1)[1:-1]).astype(np.int64)) if len(sample) else []
    edges = [None, *bounds, None]
    out_keys, out_counts = [], []
    for lo, hi in zip(edges[:-1], edges[1:]):
        keys, counts = [], []
        for k, c in loaded:
            a = 0 if lo is None else np.searchsorted(k, lo)
            b = len(k) if hi is None else np.searchsorted(k, hi)
            keys.append(np.asarray(k[a:b]))
            counts.append(np.asarray(c[a:b]))
        merged_keys, merged_counts = unique_counts(np.concatenate(keys), np.concatenate(counts))
        keep = merged_counts >= minimum
        out_keys.append(merged_keys[keep])
        out_counts.append(merged_counts[keep])
    return np.concatenate(out_keys), np.concatenate(out_counts)


def build_compact(n: int, min_bigram: int, min_trigram: int, prune: float, bits: int, out: Path | None,
                  lexicon: Path | None = None, extra: dict[str, float] | None = None):
    """Format CNG2: 3-byte entries, codebook scores, pruning by count × |score − back-off score|.

    Layout (little-endian, sections padded to 4 bytes):
      header: b"CNG2", u32 version (2), V, bigram entries, trigram contexts, trigram entries,
              u32 codebook levels, f32 unigram step, u32 vocab blob bytes
      vocab offsets u32[V + 1], blob; unigram u8 q[V] (−q × step nats)
      f32 bigram codebook[L], f32 trigram codebook[L] (log scores, stupid backoff weights not included)
      bigrams: u32 start[V + 1] by first word, 3-byte entries (word, code)
      trigram contexts: u32 start[V + 1] by first word, 3-byte entries (second word, code unused),
                        u32 entry start[nc + 1]; trigrams: 3-byte entries (word, code)
    """
    vocab = vocabulary()
    _, pinned = shards()
    V = len(vocab)
    start, unk = vocab.index(START), vocab.index(UNK)
    mask = (1 << BITS) - 1
    remap = None
    tag = "plain"
    if lexicon:
        # Re-key the counts from the word-list vocabulary to the dictionary's entry ids.
        ids, lex_entries, lex_pool = lexicon_vocabulary(lexicon)
        remap = np.array([ids.get(w, lex_entries + 1) for w in vocab], dtype=np.int64)
        remap[start], remap[unk] = lex_entries, lex_entries + 1
        V, start, unk = lex_entries + 2, lex_entries, lex_entries + 1
        tag = f"lex-{lex_entries}-{lex_pool}"
    # Per shard, once: (re-keyed) sorted counts as .npy files, memory-mapped by the merges below.
    folders = [prepare_shard(shard, remap, tag) for shard, _ in pinned[:n]]
    folders += [prepare_shard(name, remap, tag, weight) for name, weight in (extra or {}).items()]
    uni = sum(np.load(f / "uni.npy") for f in folders)
    if lexicon:
        print(f"shared vocabulary: {lexicon.name}, {lex_entries:,} entries, {len(ids):,} lowercase words; "
              f"unknown {uni[unk] / (uni.sum() - uni[start]):.2%} of tokens")
    bi_parts = [(f / "bi_keys.npy", f / "bi_counts.npy") for f in folders]
    tri_parts = [(f / "tri_keys.npy", f / "tri_counts.npy") for f in folders]
    total = uni.sum() - uni[start]
    uni_logp = np.log(np.maximum(uni, 1) / total)

    all_bi_keys, all_bi_counts = merge_files(bi_parts, 1)
    keep = all_bi_counts >= min_bigram
    b_keys, b_counts = all_bi_keys[keep], all_bi_counts[keep]
    b_u, b_w = b_keys >> BITS, b_keys & mask
    b_score = np.log(b_counts / np.maximum(uni[b_u], 1))
    b_backoff = BACKOFF + uni_logp[b_w]
    keep = b_counts * np.abs(b_score - b_backoff) >= prune
    b_keys, b_u, b_w, b_score = b_keys[keep], b_u[keep], b_w[keep], b_score[keep]

    t_keys, t_counts = merge_files(tri_parts, min_trigram)
    t_ctx, t_w = t_keys >> BITS, t_keys & mask
    pos = np.minimum(np.searchsorted(all_bi_keys, t_ctx), len(all_bi_keys) - 1)
    ctx_counts = np.where(all_bi_keys[pos] == t_ctx, all_bi_counts[pos], 0)
    ok = ctx_counts > 0
    t_ctx, t_w, t_counts, ctx_counts = t_ctx[ok], t_w[ok], t_counts[ok], ctx_counts[ok]
    t_score = np.log(np.minimum(t_counts / ctx_counts, 1.0))
    # What the model would say without the triple: the kept pair's score, else the unigram's.
    vw = ((t_ctx & mask) << BITS) | t_w
    pos = np.minimum(np.searchsorted(b_keys, vw), max(len(b_keys) - 1, 0))
    has_pair = b_keys[pos] == vw
    fallback = np.where(has_pair, BACKOFF + b_score[pos], 2 * BACKOFF + uni_logp[t_w])
    keep = t_counts * np.abs(t_score - fallback) >= prune
    t_ctx, t_w, t_score = t_ctx[keep], t_w[keep], t_score[keep]

    levels = 1 << bits
    b_book, t_book = lloyd_codebook(b_score, levels), lloyd_codebook(t_score, levels)
    contexts, first = np.unique(t_ctx, return_index=True)
    c_u, c_v = contexts >> BITS, contexts & mask

    uni_q = quantise(uni_logp)
    unigram_norm = float(np.log(np.exp(-uni_q[:-2].astype(np.float64) * float(STEP)).sum()))

    if lexicon:
        # CNG3: no word list; ids are the dictionary's entries (checked by entry count and pool size).
        # Version 4 packs the unigram normalizer in the header so the app needn't recompute it.
        header = b"CNG3" + struct.pack("<IIIIIIfIIf", 4, V, len(b_w), len(contexts), len(t_w), levels, STEP,
                                       lex_entries, lex_pool, unigram_norm)
        vocab_part = [pad(header)]
    else:
        blob = b"".join(w.encode() for w in vocab)
        offsets = np.r_[0, np.cumsum([len(w.encode()) for w in vocab])].astype("<u4")
        header = b"CNG2" + struct.pack("<IIIIIIfI", 2, V, len(b_w), len(contexts), len(t_w), levels, STEP, len(blob))
        vocab_part = [pad(header), offsets.tobytes(), pad(blob)]
    body = vocab_part + [
        pad(uni_q.tobytes()),
        b_book.astype("<f4").tobytes(), t_book.astype("<f4").tobytes(),
        np.searchsorted(b_u, np.arange(V + 1)).astype("<u4").tobytes(), pad(entries3(b_w, encode(b_score, b_book))),
        np.searchsorted(c_u, np.arange(V + 1)).astype("<u4").tobytes(), pad(entries3(c_v, np.zeros(len(c_v)))),
        np.r_[first, len(t_ctx)].astype("<u4").tobytes(), pad(entries3(t_w, encode(t_score, t_book))),
    ]
    extras = "".join(f"-{k}{v:g}" for k, v in (extra or {}).items())
    out = out or NGRAM_DIR / f"c4-{n}shards{extras}-b{min_bigram}-t{min_trigram}-p{prune:g}-q{bits}{'-lex' if lexicon else ''}.ngram"
    out.write_bytes(b"".join(body))
    raw = out.stat().st_size
    deflated = len(zlib.compress(out.read_bytes(), 9))
    print(f"{out.name}: {raw / 1e6:.1f} MB, deflate {deflated / 1e6:.1f} MB; {len(b_w):,} pairs, {len(t_w):,} triples "
          f"in {len(contexts):,} contexts ({levels}-level codebooks)")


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
    p.add_argument("--compact", action="store_true", help="format CNG2 (3-byte entries, codebook scores, pruning)")
    p.add_argument("--prune", type=float, default=0.0, help="drop n-grams with count × |score − back-off| below this")
    p.add_argument("--bits", type=int, default=6, help="codebook bits (≤ 6) for CNG2")
    p.add_argument("--lexicon", type=Path, help="share word ids with this app dictionary (format CNG3)")
    p.add_argument("--extra", action="append", default=[], help="NAME=WEIGHT: add counted source NAME (e.g. tatoeba) × WEIGHT")
    sub.add_parser("count-tatoeba", help="count Tatoeba's English sentences (data/tatoeba/)")
    pv5c = sub.add_parser("count-v5", help="stream C4 shards and cache bucketed 4-gram counts for CNG3 v5")
    pv5c.add_argument("--shards", type=int, default=16)
    pv5c.add_argument("--workers", type=int, default=4)
    pv5c.add_argument("--lexicon", type=Path, required=True)
    pv5b = sub.add_parser("build-v5", help="build CNG3 v5 6-bit Modified Kneser-Ney 4-gram table")
    pv5b.add_argument("--shards", type=int, default=16)
    pv5b.add_argument("--lexicon", type=Path, required=True)
    pv5b.add_argument("--out", type=Path, required=True)
    pv5b.add_argument("--min-bigram", type=int, default=3)
    pv5b.add_argument("--min-trigram", type=int, default=4)
    pv5b.add_argument("--min-fourgram", type=int, default=6)
    pv5b.add_argument("--prune-bi", type=float, default=215.0)
    pv5b.add_argument("--prune-tri", type=float, default=265.0)
    pv5b.add_argument("--prune-quad", type=float, default=365.0)
    pv5b.add_argument("--kn-eta", type=float, default=0.75)
    pv5b.add_argument("--max-log-backoff", type=float, default=0.0)
    pv5b.add_argument("--bits", type=int, default=6)
    pv5b.add_argument("--backoff-bits", type=int, default=6)
    args = parser.parse_args()
    if args.command == "count-tatoeba":
        count_tatoeba()
    elif args.command == "count-v5":
        from .ngrams_v5 import count_v5

        count_v5(args.shards, args.workers, args.lexicon)
    elif args.command == "build-v5":
        from .ngrams_v5 import build_v5

        build_v5(
            args.shards,
            args.lexicon,
            args.out,
            min_bigram=args.min_bigram,
            min_trigram=args.min_trigram,
            min_fourgram=args.min_fourgram,
            prune_bi=args.prune_bi,
            prune_tri=args.prune_tri,
            prune_quad=args.prune_quad,
            kn_eta=args.kn_eta,
            max_log_bo=args.max_log_backoff,
            bits=args.bits,
            backoff_bits=args.backoff_bits,
        )
    elif args.command == "count":
        count(args.shards, args.workers)
    elif args.compact:
        assert len(vocabulary()) < (1 << ID_BITS) and args.bits <= 6
        extra = {k: float(v) for k, v in (e.split("=") for e in args.extra)}
        build_compact(args.shards, args.min_bigram, args.min_trigram, args.prune, args.bits, args.out, args.lexicon, extra)
    else:
        build(args.shards, args.min_bigram, args.min_trigram, args.out)


if __name__ == "__main__":
    main()
