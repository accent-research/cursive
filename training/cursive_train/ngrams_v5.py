"""Bucket-partitioned CNG3 v5 Modified Kneser-Ney 4-gram builder for bundled en-US.ngram.

Streams pinned C4 English shards (`training/c4-shards.txt`, ODC-By 1.0) with SHA-256 verification
and the 8-word evaluation contamination filter (`cursive_train.ngrams`), keys tokens directly to
`en-US.lexicon` entry IDs (`V < 2^18`), partitions 2/3/4-grams into 175 `uint64` buckets (`u >> 10`)
so every 4-gram key fits in 64 bits (`10 + 18 + 18 + 18 = 64`), merges all shards in bounded memory
(`< 1 GB` RSS) into a compact CSR `.npz` cache, and writes a deterministic `CNG3` v5 6-bit Modified
Kneser-Ney 4-gram table compatible with `NGramModel+V5.swift`.

Enforces the exact interpolated-MKN backoff invariant `gamma(ctx) <= alpha(ctx) <= exp(max_log_bo)`
so 6-bit Lloyd codebook rounding never collapses high-fanout contexts (`<s>`) to `1e-4` (`-9.21` nats)
or inflates negative-lift contexts above `1.0`.
"""

from __future__ import annotations

from bisect import bisect_right
import hashlib
import json
import math
import multiprocessing as mp
from pathlib import Path
import struct
import subprocess
import time
import zlib

import numpy as np

from . import ngrams as ng_base

ID_BITS = 18
ID_MASK = (1 << ID_BITS) - 1
ID_BITS_2 = 36
MASK2 = (1 << ID_BITS_2) - 1
BUCKET_SHIFT = 10
BUCKET_MASK = (1 << BUCKET_SHIFT) - 1
STEP = 0.1
KN_STEP = 0.08


def pad4(data: bytes) -> bytes:
    rem = len(data) % 4
    return data if rem == 0 else data + b"\x00" * (4 - rem)


def unique_counts_u64(keys: np.ndarray, weights: np.ndarray | None = None) -> tuple[np.ndarray, np.ndarray]:
    if len(keys) == 0:
        return np.zeros(0, dtype=np.uint64), np.zeros(0, dtype=np.int64)
    order = np.argsort(keys, kind="stable")
    keys = keys[order]
    w = np.ones(len(keys), dtype=np.int64) if weights is None else weights[order].astype(np.int64)
    edge = np.flatnonzero(np.r_[True, keys[1:] != keys[:-1]])
    return keys[edge], np.add.reduceat(w, edge)


def coc_from_counts(counts: np.ndarray) -> tuple[int, int, int, int]:
    if len(counts) == 0:
        return (0, 0, 0, 0)
    return (
        int((counts == 1).sum()),
        int((counts == 2).sum()),
        int((counts == 3).sum()),
        int((counts == 4).sum()),
    )


def mkn_discounts(coc: tuple[int, int, int, int]) -> tuple[float, float, float]:
    """Chen & Goodman (1998) Modified Kneser-Ney discounts `(D1, D2, D3+)`."""
    n1, n2, n3, n4 = coc
    if n1 == 0 or n2 == 0 or n3 == 0 or n4 == 0:
        return (0.75, 1.0, 1.25)
    y_val = n1 / (n1 + 2.0 * n2)
    d1 = 1.0 - 2.0 * y_val * (n2 / n1)
    d2 = 2.0 - 3.0 * y_val * (n3 / n2)
    d3 = 3.0 - 4.0 * y_val * (n4 / n3)
    return (
        min(max(d1, 0.05), 0.99),
        min(max(d2, 0.10), 1.99),
        min(max(d3, 0.15), 2.99),
    )


def _discount_for(count: int, discounts: tuple[float, float, float]) -> float:
    if count == 1:
        return discounts[0]
    if count == 2:
        return discounts[1]
    return discounts[2]


def lloyd_codebook(values: list[float], levels: int, iterations: int = 16) -> list[float]:
    if not values:
        return [0.0] * levels
    ordered = sorted(values)
    n_vals = len(ordered)
    if n_vals > 150_000:
        stride = n_vals / 100_000
        sample = [ordered[min(n_vals - 1, int(idx * stride))] for idx in range(100_000)]
    else:
        sample = ordered
    n_samp = len(sample)
    centres = [sample[min(n_samp - 1, int((idx + 0.5) * n_samp / levels))] for idx in range(levels)]
    for _ in range(iterations):
        sums = [0.0] * levels
        counts = [0] * levels
        edges = [(centres[idx] + centres[idx + 1]) * 0.5 for idx in range(levels - 1)]
        for val in sample:
            code = bisect_right(edges, val)
            sums[code] += val
            counts[code] += 1
        centres = sorted(sums[idx] / counts[idx] if counts[idx] else centres[idx] for idx in range(levels))
    return centres


def make_codebook_edges(codebook: list[float]) -> list[float]:
    return [(codebook[idx] + codebook[idx + 1]) * 0.5 for idx in range(len(codebook) - 1)]


def quantize_code(val: float, edges: list[float]) -> int:
    return bisect_right(edges, val)


def fast_pack_entries3(pairs: list[tuple[int, int]]) -> bytes:
    if not pairs:
        return b""
    arr = np.array(pairs, dtype=np.uint32)
    packed = (arr[:, 0] & ID_MASK) | (arr[:, 1] << ID_BITS)
    raw = packed.astype("<u4").view(np.uint8).reshape(-1, 4)[:, :3].tobytes()
    return pad4(raw)


def fast_build_starts(keys_first: list[int], vocab_size: int) -> bytes:
    if not keys_first:
        return np.zeros(vocab_size + 1, dtype="<u4").tobytes()
    arr = np.array(keys_first, dtype=np.int64)
    return np.searchsorted(arr, np.arange(vocab_size + 1, dtype=np.int64), side="left").astype("<u4").tobytes()


