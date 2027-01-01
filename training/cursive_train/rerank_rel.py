"""Layout-invariant relative-geometry + forced-CTC candidate reranker (T2.3b).

Replaces absolute DCT key-centre embeddings (which memorized QWERTY on 2026-11-14) with
strictly SE(2)-invariant and key-slot-permutation-invariant per-letter features extracted from
exact forced-Viterbi CTC alignments over the frozen encoder's emissions:

  - CTC alignment evidence (6 dims): peak_key_lp, mean_span_key_lp, span_frames / 32,
    blank_lp_at_peak, margin_vs_best_other_key_at_peak, is_double_letter.
  - Pitch-normalized relative geometry (8 dims): radial distances at start/peak/end divided by
    SE(2) nearest-neighbor key pitch p_key, longitudinal & signed-lateral projections onto the
    forward key chord (backward chord for final letter), relative speed at peak, local path
    cos_turn at peak, and cosine agreement between trajectory chord and key chord.
  - Candidate scalar summary (6 dims): (beam_score - best_beam) / 10, (lm_lp - best_lm) / 10,
    has_context, rank / 16, length / 16, (viterbi_total_lp - best_viterbi_total_lp) / 10.

Usage:
    uv run python -m cursive_train.rerank_rel mine --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
    uv run python -m cursive_train.rerank_rel mine-eval --ngram ../CursiveKeyboard/Lexicon/en-US.ngram
    uv run python -m cursive_train.rerank_rel train --epochs 10 --lm runs/.../best.pt
"""

from __future__ import annotations

import argparse
import json
import math
import multiprocessing as mp
import time
from datetime import UTC, datetime
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from . import beamsearch as bs
from . import lm_eval as le
from .data import DISTANCE_CODE, SwipeSet, select
from .evalset import EVAL_DIR
from .layouts import LAYOUT_NAMES, MAX_KEYS, layout_table, load_all
from .model import EncoderConfig, SwipeEncoder
from .paths import DATA_DIR, RUNS_DIR, TRAINING_DIR

CANDIDATES = 16
MAX_LETTERS = 24
LETTER_FEATS = 14
CAND_FEATS = 6
DEFAULT_ENCODER = TRAINING_DIR / "runs/multilayout-kinematics-pause/20261220T054214Z/best.pt"
MINED_DIR = DATA_DIR / "rerank-rel"
EVAL_SETS = ("swipe1-dev", "swipe1-test", "kasroz", "clearflow")
TRAIN_SOURCES = (
    ("swipe1-train", {"fraction": 0.4}),
    ("swipe5", {"exclude_layouts": ["qwerty", "kasroz", "clearflow"], "languages": ["en"],
                "max_distance": DISTANCE_CODE - 1}),
    ("swipe5", {"layouts": ["qwerty"], "languages": ["en"], "max_distance": DISTANCE_CODE - 1}),
)
RARE_LAYOUT_REPEAT = 10
BETAS = (0.0, 0.15, 0.25, 0.5, 0.75, 1.0, 1.5, 2.0)


def pick_device(name: str | None) -> torch.device:
    if name:
        return torch.device(name)
    if torch.cuda.is_available():
        return torch.device("cuda")
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


def load_encoder(path: Path, device: torch.device) -> SwipeEncoder:
    state = torch.load(path, map_location="cpu", weights_only=False)
    cfg = {k: tuple(v) if isinstance(v, list) else v for k, v in state["model_config"].items()}
    model = SwipeEncoder(EncoderConfig(**cfg))
    model.load_state_dict(state["model"])
    return model.to(device).eval()


def letter_classes(letters: str) -> list[int | None]:
    classes: list[int | None] = [None] * 26
    for slot, ch in enumerate(letters):
        if "a" <= ch <= "z":
            classes[ord(ch) - 97] = slot
    return classes


def se2_key_pitch(keys: np.ndarray, mask: np.ndarray) -> float:
    """Mean nearest-neighbor Euclidean key distance among active key centres."""
    pts = keys[mask, :2].astype(np.float64)
    n = len(pts)
    if n < 2:
        return 0.10
    diff = pts[:, None, :] - pts[None, :, :]
    dist = np.sqrt((diff * diff).sum(axis=-1))
    np.fill_diagonal(dist, np.inf)
    nn_dist = dist.min(axis=1)
    valid = nn_dist[np.isfinite(nn_dist)]
    return float(max(valid.mean(), 1e-4)) if len(valid) else 0.10


