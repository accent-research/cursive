import torch

from cursive_train.layouts import MAX_KEYS
from cursive_train.lm_data import classify_unk
from cursive_train.lm_model import BOS, UNKNOWN, UNK_CAP, UNK_ED, UNK_ING, UNK_LY, UNK_NUM, UNK_S, ContextLM
from cursive_train.model import AuxSpectralAED, EncoderConfig, Features, SwipeEncoder, layout_pitch, parameter_count


def test_shapes_and_initial_gate():
    model = SwipeEncoder().eval()
    mask = torch.zeros(3, MAX_KEYS, dtype=torch.bool)
    mask[:, :26] = True
    out = model(torch.rand(3, 2, 64), torch.rand(3, MAX_KEYS, 2), mask)
    assert out.shape == (3, 32, MAX_KEYS + 1)
    probs = out.exp()
    torch.testing.assert_close(probs.sum(-1), torch.ones(3, 32))
    # zero-initialised heads: λ = 0.5, uniform over the 26 real keys, nothing on padding
    torch.testing.assert_close(probs[..., -1], torch.full((3, 32), 0.5))
    torch.testing.assert_close(probs[..., 0], torch.full((3, 32), 0.5 / 26))
    assert probs[..., 26:MAX_KEYS].max() < 1e-6


def test_futo_sized():
    assert 600_000 < parameter_count(SwipeEncoder()) < 680_000


def test_features_on_a_line():
    t = torch.linspace(0, 1, 64)
    path = torch.stack([t, 0.5 * t]).unsqueeze(0)
    f = Features()(path)[0]
    torch.testing.assert_close(f[0, 3:-3], t[3:-3], atol=1e-5, rtol=0)  # smoothed x
    torch.testing.assert_close(f[2, 3:-3], torch.full((58,), 1 / 63), atol=1e-5, rtol=0)  # dx per step
    assert f[4, 3:-3].abs().max() < 1e-5  # no acceleration
    assert f[7].abs().max() < 1e-4  # no curvature


def test_dwell_sincos_features_and_encoder():
    t = torch.linspace(0, 1, 64)
    line = torch.stack([t, 0.5 * t]).unsqueeze(0)
    feats = Features("dwell_sincos")
    f = feats(line)[0]
    assert f.shape == (11, 64)
    # Continuous straight line: cos_turn ~ 1, sin_turn ~ 0
    torch.testing.assert_close(f[7, 4:-4], torch.ones(56), atol=1e-4, rtol=0)
    assert f[8, 4:-4].abs().max() < 1e-4

    # Continuity across ±π sharp reversal (where wrapped atan2 jumps by ~2π)
    rev_x = torch.cat([torch.linspace(0.2, 0.7, 32), torch.linspace(0.7, 0.2, 32)])
    y_up = torch.cat([torch.full((32,), 0.5), torch.linspace(0.5, 0.5005, 32)])
    y_dn = torch.cat([torch.full((32,), 0.5), torch.linspace(0.5, 0.4995, 32)])
    f_up = feats(torch.stack([rev_x, y_up]).unsqueeze(0))
    f_dn = feats(torch.stack([rev_x, y_dn]).unsqueeze(0))
    assert (f_up - f_dn).abs().max() < 0.05

    # Stationary dwell in the middle raises both rel_dwell (ch 9) and spatial_density (ch 10)
    dwell_x = torch.cat([torch.linspace(0.1, 0.5, 20), torch.full((24,), 0.5), torch.linspace(0.5, 0.9, 20)])
    fd = feats(torch.stack([dwell_x, torch.full((64,), 0.5)]).unsqueeze(0))[0]
    assert fd[9, 32] > fd[9, 10]
    assert fd[10, 32] > fd[10, 10]

    model = SwipeEncoder(EncoderConfig(kinematics="dwell_sincos")).eval()
    mask = torch.zeros(2, MAX_KEYS, dtype=torch.bool)
    mask[:, :26] = True
    out = model(torch.rand(2, 2, 64), torch.rand(2, MAX_KEYS, 2), mask)
    assert out.shape == (2, 32, MAX_KEYS + 1)
    torch.testing.assert_close(out.exp().sum(-1), torch.ones(2, 32))