def v5_cache_dir(lexicon: Path) -> tuple[Path, dict[str, int], int, int]:
    lex_ids, lex_entries, lex_pool = ng_base.lexicon_vocabulary(lexicon)
    if lex_entries + 2 > (1 << ID_BITS):
        raise SystemExit(f"{lexicon}: vocab {lex_entries + 2} exceeds 18-bit CNG3 limit")
    folder = ng_base.COUNTS_DIR / f"v5-lex-{lex_entries}-{lex_pool}"
    return folder, lex_ids, lex_entries, lex_pool


def merged_csr_path(cache_folder: Path, n_shards: int, min_bi: int, min_tri: int, min_quad: int) -> Path:
    return cache_folder / f"merged_csr_b{min_bi}_t{min_tri}_q{min_quad}_{n_shards}shards.npz"


_WORKER_CTX: dict = {}


def _init_v5_worker(lexicon: Path) -> None:
    lex_ids, lex_entries, _ = ng_base.lexicon_vocabulary(lexicon)
    vocab = ng_base.vocabulary()
    contam_index = {w: i for i, w in enumerate(vocab)}
    contam_hashes = ng_base.eval_hashes(contam_index)
    _WORKER_CTX["lex_ids"] = lex_ids
    _WORKER_CTX["lex_entries"] = lex_entries
    _WORKER_CTX["contam_index"] = contam_index
    _WORKER_CTX["contam_hashes"] = contam_hashes


def _count_one_shard_v5(job: tuple[str, str, str, Path]) -> str:
    shard, sha, commit, cache_folder = job
    sdir = cache_folder / shard
    if (sdir / "DONE").is_file():
        return f"{shard}: cached"
    sdir.mkdir(parents=True, exist_ok=True)
    started = time.time()

    lex_ids = _WORKER_CTX["lex_ids"]
    lex_entries = _WORKER_CTX["lex_entries"]
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    n_buckets = (vocab_size + BUCKET_MASK) >> BUCKET_SHIFT

    contam_index = _WORKER_CTX["contam_index"]
    contam_hashes = _WORKER_CTX["contam_hashes"]
    c_start = contam_index[ng_base.START]
    c_unk = contam_index[ng_base.UNK]

    url = ng_base.C4_URL.format(commit=commit, shard=shard)
    part = sdir / f"{shard}.json.gz.part"
    part.unlink(missing_ok=True)
    for attempt in range(5):
        curl = subprocess.run(["curl", "-sSfL", "--retry", "5", "--retry-all-errors", "-C", "-", "-o", str(part), url])
        if curl.returncode == 0:
            break
        time.sleep(10 * (attempt + 1))
    else:
        part.unlink(missing_ok=True)
        raise RuntimeError(f"{shard}: download failed (curl exit {curl.returncode})")

    uni = np.zeros(vocab_size, dtype=np.int64)
    bi_parts: list[tuple[np.ndarray, np.ndarray]] = []
    tri_parts: list[tuple[np.ndarray, np.ndarray]] = []
    quad_buckets: list[list[tuple[np.ndarray, np.ndarray]]] = [[] for _ in range(n_buckets)]

    def flush_chunk(buf_lists: list[np.ndarray]) -> None:
        if not buf_lists:
            return
        ids = np.concatenate(buf_lists)
        nonlocal uni, bi_parts, tri_parts
        uni += np.bincount(ids, minlength=vocab_size)
        a2, b2 = ids[:-1], ids[1:]
        ok2 = (b2 != start_id) & (a2 != unk_id) & (b2 != unk_id)
        bi_parts.append(unique_counts_u64((a2[ok2].astype(np.uint64) << ID_BITS) | b2[ok2].astype(np.uint64)))
        if len(bi_parts) >= 4:
            bi_parts = [unique_counts_u64(
                np.concatenate([p[0] for p in bi_parts]), np.concatenate([p[1] for p in bi_parts])
            )]
        a3, b3, c3 = ids[:-2], ids[1:-1], ids[2:]
        ok3 = (b3 != start_id) & (c3 != start_id) & (a3 != unk_id) & (b3 != unk_id) & (c3 != unk_id)
        tri_parts.append(unique_counts_u64(
            (a3[ok3].astype(np.uint64) << ID_BITS_2)
            | (b3[ok3].astype(np.uint64) << ID_BITS)
            | c3[ok3].astype(np.uint64)
        ))
        if len(tri_parts) >= 4:
            tri_parts = [unique_counts_u64(
                np.concatenate([p[0] for p in tri_parts]), np.concatenate([p[1] for p in tri_parts])
            )]
        a4, b4, c4, d4 = ids[:-3], ids[1:-2], ids[2:-1], ids[3:]
        ok4 = (
            (b4 != start_id) & (c4 != start_id) & (d4 != start_id)
            & (a4 != unk_id) & (b4 != unk_id) & (c4 != unk_id) & (d4 != unk_id)
        )
        aa, bb, cc, dd = a4[ok4], b4[ok4], c4[ok4], d4[ok4]
        bkt = (aa >> BUCKET_SHIFT).astype(np.int32)
        q64 = (
            ((aa & BUCKET_MASK).astype(np.uint64) << 54)
            | (bb.astype(np.uint64) << ID_BITS_2)
            | (cc.astype(np.uint64) << ID_BITS)
            | dd.astype(np.uint64)
        )
        order = np.argsort(bkt, kind="stable")
        bkt_s = bkt[order]
        q64_s = q64[order]
        cuts = np.searchsorted(bkt_s, np.arange(n_buckets + 1))
        for b_idx in range(n_buckets):
            lo, hi = int(cuts[b_idx]), int(cuts[b_idx + 1])
            if lo < hi:
                quad_buckets[b_idx].append(unique_counts_u64(q64_s[lo:hi]))
                if len(quad_buckets[b_idx]) >= 5:
                    parts_b = quad_buckets[b_idx]
                    quad_buckets[b_idx] = [unique_counts_u64(
                        np.concatenate([p[0] for p in parts_b]), np.concatenate([p[1] for p in parts_b])
                    )]

    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    pending = b""
    buf_lists: list[np.ndarray] = []
    buffered = 0
    docs_seen = 0
    docs_dropped = 0

    def handle_doc(line: bytes) -> None:
        nonlocal docs_seen, docs_dropped, buffered
        docs_seen += 1
        sents = ng_base.tokens(json.loads(line)["text"])
        if not sents:
            return
        c_ids: list[int] = []
        l_ids: list[int] = []
        for sent in sents:
            c_ids.append(c_start)
            c_ids.extend(contam_index.get(w, c_unk) for w in sent)
            l_ids.append(start_id)
            l_ids.extend(lex_ids.get(w, unk_id) for w in sent)
        c_arr = np.array(c_ids, dtype=np.int64)
        hashes = ng_base.window_hashes(c_arr, c_start, c_unk)
        if len(hashes):
            pos = np.minimum(np.searchsorted(contam_hashes, hashes), len(contam_hashes) - 1)
            if (contam_hashes[pos] == hashes).any():
                docs_dropped += 1
                return
        l_arr = np.array(l_ids, dtype=np.int32)
        buf_lists.append(l_arr)
        buffered += len(l_arr)
        if buffered >= 4_000_000:
            flush_chunk(buf_lists)
            buf_lists.clear()
            buffered = 0

    with part.open("rb") as fh:
        while chunk := fh.read(1 << 20):
            digest.update(chunk)
            data = pending + inflate.decompress(chunk)
            while inflate.eof and inflate.unused_data:
                rest = inflate.unused_data
                inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
                data += inflate.decompress(rest)
            lines = data.split(b"\n")
            pending = lines.pop()
            for ln in lines:
                if ln:
                    handle_doc(ln)
    part.unlink(missing_ok=True)
    if not inflate.eof:
        raise RuntimeError(f"{shard}: download ended early")
    for ln in (pending + inflate.flush()).split(b"\n"):
        if ln:
            handle_doc(ln)
    if buf_lists:
        flush_chunk(buf_lists)
        buf_lists.clear()
    if digest.hexdigest() != sha:
        raise RuntimeError(f"{shard}: SHA-256 mismatch ({digest.hexdigest()} != {sha})")

    bi_k, bi_c = unique_counts_u64(
        np.concatenate([p[0] for p in bi_parts]) if bi_parts else np.zeros(0, np.uint64),
        np.concatenate([p[1] for p in bi_parts]) if bi_parts else None,
    )
    del bi_parts
    tri_k, tri_c = unique_counts_u64(
        np.concatenate([p[0] for p in tri_parts]) if tri_parts else np.zeros(0, np.uint64),
        np.concatenate([p[1] for p in tri_parts]) if tri_parts else None,
    )
    del tri_parts

    def save_bucketed(prefix: str, keys: np.ndarray, counts: np.ndarray, u_shift: int) -> int:
        bkt = (keys >> (u_shift + BUCKET_SHIFT)).astype(np.int32)
        starts = np.searchsorted(bkt, np.arange(n_buckets + 1)).astype(np.uint64)
        np.save(sdir / f"{prefix}_starts.npy", starts)
        np.save(sdir / f"{prefix}_keys.npy", keys)
        np.save(sdir / f"{prefix}_counts.npy", counts.astype(np.uint32))
        return len(keys)

    nb = save_bucketed("bi", bi_k, bi_c, ID_BITS)
    del bi_k, bi_c
    nt = save_bucketed("tri", tri_k, tri_c, ID_BITS_2)
    del tri_k, tri_c

    q_starts = np.zeros(n_buckets + 1, dtype=np.uint64)
    q_k_list: list[np.ndarray] = []
    q_c_list: list[np.ndarray] = []
    tot_q = 0
    for b_idx in range(n_buckets):
        parts_b = quad_buckets[b_idx]
        quad_buckets[b_idx] = []
        if parts_b:
            uk, uc = unique_counts_u64(
                np.concatenate([p[0] for p in parts_b]), np.concatenate([p[1] for p in parts_b])
            )
            q_k_list.append(uk)
            q_c_list.append(uc.astype(np.uint32))
            tot_q += len(uk)
        q_starts[b_idx + 1] = tot_q
    np.save(sdir / "quad_starts.npy", q_starts)
    np.save(sdir / "quad_keys.npy", np.concatenate(q_k_list) if q_k_list else np.zeros(0, np.uint64))
    np.save(sdir / "quad_counts.npy", np.concatenate(q_c_list) if q_c_list else np.zeros(0, np.uint32))
    del q_k_list, q_c_list

    np.save(sdir / "uni.npy", uni)
    (sdir / "DONE").write_text("ok\n")
    tokens_n = int(uni.sum() - uni[start_id])
    return (
        f"{shard}: {tokens_n:,} tokens, {docs_seen:,} docs ({docs_dropped} dropped), "
        f"{nb:,} pairs, {nt:,} triples, {tot_q:,} 4-grams, {time.time() - started:.0f} s"
    )


