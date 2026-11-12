import torch

from cursive_train.layouts import MAX_KEYS
from cursive_train.model import Features, SwipeEncoder, parameter_count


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
