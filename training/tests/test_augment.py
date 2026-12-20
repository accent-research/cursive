import torch

from cursive_train.augment import augment, augment_pause


def test_keys_move_with_the_path():
    torch.manual_seed(0)
    b, k = 256, 26
    keys = torch.rand(b, 64, 4) * 0.8 + 0.1
    mask = torch.zeros(b, 64, dtype=torch.bool)
    mask[:, :k] = True
    # the path visits keys 0, 1 and 2 exactly
    points = keys[:, :3, :2].repeat_interleave(21, dim=1)[:, :63]
    points = torch.cat([points, points[:, -1:]], dim=1)
    labels = torch.tensor([[0, 1, 2] + [0] * 29]).repeat(b, 1)
    lengths = torch.full((b,), 3)
    p, kk, lab = augment(points, keys, mask, torch.full((b,), 3), labels, lengths)
    rev = lab[:, 0] == 2
    first = torch.where(rev, 2, 0)
    torch.testing.assert_close(p[torch.arange(b), 0], kk[torch.arange(b), first, :2], atol=1e-5, rtol=0)
    assert (lab[rev, :3] == torch.tensor([2, 1, 0])).all()
    assert (lab[~rev, :3] == torch.tensor([0, 1, 2])).all()
    assert 0 < rev.sum() < b // 4


def test_augment_pause_preserves_endpoints_and_adds_hold_plateau():
    torch.manual_seed(42)
    b = 32
    x = torch.linspace(0.1, 0.9, 64).unsqueeze(0).repeat(b, 1)
    y = torch.full_like(x, 0.5)
    points = torch.stack([x, y], dim=-1)
    lengths = torch.full((b,), 5)

    unchanged = augment_pause(points, lengths, prob=0.0)
    torch.testing.assert_close(unchanged, points, atol=0.0, rtol=0.0)

    paused = augment_pause(points, lengths, prob=1.0)
    assert paused.shape == points.shape
    assert (paused >= 0.0).all() and (paused <= 1.0).all()
    torch.testing.assert_close(paused[:, 0], points[:, 0], atol=0.0, rtol=0.0)
    torch.testing.assert_close(paused[:, -1], points[:, -1], atol=0.0, rtol=0.0)
    # Every sample must contain a multi-frame low-velocity plateau.
    step_dists = (paused[:, 1:] - paused[:, :-1]).norm(dim=-1)
    assert ((step_dists < 0.005).sum(dim=1) >= 6).all()
