"""Invariance and correctness tests for T2.3b layout-invariant relative-geometry reranker."""

import math

import numpy as np
import torch

from cursive_train import rerank_rel as rr


def _synthetic_instance():
    rng = np.random.default_rng(42)
    keys = np.zeros((64, 2), dtype=np.float32)
    mask = np.zeros(64, dtype=bool)
    for i in range(26):
        keys[i] = [(i % 10 + 0.5) * 0.08 + 0.1, (i // 10 + 0.5) * 0.18 + 0.2]
        mask[i] = True
    cls_map: list[int | None] = [i for i in range(26)]
    t_grid = np.linspace(0.0, 1.0, 64)
    # Smooth curved stroke visiting slots 0 -> 4 -> 11 -> 11 -> 14
    waypoints = np.stack([keys[0], keys[4], keys[11], keys[14]])
    wp_t = np.linspace(0.0, 1.0, len(waypoints))
    xy = np.column_stack([np.interp(t_grid, wp_t, waypoints[:, 0]), np.interp(t_grid, wp_t, waypoints[:, 1])])
    xy += rng.normal(0.0, 0.003, size=xy.shape)
    points = xy.T.astype(np.float32)
    lp = np.full((32, 65), -8.0, dtype=np.float32)
    lp[:, 64] = -0.3
    for t, slot in [(2, 0), (10, 4), (17, 11), (20, 64), (22, 11), (29, 14)]:
        lp[t, slot] = -0.05
    cands = [("aello", -1.2, -3.5), ("aelo", -1.5, -4.1)]
    return cands, lp, points, keys, mask, cls_map


def test_se2_translation_scale_and_rotation_invariance():
    cands, lp, points, keys, mask, cls_map = _synthetic_instance()
    lf0, lm0, cf0, pr0 = rr.extract_candidate_features(cands, lp, points, keys, mask, cls_map)

    # 1. Translation + uniform scaling
    shift = np.array([[0.35], [-0.22]], dtype=np.float32)
    scale = 1.73
    lf1, lm1, cf1, pr1 = rr.extract_candidate_features(
        cands, lp, points * scale + shift, keys * scale + shift.T, mask, cls_map
    )
    assert np.allclose(lf0, lf1, atol=1e-4)
    assert np.array_equal(lm0, lm1)
    assert np.allclose(cf0, cf1, atol=1e-4)
    assert np.array_equal(pr0, pr1)

    # 2. Proper 2D rotation SO(2)
    theta = 1.17
    rot = np.array([[math.cos(theta), -math.sin(theta)], [math.sin(theta), math.cos(theta)]], dtype=np.float32)
    lf2, lm2, cf2, pr2 = rr.extract_candidate_features(
        cands, lp, rot @ points, keys @ rot.T, mask, cls_map
    )
    assert np.allclose(lf0, lf2, atol=1e-4)
    assert np.array_equal(lm0, lm2)
    assert np.allclose(cf0, cf2, atol=1e-4)
    assert np.array_equal(pr0, pr2)


def test_key_slot_permutation_invariance():
    cands, lp, points, keys, mask, cls_map = _synthetic_instance()
    lf0, lm0, cf0, pr0 = rr.extract_candidate_features(cands, lp, points, keys, mask, cls_map)

    perm = np.arange(64)
    rng = np.random.default_rng(7)
    perm[:26] = rng.permutation(26)
    inv_perm = np.argsort(perm)
    keys_p = keys[perm]
    mask_p = mask[perm]
    lp_p = lp.copy()
    lp_p[:, :64] = lp[:, perm]
    cls_p = [int(inv_perm[s]) if s is not None else None for s in cls_map]

    lf1, lm1, cf1, pr1 = rr.extract_candidate_features(cands, lp_p, points, keys_p, mask_p, cls_p)
    assert np.allclose(lf0, lf1, atol=1e-5)
    assert np.array_equal(lm0, lm1)
    assert np.allclose(cf0, cf1, atol=1e-5)
    assert np.array_equal(pr0, pr1)


def test_forced_ctc_viterbi_double_letter_requires_blank():
    lp = np.full((8, 65), -10.0, dtype=np.float32)
    lp[[0, 2, 3, 5, 6, 7], 64] = -0.1
    lp[[1, 4], 3] = -0.1
    spans, total = rr.forced_ctc_viterbi(lp, [3, 3], blank=64)
    assert len(spans) == 2
    assert spans[0][1] < spans[1][0]
    assert np.isfinite(total) and total > -1.0


def test_relative_reranker_forward_handles_empty_candidates():
    model = rr.RelativeReranker()
    lf = torch.zeros(2, rr.CANDIDATES, rr.MAX_LETTERS, rr.LETTER_FEATS)
    lm = torch.zeros(2, rr.CANDIDATES, rr.MAX_LETTERS, dtype=torch.bool)
    lm[:, 0, :4] = True
    cf = torch.zeros(2, rr.CANDIDATES, rr.CAND_FEATS)
    out = model(lf, lm, cf)
    assert out.shape == (2, rr.CANDIDATES)
    assert torch.isfinite(out).all()
