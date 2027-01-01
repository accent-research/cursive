"""Tests for branch-free `TraceableRelativeReranker` parity."""

from __future__ import annotations

import torch

from cursive_train.rerank_export import TraceableRelativeReranker
from cursive_train.rerank_rel import CANDIDATES, CAND_FEATS, LETTER_FEATS, MAX_LETTERS, RelativeReranker


def test_traceable_reranker_matches_eval_with_empty_and_single_letter_rows() -> None:
    torch.manual_seed(42)
    model = RelativeReranker(width=96, layers=2, heads=4, ffn=256, dropout=0.1).eval()
    wrapped = TraceableRelativeReranker(model).eval()

    letter_feats = torch.randn(CANDIDATES, MAX_LETTERS, LETTER_FEATS)
    letter_mask = torch.zeros(CANDIDATES, MAX_LETTERS, dtype=torch.bool)
    cand_feats = torch.randn(CANDIDATES, CAND_FEATS)

    # Row 0: single-letter word. Rows 1..11: varying lengths. Rows 12..15: completely empty padded candidates.
    letter_mask[0, :1] = True
    for i in range(1, 12):
        letter_mask[i, : (i * 2) % MAX_LETTERS + 1] = True

    with torch.no_grad():
        ref = model(letter_feats.unsqueeze(0), letter_mask.unsqueeze(0), cand_feats.unsqueeze(0)).squeeze(0)
        got = wrapped(letter_feats, letter_mask.float(), cand_feats)

    assert torch.isfinite(got).all()
    assert (ref - got).abs().max().item() < 1e-5
