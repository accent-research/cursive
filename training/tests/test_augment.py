import torch

from cursive_train.augment import augment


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