def count_v5(
    n: int, workers: int, lexicon: Path, min_bigram: int = 3, min_trigram: int = 4, min_fourgram: int = 5
) -> None:
    cache_folder, _, _, _ = v5_cache_dir(lexicon)
    csr_file = merged_csr_path(cache_folder, n, min_bigram, min_trigram, min_fourgram)
    if csr_file.is_file():
        print(f"v5 merged CSR cache already present ({csr_file.name}); skipping shard count", flush=True)
        return
    commit, pinned = ng_base.shards()
    jobs = [(shard, sha, commit, cache_folder) for shard, sha in pinned[:n]]
    if all((cache_folder / shard / "DONE").is_file() for shard, _ in pinned[:n]):
        print(f"all {n} v5 shard caches present in {cache_folder.name}", flush=True)
        return
    ctx = mp.get_context("spawn")
    with ctx.Pool(workers, initializer=_init_v5_worker, initargs=(lexicon,)) as pool:
        for msg in pool.imap_unordered(_count_one_shard_v5, jobs):
            print(msg, flush=True)


def pack_stats_to_csr(
    out_npz: Path,
    uni: np.ndarray,
    cont_left: np.ndarray,
    coc_bi: tuple[int, int, int, int],
    coc_tri: tuple[int, int, int, int],
    coc_quad: tuple[int, int, int, int],
    bi_stats: dict[int, tuple[int, int, int, int]],
    bi_cands: dict[int, list[tuple[int, int]]],
    tri_stats: dict[int, tuple[int, int, int, int, int]],
    tri_cands: dict[int, list[tuple[int, int]]],
    quad_stats: dict[int, tuple[int, int, int, int, int]],
    quad_cands: dict[int, list[tuple[int, int]]],
) -> None:
    def pack_order(stats_d: dict, cands_d: dict, stat_cols: int):
        ctx_keys = np.array(sorted(cands_d), dtype=np.uint64)
        stats_arr = np.empty((len(ctx_keys), stat_cols), dtype=np.int64)
        offsets = np.zeros(len(ctx_keys) + 1, dtype=np.int64)
        w_chunks: list[int] = []
        c_chunks: list[int] = []
        for idx, ck in enumerate(ctx_keys.tolist()):
            stats_arr[idx] = stats_d[int(ck)]
            items = cands_d[int(ck)]
            for w_id, cnt in items:
                w_chunks.append(w_id)
                c_chunks.append(cnt)
            offsets[idx + 1] = len(w_chunks)
        return (
            ctx_keys,
            stats_arr,
            offsets,
            np.array(w_chunks, dtype=np.uint32),
            np.array(c_chunks, dtype=np.uint32),
        )

    bi_ck, bi_st, bi_off, bi_w, bi_cnt = pack_order(bi_stats, bi_cands, 4)
    tri_ck, tri_st, tri_off, tri_w, tri_cnt = pack_order(tri_stats, tri_cands, 5)
    quad_ck, quad_st, quad_off, quad_w, quad_cnt = pack_order(quad_stats, quad_cands, 5)

    out_npz.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_npz.with_suffix(".tmp.npz")
    np.savez_compressed(
        tmp,
        uni=np.asarray(uni, dtype=np.int64),
        cont_left=np.asarray(cont_left, dtype=np.int64),
        coc_bi=np.array(coc_bi, dtype=np.int64),
        coc_tri=np.array(coc_tri, dtype=np.int64),
        coc_quad=np.array(coc_quad, dtype=np.int64),
        bi_ck=bi_ck, bi_st=bi_st, bi_off=bi_off, bi_w=bi_w, bi_cnt=bi_cnt,
        tri_ck=tri_ck, tri_st=tri_st, tri_off=tri_off, tri_w=tri_w, tri_cnt=tri_cnt,
        quad_ck=quad_ck, quad_st=quad_st, quad_off=quad_off, quad_w=quad_w, quad_cnt=quad_cnt,
    )
    tmp.replace(out_npz)