def forced_ctc_viterbi(lp: np.ndarray, slots: list[int], blank: int = MAX_KEYS) -> tuple[list[tuple[int, int, int]], float]:
    """Exact forced-Viterbi CTC alignment for `slots` over `lp [T, K+1]`.

    Returns `([(start_t, end_t, peak_t), ...], total_lp)` with one span per letter in `slots`.
    If the minimum required CTC length exceeds `T`, returns uniform fallback spans and `-30.0`.
    """
    t_len = lp.shape[0]
    l_len = len(slots)
    if l_len == 0:
        return [], -30.0
    repeats = sum(1 for i in range(1, l_len) if slots[i] == slots[i - 1])
    if l_len + repeats > t_len:
        spans = []
        for i in range(l_len):
            s_t = min(t_len - 1, (i * t_len) // l_len)
            e_t = min(t_len - 1, max(s_t, ((i + 1) * t_len) // l_len - 1))
            seg = lp[s_t : e_t + 1, slots[i]]
            p_t = s_t + int(np.argmax(seg))
            spans.append((s_t, e_t, p_t))
        return spans, -30.0

    # Extended CTC state sequence: [blank, c0, blank, c1, ..., c_{L-1}, blank]
    s_len = 2 * l_len + 1
    ext = np.empty(s_len, dtype=np.int32)
    ext[0::2] = blank
    ext[1::2] = slots
    can_skip = np.zeros(s_len, dtype=bool)
    for idx in range(3, s_len, 2):
        if ext[idx] != ext[idx - 2]:
            can_skip[idx] = True

    emit = lp[:, ext].astype(np.float64)  # [T, S]
    neg_inf = -1e18
    dp = np.full((t_len, s_len), neg_inf, dtype=np.float64)
    back = np.zeros((t_len, s_len), dtype=np.int32)
    dp[0, 0] = emit[0, 0]
    dp[0, 1] = emit[0, 1]

    for t in range(1, t_len):
        prev = dp[t - 1]
        best_val = prev.copy()
        best_src = np.arange(s_len, dtype=np.int32)

        stay_prev = np.full(s_len, neg_inf, dtype=np.float64)
        stay_prev[1:] = prev[:-1]
        better = stay_prev > best_val
        best_val[better] = stay_prev[better]
        best_src[better] = np.arange(s_len, dtype=np.int32)[better] - 1

        skip_prev = np.full(s_len, neg_inf, dtype=np.float64)
        skip_prev[2:] = np.where(can_skip[2:], prev[:-2], neg_inf)
        better2 = skip_prev > best_val
        best_val[better2] = skip_prev[better2]
        best_src[better2] = np.arange(s_len, dtype=np.int32)[better2] - 2

        dp[t] = best_val + emit[t]
        back[t] = best_src

    last_s = s_len - 1 if dp[t_len - 1, s_len - 1] >= dp[t_len - 1, s_len - 2] else s_len - 2
    total_lp = float(dp[t_len - 1, last_s])
    path = np.empty(t_len, dtype=np.int32)
    cur = last_s
    for t in range(t_len - 1, -1, -1):
        path[t] = cur
        if t > 0:
            cur = int(back[t, cur])

    spans = []
    for i in range(l_len):
        state_idx = 2 * i + 1
        frames = np.flatnonzero(path == state_idx)
        if len(frames) == 0:
            # Should not happen on valid Viterbi paths; guard cleanly.
            s_t = min(t_len - 1, (i * t_len) // l_len)
            spans.append((s_t, s_t, s_t))
        else:
            s_t, e_t = int(frames[0]), int(frames[-1])
            p_t = int(frames[int(np.argmax(lp[frames, slots[i]]))])
            spans.append((s_t, e_t, p_t))
    return spans, total_lp


def _path_kinematics(points_2x64: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Returns xy [64, 2], rel_speed [64], cos_turn [64] (strictly SE(2)-invariant)."""
    xy = points_2x64.T.astype(np.float64)  # [64, 2]
    diff = np.diff(xy, axis=0, prepend=xy[:1])
    diff[0] = diff[1] if len(diff) > 1 else 0.0
    step_len = np.sqrt((diff * diff).sum(axis=-1))
    mean_speed = max(float(step_len.mean()), 1e-6)
    rel_speed = np.clip(step_len / mean_speed, 0.0, 10.0)
    unit = diff / np.maximum(step_len[:, None], 1e-8)
    cos_turn = np.ones(len(xy), dtype=np.float64)
    if len(xy) > 1:
        cos_turn[1:] = np.clip((unit[1:] * unit[:-1]).sum(axis=-1), -1.0, 1.0)
    return xy, rel_speed, cos_turn


def _candidate_letter_features(
    word: str,
    lp: np.ndarray,
    xy: np.ndarray,
    rel_speed: np.ndarray,
    cos_turn: np.ndarray,
    keys_xy: np.ndarray,
    mask: np.ndarray,
    cls_map: list[int | None],
    pitch: float,
) -> tuple[np.ndarray, np.ndarray, float]:
    """Strictly SE(2)-invariant & key-permutation-invariant features for one candidate word."""
    feats = np.zeros((MAX_LETTERS, LETTER_FEATS), dtype=np.float32)
    lmask = np.zeros(MAX_LETTERS, dtype=bool)
    slots = [cls_map[ord(ch) - 97] for ch in word[:MAX_LETTERS] if "a" <= ch <= "z"]
    slots = [s for s in slots if s is not None]
    if not slots:
        return feats, lmask, -30.0

    t_len = lp.shape[0]
    spans, total_lp = forced_ctc_viterbi(lp, slots, blank=MAX_KEYS)
    active_key_indices = np.flatnonzero(mask)
    peaks_xy = [xy[min(xy.shape[0] - 1, 2 * p_t + 1)] for _, _, p_t in spans]
    l_len = len(slots)

    for i, slot in enumerate(slots):
        s_t, e_t, p_t = spans[i]
        span_lps = lp[s_t : e_t + 1, slot]
        peak_lp = float(lp[p_t, slot])
        mean_span_lp = float(span_lps.mean())
        span_frac = float(e_t - s_t + 1) / float(t_len)
        blank_lp = float(lp[p_t, MAX_KEYS])

        other_best = -1e4
        for other in active_key_indices:
            if other != slot:
                val = float(lp[p_t, other])
                if val > other_best:
                    other_best = val
        margin = peak_lp - (other_best if other_best > -1e3 else peak_lp)
        is_double = 1.0 if (i > 0 and slots[i] == slots[i - 1]) else 0.0

        k_cur = keys_xy[slot]
        p_start = xy[min(xy.shape[0] - 1, 2 * s_t)]
        p_peak = peaks_xy[i]
        p_end = xy[min(xy.shape[0] - 1, 2 * e_t + 1)]

        d_start = float(np.linalg.norm(p_start - k_cur)) / pitch
        d_peak = float(np.linalg.norm(p_peak - k_cur)) / pitch
        d_end = float(np.linalg.norm(p_end - k_cur)) / pitch

        # Forward key chord (backward chord for final letter).
        chord = np.zeros(2, dtype=np.float64)
        if i + 1 < l_len:
            chord = keys_xy[slots[i + 1]] - k_cur
        elif i > 0:
            chord = k_cur - keys_xy[slots[i - 1]]
        chord_norm = float(np.linalg.norm(chord))
        delta = p_peak - k_cur
        if chord_norm > 1e-6:
            ux, uy = chord[0] / chord_norm, chord[1] / chord_norm
            d_par = (delta[0] * ux + delta[1] * uy) / pitch
            d_perp = (delta[0] * (-uy) + delta[1] * ux) / pitch
        else:
            d_par, d_perp = 0.0, 0.0

        pt_idx = min(xy.shape[0] - 1, 2 * p_t + 1)
        seg_cos = 0.0
        if i + 1 < l_len:
            k_vec = keys_xy[slots[i + 1]] - k_cur
            p_vec = peaks_xy[i + 1] - p_peak
            kn = float(np.linalg.norm(k_vec))
            pn = float(np.linalg.norm(p_vec))
            if kn > 1e-6 and pn > 1e-6:
                seg_cos = float(np.dot(k_vec, p_vec) / (kn * pn))
        elif i > 0:
            k_vec = k_cur - keys_xy[slots[i - 1]]
            p_vec = p_peak - peaks_xy[i - 1]
            kn = float(np.linalg.norm(k_vec))
            pn = float(np.linalg.norm(p_vec))
            if kn > 1e-6 and pn > 1e-6:
                seg_cos = float(np.dot(k_vec, p_vec) / (kn * pn))

        feats[i] = [
            np.clip(peak_lp, -20.0, 0.0) / 10.0,
            np.clip(mean_span_lp, -20.0, 0.0) / 10.0,
            span_frac,
            np.clip(blank_lp, -20.0, 0.0) / 10.0,
            np.clip(margin, -20.0, 20.0) / 10.0,
            is_double,
            np.clip(d_start, 0.0, 10.0),
            np.clip(d_peak, 0.0, 10.0),
            np.clip(d_end, 0.0, 10.0),
            np.clip(d_par, -10.0, 10.0),
            np.clip(d_perp, -10.0, 10.0),
            rel_speed[pt_idx],
            cos_turn[pt_idx],
            np.clip(seg_cos, -1.0, 1.0),
        ]
        lmask[i] = True
    return feats, lmask, total_lp


def extract_candidate_features(
    cands: list[tuple[str, float, float | None]],
    lp: np.ndarray,
    points_2x64: np.ndarray,
    keys: np.ndarray,
    mask: np.ndarray,
    cls_map: list[int | None],
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Extracts `(letter_feats [C, L, 14], letter_mask [C, L], cand_feats [C, 6], present [C])`."""
    l_feats = np.zeros((CANDIDATES, MAX_LETTERS, LETTER_FEATS), dtype=np.float32)
    l_mask = np.zeros((CANDIDATES, MAX_LETTERS), dtype=bool)
    c_feats = np.zeros((CANDIDATES, CAND_FEATS), dtype=np.float32)
    present = np.zeros(CANDIDATES, dtype=bool)
    if not cands:
        return l_feats, l_mask, c_feats, present

    keys_xy = keys[:, :2].astype(np.float64)
    pitch = se2_key_pitch(keys_xy, mask)
    xy, rel_speed, cos_turn = _path_kinematics(points_2x64)

    n = min(len(cands), CANDIDATES)
    best_beam = cands[0][1]
    lm_vals = [c[2] for c in cands[:n] if c[2] is not None]
    best_lm = max(lm_vals) if lm_vals else 0.0
    viterbi_totals = np.full(n, -30.0, dtype=np.float64)

    for j in range(n):
        word = cands[j][0]
        lf, lm, v_lp = _candidate_letter_features(word, lp, xy, rel_speed, cos_turn, keys_xy, mask, cls_map, pitch)
        l_feats[j] = lf
        l_mask[j] = lm
        viterbi_totals[j] = v_lp
        present[j] = True

    best_vit = float(viterbi_totals.max())
    for j in range(n):
        word, beam_score, lm_lp = cands[j]
        c_feats[j] = [
            max(beam_score - best_beam, -30.0) / 10.0,
            (max(lm_lp - best_lm, -30.0) / 10.0) if lm_lp is not None else 0.0,
            1.0 if lm_lp is not None else 0.0,
            j / float(CANDIDATES),
            min(len(word), MAX_LETTERS) / 16.0,
            max(float(viterbi_totals[j]) - best_vit, -30.0) / 10.0,
        ]
    return l_feats, l_mask, c_feats, present


class RelativeReranker(nn.Module):
    """Strictly layout-invariant candidate reranker over per-letter alignment/geometry tokens."""

    def __init__(self, letter_dim: int = LETTER_FEATS, cand_dim: int = CAND_FEATS,
                 width: int = 96, layers: int = 2, heads: int = 4, ffn: int = 256, dropout: float = 0.1):
        super().__init__()
        self.letter_in = nn.Linear(letter_dim, width)
        self.pos = nn.Embedding(MAX_LETTERS, width)
        enc_layer = nn.TransformerEncoderLayer(
            d_model=width, nhead=heads, dim_feedforward=ffn, dropout=dropout,
            activation="gelu", batch_first=True, norm_first=True,
        )
        self.encoder = nn.TransformerEncoder(enc_layer, num_layers=layers)
        self.cand_in = nn.Linear(cand_dim, width)
        self.head = nn.Sequential(
            nn.Linear(3 * width, width),
            nn.GELU(),
            nn.Dropout(dropout),
            nn.Linear(width, 1),
        )

    def forward(
        self,
        letter_feats: torch.Tensor,  # [B, C, L, 14]
        letter_mask: torch.Tensor,   # [B, C, L] bool
        cand_feats: torch.Tensor,    # [B, C, 6]
    ) -> torch.Tensor:               # [B, C]
        b, c, l_len, _ = letter_feats.shape
        flat_x = self.letter_in(letter_feats.reshape(b * c, l_len, -1)) + self.pos.weight[:l_len]
        flat_mask = letter_mask.reshape(b * c, l_len)
        # Guard empty padded candidates against all-True padding mask NaNs in attention.
        safe_mask = flat_mask.clone()
        empty = ~safe_mask.any(dim=1)
        if empty.any():
            safe_mask[empty, 0] = True
        h = self.encoder(flat_x, src_key_padding_mask=~safe_mask)
        w = flat_mask.unsqueeze(-1).to(h.dtype)
        mean_pool = (h * w).sum(dim=1) / w.sum(dim=1).clamp(min=1.0)
        max_pool = h.masked_fill(~flat_mask.unsqueeze(-1), -1e4).amax(dim=1)
        max_pool = torch.where(empty.unsqueeze(-1), torch.zeros_like(max_pool), max_pool)
        cand_h = self.cand_in(cand_feats.reshape(b * c, -1))
        return self.head(torch.cat([mean_pool, max_pool, cand_h], dim=-1)).view(b, c)


# MARK: - Mining


_W: dict = {}


def _init_mine(lexicon: Path, ngram: Path | None, extra: list[str], centres: list | None):
    bs._init(lexicon, extra, ngram, centres)


def _mine_one(job):
    lp, pts, keys, mask, cls_map, context, alpha, swift_parity = job
    p = dict(bs.ENCODER_ONLY)
    p["uses_lookahead"] = swift_parity
    cands = bs.search(bs._W["main"], lp, cls_map, p)
    if bs._W["extra"] is not None:
        cands += bs.search(bs._W["extra"], lp, cls_map, p)
    cands.sort(key=lambda c: c[4], reverse=True)
    cands = cands[: bs.SEARCH_LIMIT]
    if swift_parity:
        centres: list[tuple[float, float] | None] = [None] * 26
        for ch_idx, slot in enumerate(cls_map):
            if slot is not None and mask[slot]:
                centres[ch_idx] = (float(keys[slot, 0]), float(keys[slot, 1]))
        geom = bs.SwipeTemplateGeometry(centres)
        cands = geom.score_candidates(pts, cands)

    scored: list[tuple[str, float, float | None]] = []
    if bs._W["ngram"] is not None and context is not None:
        ng = bs._W["ngram"]
        ctx = ng.context(context)
        for s, _, _, _, score in cands:
            if len(ctx) == 3:
                lm = ng.score(s, ctx[1], ctx[2], ctx[0])
            else:
                lm = ng.score(s, ctx[0], ctx[1])
            scored.append((s, float(score + alpha * max(lm, -14.0)), float(lm)))
        scored.sort(key=lambda c: c[1], reverse=True)
    else:
        scored = [(s, float(score), None) for s, _, _, _, score in cands]

    out: list[tuple[str, float, float | None]] = []
    seen = set()
    for spelling, score, lm in scored:
        k = bs.key(spelling)
        if k and k not in seen:
            seen.add(k)
            out.append((k, score, lm))
        if len(out) == CANDIDATES:
            break
    lf, lm, cf, present = extract_candidate_features(out, lp, pts, keys, mask, cls_map)
    return out, lf, lm, cf, present


@torch.no_grad()
def emit_batch(encoder: SwipeEncoder, points: np.ndarray, keys: np.ndarray, mask: np.ndarray, device: torch.device) -> np.ndarray:
    out = []
    for start in range(0, len(points), 4096):
        p = torch.from_numpy(points[start : start + 4096]).to(device)
        n = len(p)
        k = torch.from_numpy(keys[start : start + n, :, :2]).to(device)
        m = torch.from_numpy(mask[start : start + n]).to(device)
        out.append(encoder(p, k, m).float().cpu().numpy())
    return np.concatenate(out)


def cmd_mine(args: argparse.Namespace) -> None:
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    layouts = load_all()
    table, kmask = layout_table(layouts)
    classes = [letter_classes(layouts[name].letters) for name in LAYOUT_NAMES]
    start = time.time()
    all_lf, all_lm, all_cf, all_pres, all_lay, all_target = [], [], [], [], [], []
    all_usable = []
    for source, spec in TRAIN_SOURCES:
        if source == "swipe1-train":
            spec = spec | {"fraction": args.fraction}
        data = select(SwipeSet.load(source), spec, seed=args.seed)
        if args.limit:
            data = data.subset(np.arange(min(args.limit, len(data))))
        points = data.points.transpose(0, 2, 1).astype(np.float32)
        lay = data.layout.astype(np.int64)
        lps = emit_batch(encoder, points, table[lay], kmask[lay], device)
        labels, lengths = data.padded_labels()
        words = ["".join(layouts[LAYOUT_NAMES[l]].letters[k] for k in row[:n]) for row, n, l in zip(labels, lengths, lay)]
        contexts = data.contexts()
        ctx = [bs.context_words(t) for t in contexts] if contexts is not None else [None] * len(data)
        jobs = (
            (lps[i], points[i], table[lay[i]], kmask[lay[i]], classes[lay[i]], ctx[i], args.alpha, True)
            for i in range(len(data))
        )
        with mp.Pool(args.workers, initializer=_init_mine, initargs=(bs.LEXICON, args.ngram, [], None)) as pool:
            res = pool.map(_mine_one, jobs, chunksize=64)
        cand_lists = [r[0] for r in res]
        targets = np.array([
            next((j for j, c in enumerate(cl) if c[0] == w), -1) for cl, w in zip(cand_lists, words)
        ], dtype=np.int16)
        found = float((targets >= 0).mean())
        print(f"{source} {spec}: {len(data):,} swipes, true word in top-{CANDIDATES} {found:.2%}", flush=True)
        all_lf.append(np.stack([r[1] for r in res]))
        all_lm.append(np.stack([r[2] for r in res]))
        all_cf.append(np.stack([r[3] for r in res]))
        all_pres.append(np.stack([r[4] for r in res]))
        all_lay.append(lay)
        all_target.append(targets)
        all_usable.append(targets >= 0)

    MINED_DIR.mkdir(parents=True, exist_ok=True)
    out = MINED_DIR / "train-rel.npz"
    np.savez(
        out,
        letter_feats=np.concatenate(all_lf),
        letter_mask=np.concatenate(all_lm),
        cand_feats=np.concatenate(all_cf),
        present=np.concatenate(all_pres),
        layout=np.concatenate(all_lay),
        targets=np.concatenate(all_target),
    )
    total_n = int(sum(len(a) for a in all_target))
    usable_n = int(sum(int(a.sum()) for a in all_usable))
    print(f"wrote {out} ({total_n:,} total, {usable_n:,} usable) in {time.time() - start:.0f} s", flush=True)


def cmd_mine_eval(args: argparse.Namespace) -> None:
    device = pick_device(args.device)
    encoder = load_encoder(args.encoder, device)
    main_trie = bs.Trie.load(bs.LEXICON)
    MINED_DIR.mkdir(parents=True, exist_ok=True)
    for name in args.sets:
        folder = EVAL_DIR / name
        meta = json.loads((folder / "meta.json").read_text())
        count = min(meta["count"], args.limit or meta["count"])
        points = np.fromfile(folder / "points.f32", dtype="<f4")[: count * 128].reshape(count, 2, 64)
        keys = np.fromfile(folder / "keys.f32", dtype="<f4").reshape(MAX_KEYS, 2)
        kmask = np.fromfile(folder / "mask.u8", dtype=np.uint8).astype(bool)
        keys4 = np.zeros((MAX_KEYS, 4), dtype=np.float32)
        keys4[:, :2] = keys
        lps = emit_batch(
            encoder, points,
            np.broadcast_to(keys4, (count, MAX_KEYS, 4)).copy(),
            np.broadcast_to(kmask, (count, MAX_KEYS)).copy(),
            device,
        )
        words = (folder / "words.txt").read_text().split("\n")[:count]
        contexts = [bs.context_words(t) for t in (folder / "context.txt").read_text().split("\n")[:count]]
        cls_map = letter_classes(meta["letters"])
        missing = sorted({w for w in words if not main_trie.has(w)})
        jobs = (
            (lps[i], points[i], keys4, kmask, cls_map, contexts[i], args.alpha, True)
            for i in range(count)
        )
        with mp.Pool(args.workers, initializer=_init_mine, initargs=(bs.LEXICON, args.ngram, missing, None)) as pool:
            res = pool.map(_mine_one, jobs, chunksize=64)
        cand_lists = [r[0] for r in res]
        norm_words = [bs.key(w) or w for w in words]
        targets = np.array([
            next((j for j, c in enumerate(cl) if c[0] == w), -1) for cl, w in zip(cand_lists, norm_words)
        ], dtype=np.int16)
        base_scores = np.zeros((count, CANDIDATES), dtype=np.float32)
        for i, cl in enumerate(cand_lists):
            for j, c in enumerate(cl):
                base_scores[i, j] = c[1]
        np.savez(
            MINED_DIR / f"eval-{name}.npz",
            letter_feats=np.stack([r[1] for r in res]),
            letter_mask=np.stack([r[2] for r in res]),
            cand_feats=np.stack([r[3] for r in res]),
            present=np.stack([r[4] for r in res]),
            targets=targets,
            base_scores=base_scores,
            candidates=np.array([json.dumps(cl) for cl in cand_lists]),
            contexts=np.array([json.dumps(c) for c in contexts]),
        )
        top1 = float(np.mean([bool(cl) and cl[0][0] == w for cl, w in zip(cand_lists, norm_words)]))
        print(f"{name}: {count:,} swipes, ngram+swift top-1 {100 * top1:.2f} %, "
              f"in top-{CANDIDATES} {100 * (targets >= 0).mean():.2f} %", flush=True)


def compute_blend_scores(data: dict, lm_ckpt: Path, alpha: float = 0.4, weight: float = 0.7) -> np.ndarray:
    """Recompute candidate base scores with `BlendedContextModel` (0.3 ngram + 0.7 neural LM)."""
    scorer = le.Scorer(lm_ckpt)
    cand_lists = [json.loads(str(s)) for s in data["candidates"]]
    contexts = [json.loads(str(s)) for s in data["contexts"]]
    n = len(cand_lists)
    blend_scores = np.full((n, CANDIDATES), -1e4, dtype=np.float32)
    for i, (cl, ctx) in enumerate(zip(cand_lists, contexts)):
        for j, (word, total_score, ng_lm) in enumerate(cl):
            if ng_lm is None:
                blend_scores[i, j] = total_score
                continue
            ng_clamped = max(ng_lm, le.FLOOR)
            base_no_lm = total_score - alpha * ng_clamped
            nn_lp = scorer.score(ctx, word) if ctx else None
            b_lm = le.blend(ng_clamped, nn_lp, weight)
            blend_scores[i, j] = float(base_no_lm + alpha * b_lm)
    return blend_scores


@torch.no_grad()
def score_eval(model: RelativeReranker, data: dict, device: torch.device) -> np.ndarray:
    model.eval()
    lf = data["letter_feats"]
    lm = data["letter_mask"]
    cf = data["cand_feats"]
    out = []
    for start in range(0, len(lf), 512):
        sl = slice(start, min(start + 512, len(lf)))
        s = model(
            torch.from_numpy(lf[sl]).to(device),
            torch.from_numpy(lm[sl]).to(device),
            torch.from_numpy(cf[sl]).to(device),
        )
        out.append(s.float().cpu().numpy())
    return np.concatenate(out)


def top_k_acc(base: np.ndarray, rerank: np.ndarray, present: np.ndarray, targets: np.ndarray, beta: float, k: int = 1) -> float:
    combined = np.where(present, base + beta * rerank, -1e9)
    order = np.argsort(-combined, axis=1)[:, :k]
    valid = targets >= 0
    hits = ((order == targets[:, None]) & valid[:, None]).any(axis=1)
    return 100.0 * float(hits.mean())


def cmd_train(args: argparse.Namespace) -> None:
    device = pick_device(args.device)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    train_npz = np.load(MINED_DIR / args.mined, allow_pickle=False)
    targets = train_npz["targets"]
    usable = np.flatnonzero(targets >= 0)
    lay_all = train_npz["layout"]
    rare = usable[lay_all[usable] != LAYOUT_NAMES.index("qwerty")]
    pool = np.concatenate([usable] + [rare] * (RARE_LAYOUT_REPEAT - 1))

    lf_t = torch.from_numpy(train_npz["letter_feats"])
    lm_t = torch.from_numpy(train_npz["letter_mask"])
    cf_t = torch.from_numpy(train_npz["cand_feats"])
    pr_t = torch.from_numpy(train_npz["present"])
    tg_t = torch.from_numpy(targets.astype(np.int64))

    model = RelativeReranker(width=args.width, layers=args.layers, heads=args.heads, ffn=args.ffn, dropout=args.dropout).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    steps = args.epochs * max(1, len(pool) // args.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=args.lr, total_steps=steps, pct_start=0.05)

    dev_npz = dict(np.load(MINED_DIR / "eval-swipe1-dev.npz", allow_pickle=False))
    dev_blend = compute_blend_scores(dev_npz, args.lm, alpha=args.alpha) if args.lm else None

    stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    run_dir = RUNS_DIR / "rerank-rel" / stamp
    run_dir.mkdir(parents=True, exist_ok=True)
    n_params = sum(p.numel() for p in model.parameters())
    log = {
        "args": {k: str(v) for k, v in vars(args).items()},
        "parameters": n_params,
        "usable": int(len(usable)),
        "rare_swipes": int(len(rare)),
        "epochs": [],
    }
    print(f"rerank_rel: {n_params:,} params, {len(usable):,} usable ({len(rare):,} non-QWERTY x{RARE_LAYOUT_REPEAT}), "
          f"{steps:,} steps on {device}", flush=True)

    rng = np.random.default_rng(args.seed)
    best_dev, best_beta, best_epoch = -1.0, 0.0, -1
    for epoch in range(args.epochs):
        model.train()
        order = rng.permutation(pool)
        loss_sum, count = 0.0, 0
        t0 = time.time()
        for start in range(0, len(order) - args.batch + 1, args.batch):
            idx = torch.from_numpy(order[start : start + args.batch])
            scores = model(lf_t[idx].to(device), lm_t[idx].to(device), cf_t[idx].to(device))
            scores = scores.masked_fill(~pr_t[idx].to(device), -1e4)
            loss = F.cross_entropy(scores, tg_t[idx].to(device))
            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            loss_sum += float(loss) * len(idx)
            count += len(idx)

        dev_rr = score_eval(model, dev_npz, device)
        ngram_grid = {str(b): round(top_k_acc(dev_npz["base_scores"], dev_rr, dev_npz["present"], dev_npz["targets"], b, 1), 3) for b in BETAS}
        blend_grid = (
            {str(b): round(top_k_acc(dev_blend, dev_rr, dev_npz["present"], dev_npz["targets"], b, 1), 3) for b in BETAS}
            if dev_blend is not None else None
        )
        pick_grid = blend_grid if blend_grid is not None else ngram_grid
        ep_best_beta = float(max(pick_grid, key=pick_grid.get))
        ep_best_score = pick_grid[str(ep_best_beta)]
        rec = {
            "epoch": epoch + 1,
            "loss": round(loss_sum / max(count, 1), 4),
            "seconds": round(time.time() - t0, 1),
            "dev_ngram_top1": ngram_grid,
            "dev_blend_top1": blend_grid,
            "best_beta": ep_best_beta,
            "best_score": ep_best_score,
        }
        log["epochs"].append(rec)
        print(f"epoch {epoch + 1}: loss {rec['loss']:.4f} ({rec['seconds']}s) best_beta={ep_best_beta} "
              f"dev_top1={ep_best_score:.3f}% (base={pick_grid['0.0']:.3f}%)", flush=True)
        if ep_best_score > best_dev:
            best_dev, best_beta, best_epoch = ep_best_score, ep_best_beta, epoch + 1
            torch.save({"model": model.state_dict(), "beta": best_beta, "epoch": best_epoch,
                        "width": args.width, "layers": args.layers, "heads": args.heads, "ffn": args.ffn}, run_dir / "best.pt")
        (run_dir / "log.json").write_text(json.dumps(log, indent=1) + "\n")

    ckpt = torch.load(run_dir / "best.pt", map_location=device, weights_only=False)
    model.load_state_dict(ckpt["model"])
    beta = float(ckpt["beta"])
    print(f"\n=== Held-out test evaluation (epoch {ckpt['epoch']}, beta={beta}) ===", flush=True)
    log["tests"] = {}
    for name in EVAL_SETS:
        eval_npz = dict(np.load(MINED_DIR / f"eval-{name}.npz", allow_pickle=False))
        rr = score_eval(model, eval_npz, device)
        row = {
            "ngram_top1_before": round(top_k_acc(eval_npz["base_scores"], rr, eval_npz["present"], eval_npz["targets"], 0.0, 1), 3),
            "ngram_top1_after": round(top_k_acc(eval_npz["base_scores"], rr, eval_npz["present"], eval_npz["targets"], beta, 1), 3),
        }
        if args.lm:
            b_scores = dev_blend if name == "swipe1-dev" else compute_blend_scores(eval_npz, args.lm, alpha=args.alpha)
            row["blend_top1_before"] = round(top_k_acc(b_scores, rr, eval_npz["present"], eval_npz["targets"], 0.0, 1), 3)
            row["blend_top1_after"] = round(top_k_acc(b_scores, rr, eval_npz["present"], eval_npz["targets"], beta, 1), 3)
            c0 = (np.argsort(-np.where(eval_npz["present"], b_scores, -1e9), axis=1)[:, 0] == eval_npz["targets"]) & (eval_npz["targets"] >= 0)
            c1 = (np.argsort(-np.where(eval_npz["present"], b_scores + beta * rr, -1e9), axis=1)[:, 0] == eval_npz["targets"]) & (eval_npz["targets"] >= 0)
            wins = int((c1 & ~c0).sum())
            losses = int((~c1 & c0).sum())
            row["mcnemar_wins"] = wins
            row["mcnemar_losses"] = losses
            row["mcnemar_p"] = bs.mcnemar_exact(wins, losses)
        log["tests"][name] = row
        print(f"  {name}: {json.dumps(row)}", flush=True)
    (run_dir / "log.json").write_text(json.dumps(log, indent=1) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("mine", "mine-eval", "train"):
        p = sub.add_parser(name)
        p.add_argument("--encoder", type=Path, default=DEFAULT_ENCODER)
        p.add_argument("--device")
        p.add_argument("--workers", type=int, default=mp.cpu_count())
        p.add_argument("--alpha", type=float, default=0.4)
    for name in ("mine", "mine-eval"):
        sub.choices[name].add_argument("--ngram", type=Path, required=True)
    sub.choices["mine"].add_argument("--seed", type=int, default=0)
    sub.choices["mine"].add_argument("--fraction", type=float, default=0.4)
    sub.choices["mine"].add_argument("--limit", type=int)
    sub.choices["mine-eval"].add_argument("--sets", nargs="*", default=list(EVAL_SETS))
    sub.choices["mine-eval"].add_argument("--limit", type=int)
    t = sub.choices["train"]
    t.add_argument("--mined", default="train-rel.npz")
    t.add_argument("--lm", type=Path, help="optional ContextLM checkpoint for blend 0.7 eval")
    t.add_argument("--epochs", type=int, default=10)
    t.add_argument("--batch", type=int, default=256)
    t.add_argument("--lr", type=float, default=1e-3)
    t.add_argument("--width", type=int, default=96)
    t.add_argument("--layers", type=int, default=2)
    t.add_argument("--heads", type=int, default=4)
    t.add_argument("--ffn", type=int, default=256)
    t.add_argument("--dropout", type=float, default=0.1)
    t.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    {"mine": cmd_mine, "mine-eval": cmd_mine_eval, "train": cmd_train}[args.cmd](args)


if __name__ == "__main__":
    main()