def test_morph_unk_classification_and_lm():
    assert classify_unk("1234", is_sentence_start=True) == UNK_NUM
    assert classify_unk("splorbing") == UNK_ING
    assert classify_unk("yeeted") == UNK_ED
    assert classify_unk("snarkily") == UNK_LY
    assert classify_unk("Kaitlyn", is_sentence_start=False) == UNK_CAP
    assert classify_unk("Kaitlyn", is_sentence_start=True) == UNKNOWN
    assert classify_unk("NASA", is_sentence_start=True) == UNK_CAP
    assert classify_unk("quokkas") == UNK_S
    assert classify_unk("frobnicate") == UNKNOWN

    lm = ContextLM(vocab=64, dim=32, layers=1, heads=4, context=8, n_specials=9).eval()
    tokens = torch.tensor([[0, 0, BOS, UNK_CAP, 12, UNK_ING, 20, 30]], dtype=torch.long)
    word_lp = lm.keyboard_log_probs(tokens, end_token=False)
    assert word_lp[:, :9].exp().max() < 1e-3
    torch.testing.assert_close(word_lp[:, 9:].exp().sum(-1), torch.ones(1), atol=1e-3, rtol=0)

    end_lp = lm.keyboard_log_probs(tokens, end_token=True)
    assert end_lp[:, 0].exp().item() < 1e-3
    assert end_lp[:, 2:9].exp().max() < 1e-3
    assert end_lp[:, BOS].item() > -10.0


def _grid_keys(cols: int, rows: int) -> tuple[torch.Tensor, torch.Tensor]:
    xs = torch.linspace(0.5 / cols, 1.0 - 0.5 / cols, cols)
    ys = torch.linspace(0.5 / rows, 1.0 - 0.5 / rows, rows)
    pts = [[float(x), float(y)] for y in ys for x in xs]
    keys = torch.zeros(1, MAX_KEYS, 2)
    mask = torch.zeros(1, MAX_KEYS, dtype=torch.bool)
    keys[0, : len(pts)] = torch.tensor(pts)
    mask[0, : len(pts)] = True
    return keys, mask


def test_layout_pitch_estimation():
    q_keys, q_mask = _grid_keys(10, 3)
    qx, qy = layout_pitch(q_keys, q_mask)
    torch.testing.assert_close(qx, torch.tensor([[0.10]]), atol=1e-4, rtol=0)
    torch.testing.assert_close(qy, torch.tensor([[1.0 / 3.0]]), atol=1e-4, rtol=0)

    g_keys, g_mask = _grid_keys(6, 5)
    gx, gy = layout_pitch(g_keys, g_mask)
    torch.testing.assert_close(gx, torch.tensor([[1.0 / 6.0]]), atol=1e-4, rtol=0)
    torch.testing.assert_close(gy, torch.tensor([[0.20]]), atol=1e-4, rtol=0)


def test_dwell_sincos_norm_hunting_invariance_and_trace():
    feats = Features("dwell_sincos_norm")
    # Constant-velocity motion across [0.1, 0.9] vs same motion with a 25-frame hunting pause at the start.
    fast_x = torch.linspace(0.1, 0.9, 64)
    fast = torch.stack([fast_x, torch.full((64,), 0.5)]).unsqueeze(0)
    hunt_x = torch.cat([torch.full((25,), 0.1), torch.linspace(0.1, 0.9, 39)])
    hunt = torch.stack([hunt_x, torch.full((64,), 0.5)]).unsqueeze(0)
    f_fast = feats(fast)[0]
    f_hunt = feats(hunt)[0]
    assert f_fast.shape == (11, 64)
    # Moving-frame rel_dwell under contraharmonic ref_speed stays close even with a 25-frame pause.
    assert f_hunt[9, 45].abs() < 0.35

    # Local consecutive dwell gives higher spatial_density than revisiting the same point 40 frames later.
    local_x = torch.cat([torch.linspace(0.1, 0.5, 24), torch.full((16,), 0.5), torch.linspace(0.5, 0.9, 24)])
    revisit_x = torch.cat([
        torch.full((1,), 0.5),
        torch.linspace(0.5, 0.9, 19),
        torch.linspace(0.9, 0.1, 20),
        torch.linspace(0.1, 0.5, 19),
        torch.linspace(0.5, 0.8, 5),
    ])
    f_local = feats(torch.stack([local_x, torch.full((64,), 0.5)]).unsqueeze(0))[0]
    f_revisit = feats(torch.stack([revisit_x, torch.full((64,), 0.5)]).unsqueeze(0))[0]
    assert f_local[10, 32] > f_revisit[10, 0] + 0.25

    model = SwipeEncoder(EncoderConfig(kinematics="dwell_sincos_norm")).eval()
    keys, mask = _grid_keys(10, 3)
    path = torch.rand(1, 2, 64)
    with torch.no_grad():
        traced = torch.jit.trace(model, (path, keys, mask))
        ref = model(path, keys, mask)
        got = traced(path, keys, mask)
    torch.testing.assert_close(got, ref, atol=1e-5, rtol=1e-5)
    assert ref.shape == (1, 32, MAX_KEYS + 1)
    torch.testing.assert_close(ref.exp().sum(-1), torch.ones(1, 32))


