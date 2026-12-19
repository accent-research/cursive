"""Coordinated path + keyboard augmentation (arXiv 2606.25247, appendix C), run per batch on
the training device. Stages 1–6 move the path and the key table together, so the keyboard
stays consistent with the swipe; stage 7 reverses path and label together."""

import math

import torch


def augment(
    points: torch.Tensor,  # [B, T, 2]
    keys: torch.Tensor,  # [B, K, 4]: cx, cy, rx, ry
    mask: torch.Tensor,  # [B, K] bool
    rows: torch.Tensor,  # [B] key rows of each sample's layout
    labels: torch.Tensor,  # [B, L]
    lengths: torch.Tensor,  # [B]
    generator: torch.Generator | None = None,
):
    b, dev = points.shape[0], points.device

    def u(lo, hi):
        return lo + (hi - lo) * torch.rand(b, 1, device=dev, generator=generator)

    px, py = points[..., 0], points[..., 1]
    kx, ky, rx, ry = keys[..., 0], keys[..., 1], keys[..., 2], keys[..., 3]

    # 1. y-scale around 0.5, skipped for layouts with more than three rows
    sy = torch.where(rows.unsqueeze(1) > 3, torch.ones(b, 1, device=dev), u(0.75, 1.0))
    py, ky, ry = 0.5 + (py - 0.5) * sy, 0.5 + (ky - 0.5) * sy, ry * sy
    # 2. x-scale around 0.5
    sx = u(0.85, 1.0)
    px, kx, rx = 0.5 + (px - 0.5) * sx, 0.5 + (kx - 0.5) * sx, rx * sx
    # 3. shear: x' = x + sxy (y − ½), then y' = y + syx (x' − ½)
    sxy, syx = u(-0.05, 0.05), u(-0.05, 0.05)
    px, kx = px + sxy * (py - 0.5), kx + sxy * (ky - 0.5)
    py, ky = py + syx * (px - 0.5), ky + syx * (kx - 0.5)
    # 4. flips, each axis p = 0.5
    fx = torch.rand(b, 1, device=dev, generator=generator) < 0.5
    fy = torch.rand(b, 1, device=dev, generator=generator) < 0.5
    px, kx = torch.where(fx, 1 - px, px), torch.where(fx, 1 - kx, kx)
    py, ky = torch.where(fy, 1 - py, py), torch.where(fy, 1 - ky, ky)
    # 5. rotation about the path centroid; rejected if path or keys leave the unit square
    theta = u(0.0, 2 * math.pi)
    cos, sin = torch.cos(theta), torch.sin(theta)
    cx, cy = px.mean(1, keepdim=True), py.mean(1, keepdim=True)

    def rot(x, y):
        return cx + (x - cx) * cos - (y - cy) * sin, cy + (x - cx) * sin + (y - cy) * cos

    rpx, rpy = rot(px, py)
    rkx, rky = rot(kx, ky)

    def inside(x, y, m=None):
        ok = (x >= 0) & (x <= 1) & (y >= 0) & (y <= 1)
        if m is not None:
            ok = ok | ~m
        return ok.all(dim=1, keepdim=True)

    accept = inside(rpx, rpy) & inside(rkx, rky, mask)
    px, py = torch.where(accept, rpx, px), torch.where(accept, rpy, py)
    kx, ky = torch.where(accept, rkx, kx), torch.where(accept, rky, ky)
    # 6. translation: move the joint bounding box of path and keys to a random valid spot
    big = torch.finfo(points.dtype).max
    kxmin, kxmax = kx.masked_fill(~mask, big).amin(1, keepdim=True), kx.masked_fill(~mask, -big).amax(1, keepdim=True)
    kymin, kymax = ky.masked_fill(~mask, big).amin(1, keepdim=True), ky.masked_fill(~mask, -big).amax(1, keepdim=True)
    xmin, xmax = torch.minimum(px.amin(1, keepdim=True), kxmin), torch.maximum(px.amax(1, keepdim=True), kxmax)
    ymin, ymax = torch.minimum(py.amin(1, keepdim=True), kymin), torch.maximum(py.amax(1, keepdim=True), kymax)

    def shift(lo, hi):  # allowed shift range [−lo, 1 − hi]; centred if the box doesn't fit
        a, z = -lo, 1 - hi
        r = torch.rand(b, 1, device=dev, generator=generator)
        return torch.where(z >= a, a + (z - a) * r, (a + z) / 2)

    dx, dy = shift(xmin, xmax), shift(ymin, ymax)
    px, kx, py, ky = px + dx, kx + dx, py + dy, ky + dy

    points = torch.stack([px, py], dim=-1)
    keys = torch.stack([kx, ky, rx, ry], dim=-1)
    # 7. time reversal, p = 0.1: path and label together
    rev = torch.rand(b, device=dev, generator=generator) < 0.1
    points = torch.where(rev[:, None, None], points.flip(1), points)
    pos = torch.arange(labels.shape[1], device=dev).unsqueeze(0)
    src = torch.where(pos < lengths.unsqueeze(1), lengths.unsqueeze(1) - 1 - pos, pos)
    labels = torch.where(rev.unsqueeze(1), labels.gather(1, src), labels)
    return points, keys, labels


def augment_pause(
    points: torch.Tensor,  # [B, T, 2]
    lengths: torch.Tensor,  # [B]
    prob: float,
    generator: torch.Generator | None = None,
) -> torch.Tensor:
    """Inject synthetic stationary key-hunting holds via piecewise-linear time warp."""
    if prob <= 0:
        return points
    b, t, _ = points.shape
    dev, dtype = points.device, points.dtype
    apply = torch.rand(b, 1, device=dev, generator=generator) < prob
    u0 = 0.08 + 0.84 * torch.rand(b, 1, device=dev, generator=generator)
    max_w = (1.0 - (lengths.to(dtype).unsqueeze(1) * 2.2) / t).clamp(0.18, 0.55)
    w = 0.15 + (max_w - 0.15).clamp(min=0.03) * torch.rand(b, 1, device=dev, generator=generator)
    tau = torch.linspace(0.0, 1.0, t, device=dev, dtype=dtype).unsqueeze(0)
    t_start = u0 * (1.0 - w)
    t_end = t_start + w
    s = torch.where(
        tau < t_start,
        tau / (1.0 - w),
        torch.where(tau <= t_end, u0, (tau - w) / (1.0 - w)),
    ).clamp(0.0, 1.0)
    pos = s * (t - 1)
    lo = pos.long().clamp(0, t - 1)
    hi = (lo + 1).clamp(0, t - 1)
    frac = (pos - lo.to(dtype)).unsqueeze(-1)
    warped = (
        points.gather(1, lo.unsqueeze(-1).expand(-1, -1, 2)) * (1.0 - frac)
        + points.gather(1, hi.unsqueeze(-1).expand(-1, -1, 2)) * frac
    )
    interior = (tau >= t_start) & (tau <= t_end)
    interior[:, 0] = False
    interior[:, -1] = False
    noise = torch.empty_like(warped).normal_(0.0, 0.0012, generator=generator)
    warped = (warped + noise * interior.unsqueeze(-1).to(dtype)).clamp(0.0, 1.0)
    return torch.where(apply.unsqueeze(-1), warped, points)