def merge_shards_to_csr(
    shards_list: list[str],
    cache_folder: Path,
    lex_entries: int,
    min_bi: int = 3,
    min_tri: int = 4,
    min_quad: int = 5,
) -> Path:
    csr_out = merged_csr_path(cache_folder, len(shards_list), min_bi, min_tri, min_quad)
    if csr_out.is_file():
        return csr_out

    vocab_size = lex_entries + 2
    start_id = lex_entries
    n_buckets = (vocab_size + BUCKET_MASK) >> BUCKET_SHIFT
    sdirs = [cache_folder / s for s in shards_list]
    missing = [s for s, d in zip(shards_list, sdirs) if not (d / "DONE").is_file()]
    if missing:
        raise SystemExit(f"v5 shards not counted yet: {missing}")

    uni = sum(np.load(d / "uni.npy") for d in sdirs)
    bi_starts = [np.load(d / "bi_starts.npy") for d in sdirs]
    tri_starts = [np.load(d / "tri_starts.npy") for d in sdirs]
    quad_starts = [np.load(d / "quad_starts.npy") for d in sdirs]

    bi_k_mm = [np.load(d / "bi_keys.npy", mmap_mode="r") for d in sdirs]
    bi_c_mm = [np.load(d / "bi_counts.npy", mmap_mode="r") for d in sdirs]
    tri_k_mm = [np.load(d / "tri_keys.npy", mmap_mode="r") for d in sdirs]
    tri_c_mm = [np.load(d / "tri_counts.npy", mmap_mode="r") for d in sdirs]
    quad_k_mm = [np.load(d / "quad_keys.npy", mmap_mode="r") for d in sdirs]
    quad_c_mm = [np.load(d / "quad_counts.npy", mmap_mode="r") for d in sdirs]

    cont_left = np.zeros(vocab_size, dtype=np.int64)
    coc_bi = [0, 0, 0, 0]
    coc_tri = [0, 0, 0, 0]
    coc_quad = [0, 0, 0, 0]
    bi_stats: dict[int, tuple[int, int, int, int]] = {}
    bi_cands: dict[int, list[tuple[int, int]]] = {}
    tri_stats: dict[int, tuple[int, int, int, int, int]] = {}
    tri_cands: dict[int, list[tuple[int, int]]] = {}
    quad_stats: dict[int, tuple[int, int, int, int, int]] = {}
    quad_cands: dict[int, list[tuple[int, int]]] = {}

    for b_idx in range(n_buckets):
        bk, bc = unique_counts_u64(
            np.concatenate([bi_k_mm[i][int(bi_starts[i][b_idx]):int(bi_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
            np.concatenate([bi_c_mm[i][int(bi_starts[i][b_idx]):int(bi_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
        )
        for j, x in enumerate(coc_from_counts(bc)):
            coc_bi[j] += x
        if len(bk):
            w_arr = (bk & ID_MASK).astype(np.int64)
            valid_w = w_arr != start_id
            np.add.at(cont_left, w_arr[valid_w], 1)
            u_arr = (bk >> ID_BITS).astype(np.int64)
            active_us = np.unique(u_arr[(bc >= min_bi) & valid_w])
            if len(active_us):
                u_cuts = np.searchsorted(u_arr, active_us)
                u_ends = np.searchsorted(u_arr, active_us + 1)
                for ui, lo, hi in zip(active_us.tolist(), u_cuts.tolist(), u_ends.tolist()):
                    sub_c = bc[lo:hi]
                    sub_w = w_arr[lo:hi]
                    bi_stats[ui] = (
                        int(sub_c.sum()), int((sub_c == 1).sum()), int((sub_c == 2).sum()), int((sub_c >= 3).sum())
                    )
                    keep = (sub_c >= min_bi) & (sub_w != start_id)
                    bi_cands[ui] = list(zip(sub_w[keep].tolist(), sub_c[keep].tolist()))

        tk, tc = unique_counts_u64(
            np.concatenate([tri_k_mm[i][int(tri_starts[i][b_idx]):int(tri_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
            np.concatenate([tri_c_mm[i][int(tri_starts[i][b_idx]):int(tri_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
        )
        for j, x in enumerate(coc_from_counts(tc)):
            coc_tri[j] += x
        if len(tk):
            tw_arr = (tk & ID_MASK).astype(np.int64)
            uv_arr = (tk >> ID_BITS).astype(np.uint64)
            active_uvs = np.unique(uv_arr[(tc >= min_tri) & (tw_arr != start_id)])
            if len(active_uvs):
                uv_cuts = np.searchsorted(uv_arr, active_uvs)
                uv_ends = np.searchsorted(uv_arr, active_uvs + np.uint64(1))
                if len(bk):
                    bpos = np.minimum(np.searchsorted(bk, active_uvs), len(bk) - 1)
                    c2_from_bi = np.where(bk[bpos] == active_uvs, bc[bpos], 0)
                else:
                    c2_from_bi = np.zeros(len(active_uvs), dtype=np.int64)
                for uvi, c2_b, lo, hi in zip(active_uvs.tolist(), c2_from_bi.tolist(), uv_cuts.tolist(), uv_ends.tolist()):
                    sub_c = tc[lo:hi]
                    sub_w = tw_arr[lo:hi]
                    obs = int(sub_c.sum())
                    tri_stats[int(uvi)] = (
                        max(int(c2_b), obs), obs,
                        int((sub_c == 1).sum()), int((sub_c == 2).sum()), int((sub_c >= 3).sum()),
                    )
                    keep = (sub_c >= min_tri) & (sub_w != start_id)
                    tri_cands[int(uvi)] = list(zip(sub_w[keep].tolist(), sub_c[keep].tolist()))
        del bk, bc

        qk, qc = unique_counts_u64(
            np.concatenate([quad_k_mm[i][int(quad_starts[i][b_idx]):int(quad_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
            np.concatenate([quad_c_mm[i][int(quad_starts[i][b_idx]):int(quad_starts[i][b_idx + 1])] for i in range(len(sdirs))]),
        )
        for j, x in enumerate(coc_from_counts(qc)):
            coc_quad[j] += x
        if len(qk):
            qw_arr = (qk & ID_MASK).astype(np.int64)
            tuv_local = (qk >> ID_BITS).astype(np.uint64)
            tuv_full_offset = np.uint64(b_idx << (BUCKET_SHIFT + ID_BITS_2))
            active_local = np.unique(tuv_local[(qc >= min_quad) & (qw_arr != start_id)])
            if len(active_local):
                q_cuts = np.searchsorted(tuv_local, active_local)
                q_ends = np.searchsorted(tuv_local, active_local + np.uint64(1))
                active_tuvs = active_local + tuv_full_offset
                if len(tk):
                    tpos = np.minimum(np.searchsorted(tk, active_tuvs), len(tk) - 1)
                    c3_from_tri = np.where(tk[tpos] == active_tuvs, tc[tpos], 0)
                else:
                    c3_from_tri = np.zeros(len(active_tuvs), dtype=np.int64)
                for tuvi, c3_t, lo, hi in zip(active_tuvs.tolist(), c3_from_tri.tolist(), q_cuts.tolist(), q_ends.tolist()):
                    sub_c = qc[lo:hi]
                    sub_w = qw_arr[lo:hi]
                    obs = int(sub_c.sum())
                    quad_stats[int(tuvi)] = (
                        max(int(c3_t), obs), obs,
                        int((sub_c == 1).sum()), int((sub_c == 2).sum()), int((sub_c >= 3).sum()),
                    )
                    keep = (sub_c >= min_quad) & (sub_w != start_id)
                    quad_cands[int(tuvi)] = list(zip(sub_w[keep].tolist(), sub_c[keep].tolist()))
        del tk, tc, qk, qc

    pack_stats_to_csr(
        csr_out, uni, cont_left,
        tuple(coc_bi), tuple(coc_tri), tuple(coc_quad),
        bi_stats, bi_cands, tri_stats, tri_cands, quad_stats, quad_cands,
    )
    return csr_out


def write_cng3_v5_from_csr(
    csr_npz: Path,
    out_ngram: Path,
    lex_entries: int,
    lex_pool: int,
    min_bigram: int = 3,
    min_trigram: int = 4,
    min_fourgram: int = 6,
    prune_bi: float = 215.0,
    prune_tri: float = 265.0,
    prune_quad: float = 365.0,
    kn_eta: float = 0.75,
    max_log_bo: float | None = 0.0,
    bits: int = 6,
    backoff_bits: int = 6,
) -> dict:
    vocab_size = lex_entries + 2
    start_id = lex_entries

    with np.load(csr_npz) as z:
        uni_list = z["uni"].tolist()
        cont_left = z["cont_left"]
        coc_bi = tuple(int(x) for x in z["coc_bi"])
        coc_tri = tuple(int(x) for x in z["coc_tri"])
        coc_quad = tuple(int(x) for x in z["coc_quad"])
        bi_ck, bi_st, bi_off, bi_w, bi_cnt = z["bi_ck"], z["bi_st"], z["bi_off"], z["bi_w"], z["bi_cnt"]
        tri_ck, tri_st, tri_off, tri_w, tri_cnt = z["tri_ck"], z["tri_st"], z["tri_off"], z["tri_w"], z["tri_cnt"]
        quad_ck, quad_st, quad_off, quad_w, quad_cnt = (
            z["quad_ck"], z["quad_st"], z["quad_off"], z["quad_w"], z["quad_cnt"]
        )

    total_raw = max(1, sum(uni_list) - uni_list[start_id])
    uni_logp = [math.log(max(count, 1) / total_raw) for count in uni_list]
    uni_q = bytes(min(255, max(0, round(-lp / STEP))) for lp in uni_logp)
    uni_norm = math.log(max(1e-30, sum(math.exp(-q * STEP) for q in uni_q[:-2])))

    total_bi_types = max(1, int(cont_left.sum()) - int(cont_left[start_id]))
    smoothed_cont = [
        0.0
        if wid == start_id
        else (
            int(cont_left[wid])
            if cont_left[wid] > 0
            else 0.25 * (max(uni_list[wid], 1) / total_raw) * total_bi_types
        )
        for wid in range(vocab_size)
    ]
    cont_sum = max(1e-30, sum(smoothed_cont))
    pure_kn_logp = [
        -20.0 if wid == start_id else math.log(max(smoothed_cont[wid] / cont_sum, 1e-12))
        for wid in range(vocab_size)
    ]
    if kn_eta >= 0.999:
        base_raw_logp = pure_kn_logp
    elif kn_eta <= 0.001:
        base_raw_logp = [-20.0 if wid == start_id else max(uni_logp[wid], -20.0) for wid in range(vocab_size)]
    else:
        mix_unnorm = [
            -30.0 if wid == start_id else ((1.0 - kn_eta) * uni_logp[wid] + kn_eta * pure_kn_logp[wid])
            for wid in range(vocab_size)
        ]
        m_max = max(mix_unnorm[wid] for wid in range(vocab_size) if wid != start_id)
        lse = m_max + math.log(sum(math.exp(mix_unnorm[wid] - m_max) for wid in range(vocab_size) if wid != start_id))
        base_raw_logp = [-20.0 if wid == start_id else max(mix_unnorm[wid] - lse, -20.0) for wid in range(vocab_size)]

    kn_uni_q = bytes(
        255 if wid == start_id else min(255, max(0, round(-base_raw_logp[wid] / KN_STEP)))
        for wid in range(vocab_size)
    )
    kn_uni_norm = math.log(
        max(1e-30, sum(math.exp(-q * KN_STEP) for wid, q in enumerate(kn_uni_q) if wid != start_id))
    )
    kn_uni_prob = [
        0.0 if wid == start_id else math.exp(-kn_uni_q[wid] * KN_STEP - kn_uni_norm)
        for wid in range(vocab_size)
    ]

    def calc_bo(kept_sum: float, lower_sum: float, gamma_floor: float) -> float:
        numer = max(1.0 - kept_sum, 1e-6)
        denom = max(1.0 - lower_sum, 1e-6)
        alpha = min(max(numer / denom, max(gamma_floor, 1e-4)), 10.0)
        val = math.log(alpha)
        if max_log_bo is not None and val > max_log_bo:
            val = max_log_bo
        return val

    d_bi = mkn_discounts(coc_bi)
    d_tri = mkn_discounts(coc_tri)
    d_quad = mkn_discounts(coc_quad)
    levels = 1 << bits
    bo_levels = 1 << backoff_bits

    # Order 2
    kept_bi_scores: list[float] = []
    kept_bi_by_u: dict[int, list[tuple[int, float]]] = {}
    gamma1_by_u: dict[int, float] = {}
    for idx, u_raw in enumerate(bi_ck.tolist()):
        u_id = int(u_raw)
        c1, n1, n2, n3p = (int(x) for x in bi_st[idx])
        if c1 <= 0:
            continue
        gamma1 = (d_bi[0] * n1 + d_bi[1] * n2 + d_bi[2] * n3p) / c1
        lo, hi = int(bi_off[idx]), int(bi_off[idx + 1])
        kept_list: list[tuple[int, float]] = []
        for pos in range(lo, hi):
            cnt = int(bi_cnt[pos])
            w_id = int(bi_w[pos])
            if cnt < min_bigram or w_id == start_id:
                continue
            lower_p = kn_uni_prob[w_id]
            p_mkn = max(cnt - _discount_for(cnt, d_bi), 0.0) / c1 + gamma1 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma1 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= prune_bi:
                kept_list.append((w_id, score))
                kept_bi_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_bi_by_u[u_id] = kept_list
            gamma1_by_u[u_id] = gamma1

    b_book = lloyd_codebook(kept_bi_scores, levels)
    del kept_bi_scores
    b_edges = make_codebook_edges(b_book)
    kept_bi_qprob: dict[int, float] = {}
    sorted_bi_entries: list[tuple[int, int]] = []
    b_u_keys: list[int] = []
    bo1_vals: dict[int, float] = {}
    for u_id in sorted(kept_bi_by_u):
        kept_sum = 0.0
        lower_sum = 0.0
        for w_id, score in kept_bi_by_u[u_id]:
            code = quantize_code(score, b_edges)
            b_u_keys.append(u_id)
            sorted_bi_entries.append((w_id, code))
            q_p = math.exp(b_book[code])
            kept_bi_qprob[(u_id << ID_BITS) | w_id] = q_p
            kept_sum += q_p
            lower_sum += kn_uni_prob[w_id]
        bo1_vals[u_id] = calc_bo(kept_sum, lower_sum, gamma1_by_u[u_id])

    bo1_book = lloyd_codebook(list(bo1_vals.values()) or [0.0], bo_levels)
    bo1_edges = make_codebook_edges(bo1_book)
    uni_bo_q = bytes(
        quantize_code(bo1_vals[u_id], bo1_edges) if u_id in bo1_vals else 0
        for u_id in range(vocab_size)
    )
    bo1_exp = [math.exp(val) for val in bo1_book]

    def p2_runtime(v_id: int, w_id: int) -> float:
        qp = kept_bi_qprob.get((v_id << ID_BITS) | w_id)
        if qp is not None:
            return qp
        alpha = bo1_exp[uni_bo_q[v_id]] if v_id in kept_bi_by_u else 1.0
        return alpha * kn_uni_prob[w_id]

    # Order 3
    kept_tri_scores: list[float] = []
    kept_tri_by_uv: dict[int, list[tuple[int, float]]] = {}
    gamma2_by_uv: dict[int, float] = {}
    for idx, uv_raw in enumerate(tri_ck.tolist()):
        uv_key = int(uv_raw)
        c2, obs_sum, n1_raw, n2, n3p = (int(x) for x in tri_st[idx])
        if c2 <= 0:
            continue
        n1 = max(0, c2 - obs_sum) + n1_raw
        gamma2 = (d_tri[0] * n1 + d_tri[1] * n2 + d_tri[2] * n3p) / c2
        v_id = uv_key & ID_MASK
        lo, hi = int(tri_off[idx]), int(tri_off[idx + 1])
        kept_list = []
        for pos in range(lo, hi):
            cnt = int(tri_cnt[pos])
            w_id = int(tri_w[pos])
            if cnt < min_trigram or w_id == start_id:
                continue
            lower_p = p2_runtime(v_id, w_id)
            p_mkn = max(cnt - _discount_for(cnt, d_tri), 0.0) / c2 + gamma2 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma2 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= prune_tri:
                kept_list.append((w_id, score))
                kept_tri_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_tri_by_uv[uv_key] = kept_list
            gamma2_by_uv[uv_key] = gamma2

    t_book = lloyd_codebook(kept_tri_scores, levels)
    del kept_tri_scores
    t_edges = make_codebook_edges(t_book)
    kept_tri_qprob: dict[int, float] = {}
    kept_tri_packed: dict[int, list[tuple[int, int]]] = {}
    bo2_vals: dict[int, float] = {}
    for uv_key, kept_list in kept_tri_by_uv.items():
        v_id = uv_key & ID_MASK
        kept_sum = 0.0
        lower_sum = 0.0
        packed_list: list[tuple[int, int]] = []
        for w_id, score in kept_list:
            code = quantize_code(score, t_edges)
            packed_list.append((w_id, code))
            q_p = math.exp(t_book[code])
            kept_tri_qprob[(uv_key << ID_BITS) | w_id] = q_p
            kept_sum += q_p
            lower_sum += p2_runtime(v_id, w_id)
        kept_tri_packed[uv_key] = packed_list
        bo2_vals[uv_key] = calc_bo(kept_sum, lower_sum, gamma2_by_uv[uv_key])

    bo2_book = lloyd_codebook(list(bo2_vals.values()) or [0.0], bo_levels)
    bo2_edges = make_codebook_edges(bo2_book)
    bo2_codes = {uv_key: quantize_code(val, bo2_edges) for uv_key, val in bo2_vals.items()}
    bo2_exp = [math.exp(val) for val in bo2_book]

    def p3_runtime(uv_key: int, w_id: int) -> float:
        qp = kept_tri_qprob.get((uv_key << ID_BITS) | w_id)
        if qp is not None:
            return qp
        v_id = uv_key & ID_MASK
        lower_p = p2_runtime(v_id, w_id)
        alpha = bo2_exp[bo2_codes[uv_key]] if uv_key in bo2_codes else 1.0
        return alpha * lower_p

    # Order 4
    kept_quad_scores: list[float] = []
    kept_quad_by_tuv: dict[int, list[tuple[int, float]]] = {}
    gamma3_by_tuv: dict[int, float] = {}
    for idx, tuv_raw in enumerate(quad_ck.tolist()):
        tuv_key = int(tuv_raw)
        c3, obs_sum, n1_raw, n2, n3p = (int(x) for x in quad_st[idx])
        if c3 <= 0:
            continue
        n1 = max(0, c3 - obs_sum) + n1_raw
        gamma3 = (d_quad[0] * n1 + d_quad[1] * n2 + d_quad[2] * n3p) / c3
        uv_key = tuv_key & MASK2
        lo, hi = int(quad_off[idx]), int(quad_off[idx + 1])
        kept_list = []
        for pos in range(lo, hi):
            cnt = int(quad_cnt[pos])
            w_id = int(quad_w[pos])
            if cnt < min_fourgram or w_id == start_id:
                continue
            lower_p = p3_runtime(uv_key, w_id)
            p_mkn = max(cnt - _discount_for(cnt, d_quad), 0.0) / c3 + gamma3 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma3 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= prune_quad:
                kept_list.append((w_id, score))
                kept_quad_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_quad_by_tuv[tuv_key] = kept_list
            gamma3_by_tuv[tuv_key] = gamma3

    q_book = lloyd_codebook(kept_quad_scores, levels)
    del kept_quad_scores
    q_edges = make_codebook_edges(q_book)
    kept_quad_packed: dict[int, list[tuple[int, int]]] = {}
    bo3_vals: dict[int, float] = {}
    for tuv_key, kept_list in kept_quad_by_tuv.items():
        uv_key = tuv_key & MASK2
        kept_sum = 0.0
        lower_sum = 0.0
        packed_list = []
        for w_id, score in kept_list:
            code = quantize_code(score, q_edges)
            packed_list.append((w_id, code))
            kept_sum += math.exp(q_book[code])
            lower_sum += p3_runtime(uv_key, w_id)
        kept_quad_packed[tuv_key] = packed_list
        bo3_vals[tuv_key] = calc_bo(kept_sum, lower_sum, gamma3_by_tuv[tuv_key])

    bo3_book = lloyd_codebook(list(bo3_vals.values()) or [0.0], bo_levels)
    bo3_edges = make_codebook_edges(bo3_book)
    bo3_codes = {tuv_key: quantize_code(val, bo3_edges) for tuv_key, val in bo3_vals.items()}

    all_c2 = sorted(set(kept_tri_packed) | {tuv_key & MASK2 for tuv_key in kept_quad_packed})
    c2_u = [uv_key >> ID_BITS for uv_key in all_c2]
    c2_entries = [(uv_key & ID_MASK, bo2_codes.get(uv_key, 0)) for uv_key in all_c2]

    t_starts: list[int] = []
    sorted_tri_entries: list[tuple[int, int]] = []
    quad_by_uv: dict[int, list[tuple[int, int]]] = {}
    for tuv_key in kept_quad_packed:
        uv_key = tuv_key & MASK2
        t_id = tuv_key >> ID_BITS_2
        quad_by_uv.setdefault(uv_key, []).append((t_id, tuv_key))

    c3_starts: list[int] = []
    c3_entries: list[tuple[int, int]] = []
    q_starts: list[int] = []
    sorted_quad_entries: list[tuple[int, int]] = []

    for uv_key in all_c2:
        t_starts.append(len(sorted_tri_entries))
        if uv_key in kept_tri_packed:
            sorted_tri_entries.extend(kept_tri_packed[uv_key])
        c3_starts.append(len(c3_entries))
        if uv_key in quad_by_uv:
            for t_id, tuv_key in sorted(quad_by_uv[uv_key]):
                c3_entries.append((t_id, bo3_codes.get(tuv_key, 0)))
                q_starts.append(len(sorted_quad_entries))
                sorted_quad_entries.extend(kept_quad_packed[tuv_key])
    t_starts.append(len(sorted_tri_entries))
    c3_starts.append(len(c3_entries))
    q_starts.append(len(sorted_quad_entries))

    header = b"CNG3" + struct.pack(
        "<IIIIIIIIfIIfIff",
        5, vocab_size, len(sorted_bi_entries), len(all_c2), len(sorted_tri_entries),
        len(c3_entries), len(sorted_quad_entries), levels, STEP, lex_entries, lex_pool,
        uni_norm, bo_levels, KN_STEP, kn_uni_norm,
    )
    body = b"".join([
        header,
        pad4(uni_q),
        pad4(kn_uni_q),
        struct.pack(f"<{len(b_book)}f", *b_book),
        struct.pack(f"<{len(t_book)}f", *t_book),
        struct.pack(f"<{len(q_book)}f", *q_book),
        struct.pack(f"<{len(bo1_book)}f", *bo1_book),
        struct.pack(f"<{len(bo2_book)}f", *bo2_book),
        struct.pack(f"<{len(bo3_book)}f", *bo3_book),
        pad4(uni_bo_q),
        fast_build_starts(b_u_keys, vocab_size),
        fast_pack_entries3(sorted_bi_entries),
        fast_build_starts(c2_u, vocab_size),
        fast_pack_entries3(c2_entries),
        struct.pack(f"<{len(t_starts)}I", *t_starts),
        fast_pack_entries3(sorted_tri_entries),
        struct.pack(f"<{len(c3_starts)}I", *c3_starts),
        fast_pack_entries3(c3_entries),
        struct.pack(f"<{len(q_starts)}I", *q_starts),
        fast_pack_entries3(sorted_quad_entries),
    ])
    out_ngram.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_ngram.with_suffix(".tmp.ngram")
    tmp.write_bytes(body)
    tmp.replace(out_ngram)
    return {
        "raw_bytes": len(body),
        "sha256": hashlib.sha256(body).hexdigest(),
        "bigrams": len(sorted_bi_entries),
        "c2": len(all_c2),
        "trigrams": len(sorted_tri_entries),
        "c3": len(c3_entries),
        "fourgrams": len(sorted_quad_entries),
    }


def _header_matches_v5(ngram_path: Path, lex_entries: int, lex_pool: int) -> bool:
    if not ngram_path.is_file() or ngram_path.stat().st_size < 64:
        return False
    head = ngram_path.read_bytes()[:64]
    if head[:4] != b"CNG3":
        return False
    fields = struct.unpack_from("<IIIIIIIIfIIfIff", head, 4)
    return fields[0] == 5 and fields[9] == lex_entries and fields[10] == lex_pool


def build_v5(
    n: int,
    lexicon: Path,
    out: Path,
    min_bigram: int = 3,
    min_trigram: int = 4,
    min_fourgram: int = 6,
    prune_bi: float = 215.0,
    prune_tri: float = 265.0,
    prune_quad: float = 365.0,
    kn_eta: float = 0.75,
    max_log_bo: float | None = 0.0,
    bits: int = 6,
    backoff_bits: int = 6,
) -> dict:
    cache_folder, _, lex_entries, lex_pool = v5_cache_dir(lexicon)
    spec_tag = (
        f"c4-{n}s-b{min_bigram}-t{min_trigram}-q{min_fourgram}"
        f"-pb{prune_bi:g}-pt{prune_tri:g}-pq{prune_quad:g}"
        f"-eta{kn_eta:g}-mbo{max_log_bo if max_log_bo is not None else 'none'}-q{bits}-{backoff_bits}"
    )
    receipt = cache_folder / f"built-{spec_tag}.sha256"
    if _header_matches_v5(out, lex_entries, lex_pool) and receipt.is_file():
        want_sha = receipt.read_text().strip()
        got_sha = hashlib.sha256(out.read_bytes()).hexdigest()
        if got_sha == want_sha:
            print(f"ok {out.name}: CNG3 v5 up to date ({out.stat().st_size / 1e6:.2f} MB, sha256={got_sha[:12]})", flush=True)
            return {"raw_bytes": out.stat().st_size, "sha256": got_sha, "cached": True}

    _, pinned = ng_base.shards()
    merge_min_q = min(min_fourgram, 5)
    csr_npz = merge_shards_to_csr(
        [shard for shard, _ in pinned[:n]],
        cache_folder,
        lex_entries,
        min_bi=min(min_bigram, 3),
        min_tri=min(min_trigram, 4),
        min_quad=merge_min_q,
    )
    info = write_cng3_v5_from_csr(
        csr_npz,
        out,
        lex_entries,
        lex_pool,
        min_bigram=min_bigram,
        min_trigram=min_trigram,
        min_fourgram=min_fourgram,
        prune_bi=prune_bi,
        prune_tri=prune_tri,
        prune_quad=prune_quad,
        kn_eta=kn_eta,
        max_log_bo=max_log_bo,
        bits=bits,
        backoff_bits=backoff_bits,
    )
    cache_folder.mkdir(parents=True, exist_ok=True)
    receipt.write_text(info["sha256"] + "\n")
    c = zlib.compressobj(6, zlib.DEFLATED, -zlib.MAX_WBITS)
    deflated = len(c.compress(out.read_bytes())) + len(c.flush())
    print(
        f"{out.name} (CNG3 v5): {info['raw_bytes'] / 1e6:.2f} MB, deflate {deflated / 1e6:.2f} MB; "
        f"{info['bigrams']:,} pairs, {info['trigrams']:,} triples ({info['c2']:,} c2), "
        f"{info['fourgrams']:,} 4-grams ({info['c3']:,} c3), sha256={info['sha256'][:12]}",
        flush=True,
    )
    return info
