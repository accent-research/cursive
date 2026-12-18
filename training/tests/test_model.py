import torch

from cursive_train.layouts import MAX_KEYS
from cursive_train.lm_data import classify_unk
from cursive_train.lm_model import BOS, UNKNOWN, UNK_CAP, UNK_ED, UNK_ING, UNK_LY, UNK_NUM, UNK_S, ContextLM
from cursive_train.model import EncoderConfig, Features, SwipeEncoder, parameter_count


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
