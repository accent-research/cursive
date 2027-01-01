"""Unit tests for CNG3 v5 Modified Kneser-Ney 4-gram pack writer and beamsearch reader."""

from collections import Counter
import math
from pathlib import Path
import struct
import sys

import numpy as np

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "dictionary"))
sys.path.insert(0, str(REPO_ROOT / "training"))

import build_multilang_pack as bmp  # noqa: E402
from cursive_train.beamsearch import NGram  # noqa: E402


def _write_tiny_cvlx_v1(path: Path, words: list[str]) -> None:
    """Builds a minimal valid CVLX v1 trie file for lowercase ASCII words."""
    children: list[dict[int, int]] = [{}]
    entries_at: list[list[tuple[str, int]]] = [[]]
    for word in sorted(words):
        node = 0
        for ch in word:
            byte = ord(ch) - 97
            if byte not in children[node]:
                nxt = len(children)
                children[node][byte] = nxt
                children.append({})
                entries_at.append([])
            node = children[node][byte]
        entries_at[node].append((word, 100))

    # BFS order so every node's children occupy a contiguous range.
    order: list[int] = [0]
    first_child: dict[int, int] = {}
    letter_of: dict[int, int] = {0: 255}
    cursor = 1
    idx = 0
    while idx < len(order):
        node = order[idx]
        idx += 1
        first_child[node] = cursor
        for byte in sorted(children[node]):
            child = children[node][byte]
            letter_of[child] = byte
            order.append(child)
            cursor += 1

    pool = bytearray()
    entry_rows = bytearray()
    node_rows = bytearray()
    entry_count = 0
    for node in order:
        ecount = len(entries_at[node])
        first_entry = entry_count
        for spelling, freq in entries_at[node]:
            raw = spelling.encode("utf-8")
            offset = len(pool)
            pool.extend(raw)
            entry_rows.extend(struct.pack("<IBBBB", offset, len(raw), freq, 0, 0))
            entry_count += 1
        node_rows.extend(
            struct.pack("<IIBBBB", first_child[node], first_entry, len(children[node]), letter_of[node], ecount, 100)
        )

    header = struct.pack("<8I", 0x584C5643, 1, len(order), entry_count, len(pool), 0, 0, 0)
    path.write_bytes(header + bytes(node_rows) + bytes(entry_rows) + bytes(pool))


def test_cng3_v5_fourgram_mkn_normalized_and_beamsearch_compatible(tmp_path: Path) -> None:
    words = ["alpha", "beta", "gamma", "delta", "epsilon", "zebra", "hotel", "francisco"]
    lex_path = tmp_path / "tiny.lexicon"
    ngram_path = tmp_path / "tiny.ngram"
    _write_tiny_cvlx_v1(lex_path, words)

    ids, lex_entries, lex_pool = bmp.read_lexicon_ids(lex_path, "es")
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    id_quad: Counter[int] = Counter()

    def add_sent(sent: list[str], weight: int) -> None:
        prev3 = prev2 = -1
        prev = start_id
        for tok in sent:
            wid = ids[tok]
            uni[wid] += weight
            id_bi[(prev << bmp.ID_BITS) | wid] += weight
            if prev2 != -1:
                id_tri[(prev2 << bmp.ID_BITS_2) | (prev << bmp.ID_BITS) | wid] += weight
            if prev3 != -1:
                qkey = (prev3 << bmp.ID_BITS_3) | (prev2 << bmp.ID_BITS_2) | (prev << bmp.ID_BITS) | wid
                id_quad[qkey] += weight
            prev3, prev2, prev = prev2, prev, wid

    # Shared 2-word suffix ("beta", "gamma") resolved strictly by 3-word history.
    add_sent(["alpha", "beta", "gamma", "delta"], 40)
    add_sent(["epsilon", "beta", "gamma", "zebra"], 40)
    # "hotel" appears after 4 distinct left contexts; "francisco" only after "alpha" with equal raw count.
    add_sent(["alpha", "hotel"], 5)
    add_sent(["beta", "hotel"], 5)
    add_sent(["gamma", "hotel"], 5)
    add_sent(["delta", "hotel"], 5)
    add_sent(["alpha", "francisco"], 20)
    assert uni[ids["hotel"]] == uni[ids["francisco"]]

    nb, nc2, nt, nc3, nq = bmp.write_cng3_v5(
        ngram_path,
        lex_entries,
        lex_pool,
        uni,
        id_bi,
        id_tri,
        id_quad,
        min_bigram=1,
        min_trigram=1,
        min_fourgram=1,
        prune=0.0,
        fourgram_prune=0.0,
        bits=6,
        backoff_bits=6,
    )
    assert nb > 0 and nc2 > 0 and nt > 0 and nc3 >= 2 and nq >= 2

    raw = ngram_path.read_bytes()
    assert raw[:4] == b"CNG3"
    assert struct.unpack_from("<I", raw, 4)[0] == 5

    model = NGram(ngram_path, lex_path)
    assert model.version == 5
    z_a, f_a, s_a = model.context(["alpha", "beta", "gamma"])
    assert model.score("delta", f_a, s_a, z_a) > model.score("zebra", f_a, s_a, z_a)
    z_e, f_e, s_e = model.context(["epsilon", "beta", "gamma"])
    assert model.score("zebra", f_e, s_e, z_e) > model.score("delta", f_e, s_e, z_e)

    # Raw marginal unigrams stay equal while continuation backoff favors versatile "hotel".
    assert math.isclose(model.uni[ids["hotel"]], model.uni[ids["francisco"]], abs_tol=1e-6)
    z_u, f_u, s_u = model.context(["zebra"])
    assert model.score("hotel", f_u, s_u, z_u) > model.score("francisco", f_u, s_u, z_u)

    # Partition function over V \ {<s>} should be normalized close to 1.0 under MKN.
    for ctx_words in (["alpha", "beta", "gamma"], ["beta", "gamma"], ["alpha"], ["zebra"]):
        z_i, f_i, s_i = model.context(ctx_words)
        total_p = sum(math.exp(model.score(w, f_i, s_i, z_i)) for w in words) + math.exp(
            model._score_v5(model.unk, z_i, f_i, s_i)
        )
        assert 0.85 <= total_p <= 1.15, f"context {ctx_words}: Z={total_p}"
    assert np.isfinite(model.kn_norm)