def test_pareto_12ch_and_aux_spectral_aed():
    model = SwipeEncoder(EncoderConfig(kinematics="pareto_12ch"))
    keys, mask = _grid_keys(10, 3)
    keys = keys.expand(2, -1, -1)
    mask = mask.expand(2, -1)
    path = torch.rand(2, 2, 64)
    out, gate, hidden = model(path, keys, mask, return_hidden=True)
    assert out.shape == (2, 32, MAX_KEYS + 1)
    assert gate.shape == (2, 32)
    assert hidden.shape == (2, 32, 256)
    torch.testing.assert_close(out.exp().sum(-1), torch.ones(2, 32), atol=1e-4, rtol=0)

    aed = AuxSpectralAED(head_width=256, dct=8)
    labels = torch.zeros(2, 16, dtype=torch.long)
    labels[0, :4] = torch.tensor([0, 4, 11, 14])
    labels[1, :3] = torch.tensor([1, 2, 3])
    lengths = torch.tensor([4, 3], dtype=torch.long)
    loss = aed(hidden, model.basis(keys), mask, labels, lengths)
    assert torch.isfinite(loss) and loss.item() > 0.0
    loss.backward()
    assert model.stem[0].weight.grad is not None
    # Verify SwipeEncoder state_dict stays clean (AED head is strictly training-only).
    assert not any("aed" in name for name in model.state_dict())


def test_sincos_9ch_features_and_trace():
    feats = Features("sincos")
    t = torch.linspace(0, 1, 64)
    line = torch.stack([t, 0.5 * t]).unsqueeze(0)
    f = feats(line)[0]
    assert f.shape == (9, 64)
    torch.testing.assert_close(f[7, 4:-4], torch.ones(56), atol=1e-4, rtol=0)
    torch.testing.assert_close(f[8, 4:-4].abs(), torch.zeros(56), atol=1e-4, rtol=0)

    model = SwipeEncoder(EncoderConfig(kinematics="sincos")).eval()
    keys, mask = _grid_keys(10, 3)
    path = torch.rand(1, 2, 64)
    with torch.no_grad():
        traced = torch.jit.trace(model, (path, keys, mask))
        ref = model(path, keys, mask)
        got = traced(path, keys, mask)
    torch.testing.assert_close(got, ref, atol=1e-5, rtol=1e-5)
    assert ref.shape == (1, 32, MAX_KEYS + 1)
    torch.testing.assert_close(ref.exp().sum(-1), torch.ones(1, 32))


def test_pareto_12ch_and_aux_spectral_aed():
    model = SwipeEncoder(EncoderConfig(kinematics="pareto_12ch"))
    keys, mask = _grid_keys(10, 3)
    keys = keys.expand(2, -1, -1)
    mask = mask.expand(2, -1)
    path = torch.rand(2, 2, 64)
    out, gate, hidden = model(path, keys, mask, return_hidden=True)
    assert out.shape == (2, 32, MAX_KEYS + 1)
    assert gate.shape == (2, 32)
    assert hidden.shape == (2, 32, 256)
    torch.testing.assert_close(out.exp().sum(-1), torch.ones(2, 32), atol=1e-4, rtol=0)

    aed = AuxSpectralAED(head_width=256, dct=8)
    labels = torch.zeros(2, 16, dtype=torch.long)
    labels[0, :4] = torch.tensor([0, 4, 11, 14])
    labels[1, :3] = torch.tensor([1, 2, 3])
    lengths = torch.tensor([4, 3], dtype=torch.long)
    loss = aed(hidden, model.basis(keys), mask, labels, lengths)
    assert torch.isfinite(loss) and loss.item() > 0.0
    loss.backward()
    assert model.stem[0].weight.grad is not None
    # Verify SwipeEncoder state_dict stays clean (AED head is strictly training-only).
    assert not any("aed" in name for name in model.state_dict())
