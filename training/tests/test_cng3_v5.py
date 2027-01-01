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