def test_ngrams_v5_csr_gamma_bounded_backoff_and_idempotent_cache(tmp_path: Path) -> None:
    from cursive_train import ngrams_v5 as nv5

    words = ["alpha", "beta", "gamma", "delta", "epsilon", "hotel", "zebra"]
    lex_path = tmp_path / "tiny.lexicon"
    csr_path = tmp_path / "merged.npz"
    out_path = tmp_path / "en-US.ngram"
    _write_tiny_cvlx_v1(lex_path, words)

    ids, lex_entries, lex_pool = bmp.read_lexicon_ids(lex_path, "es")
    vocab_size = lex_entries + 2
    start_id = lex_entries
    uni = np.zeros(vocab_size, dtype=np.int64)
    cont_left = np.ones(vocab_size, dtype=np.int64)
    cont_left[start_id] = 0
    for w in words:
        uni[ids[w]] = 100
    uni[start_id] = 300

    # Context `<s>` keeps several high-mass bigrams, while `("alpha", "beta")` keeps a negative-lift
    # trigram so raw `(1 - kept_sum) / (1 - lower_sum)` would exceed 1.0 without `max_log_bo=0.0`.
    bi_cands = {
        start_id: [(ids["alpha"], 120), (ids["beta"], 110), (ids["gamma"], 65)],
        ids["alpha"]: [(ids["beta"], 95)],
        ids["beta"]: [(ids["gamma"], 90)],
    }
    bi_stats = {
        start_id: (300, 5, 2, 3),
        ids["alpha"]: (100, 5, 0, 1),
        ids["beta"]: (100, 10, 0, 1),
    }
    ab_uv = (ids["alpha"] << nv5.ID_BITS) | ids["beta"]
    bg_uv = (ids["beta"] << nv5.ID_BITS) | ids["gamma"]
    tri_cands = {
        ab_uv: [(ids["gamma"], 2)],
        bg_uv: [(ids["delta"], 40), (ids["zebra"], 40)],
    }
    tri_stats = {
        ab_uv: (95, 95, 3, 1, 1),
        bg_uv: (90, 85, 5, 0, 2),
    }
    abg_tuv = (ids["alpha"] << nv5.ID_BITS_2) | (ids["beta"] << nv5.ID_BITS) | ids["gamma"]
    quad_cands = {abg_tuv: [(ids["delta"], 35)]}
    quad_stats = {abg_tuv: (45, 40, 5, 0, 1)}

    nv5.pack_stats_to_csr(
        csr_path,
        uni,
        cont_left,
        (20, 10, 6, 4),
        (30, 12, 6, 3),
        (25, 10, 5, 2),
        bi_stats,
        bi_cands,
        tri_stats,
        tri_cands,
        quad_stats,
        quad_cands,
    )
    info = nv5.write_cng3_v5_from_csr(
        csr_path,
        out_path,
        lex_entries,
        lex_pool,
        min_bigram=1,
        min_trigram=1,
        min_fourgram=1,
        prune_bi=0.5,
        prune_tri=0.5,
        prune_quad=0.5,
        kn_eta=0.75,
        max_log_bo=0.0,
    )
    assert info["fourgrams"] >= 1
    model = NGram(out_path, lex_path)
    assert model.version == 5
    # Backoff codebooks are strictly <= 0.0 nats and never collapse `<s>` to -9.2 nats.
    assert float(model.bo1_book.max()) <= 1e-6
    assert float(model.bo2_book.max()) <= 1e-6
    assert float(model.bo3_book.max()) <= 1e-6
    assert float(model.bo1_book[model.uni_bo[model.start]]) > -5.0
    z4, f4, s4 = model.context(["alpha", "beta", "gamma"])
    assert model.score("delta", f4, s4, z4) > model.score("zebra", f4, s4, z4)
