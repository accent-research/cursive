"""Layout-agnostic swipe encoder (arXiv 2606.25247, section 2.1 and appendices B, J).

Inputs: path [B, 2, 64] (x then y, normalised), key centres [B, MAX_KEYS, 2], key mask
[B, MAX_KEYS]. Output: log-emissions [B, 32, MAX_KEYS + 1], blank last — the same
interface as FUTO's exported encoder, so the app's beam search works unchanged.
"""

import math
from dataclasses import asdict, dataclass

import torch
import torch.nn.functional as F
from torch import nn

from .data import POINTS
from .layouts import MAX_KEYS

NEG = -1.0e4  # logit for masked key slots (finite: stays safe in fp16 on the Neural Engine)


@dataclass
class EncoderConfig:
    width: int = 128  # trunk channels
    dilations: tuple[int, ...] = (1, 2, 3, 5, 8)
    kernel: int = 7  # depthwise kernel
    expansion: int = 4  # 1×1 expansion before the GLU halves it
    head_width: int = 256  # adapter output (the "widened" hidden state)
    dct: int = 8  # N: N² spectral coefficients
    dropout: float = 0.1
    se_ratio: int = 4
    kinematics: str = "legacy"  # "legacy" (8ch), "sincos" (9ch), "dwell_sincos" (11ch), "dwell_sincos_norm" (11ch), or "pareto_12ch" (12ch)

    def to_dict(self) -> dict:
        return asdict(self)


def savgol_kernels() -> torch.Tensor:
    """7-tap, order-2 Savitzky–Golay: smoothed value, first and second derivative (per step)."""
    m = torch.arange(-3, 4, dtype=torch.float64)
    a = torch.stack([m**0, m, m**2], dim=1)  # [7, 3]
    coeffs = torch.linalg.pinv(a)  # [3, 7]: rows give c0, c1, c2 of the local fit
    return torch.stack([coeffs[0], coeffs[1], 2 * coeffs[2]]).float()  # value, d/dt, d²/dt²


def layout_pitch(keys: torch.Tensor, mask: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Estimate active layout horizontal neighbor pitch and vertical row pitch ([B, 1] each)."""
    m = mask.to(keys.dtype)  # [B, K]
    pair = m.unsqueeze(2) * m.unsqueeze(1)  # [B, K, K]
    kdx = (keys[:, :, 0:1] - keys[:, :, 0:1].transpose(1, 2)).abs()
    kdy = (keys[:, :, 1:2] - keys[:, :, 1:2].transpose(1, 2)).abs()
    same_row = pair * (kdy < 0.05).to(keys.dtype) * (kdx > 0.02).to(keys.dtype)
    h_dist = (kdx * same_row + (1.0 - same_row) * 10.0).min(dim=2).values  # [B, K]
    h_valid = (h_dist < 0.5).to(keys.dtype) * m
    pitch_x = (
        ((h_dist * h_valid).sum(dim=1, keepdim=True) + 0.10 * 1e-3)
        / (h_valid.sum(dim=1, keepdim=True) + 1e-3)
    ).clamp(0.04, 0.35)
    diff_row = pair * (kdy > 0.06).to(keys.dtype)
    v_dist = (kdy * diff_row + (1.0 - diff_row) * 10.0).min(dim=2).values  # [B, K]
    v_valid = (v_dist < 0.6).to(keys.dtype) * m
    pitch_y = (
        ((v_dist * v_valid).sum(dim=1, keepdim=True) + (1.0 / 3.0) * 1e-3)
        / (v_valid.sum(dim=1, keepdim=True) + 1e-3)
    ).clamp(0.08, 0.50)
    return pitch_x, pitch_y


def key_pitch_se2(keys: torch.Tensor, mask: torch.Tensor) -> torch.Tensor:
    """Strictly SE(2)-invariant scalar key pitch [B, 1]: mean nearest-neighbor Euclidean distance."""
    m = mask.to(keys.dtype)
    diff = keys.unsqueeze(2) - keys.unsqueeze(1)
    dist2 = (diff * diff).sum(dim=-1)
    k = keys.shape[1]
    not_eye = (1.0 - torch.eye(k, device=keys.device, dtype=keys.dtype)).unsqueeze(0)
    pair = m.unsqueeze(2) * m.unsqueeze(1) * not_eye
    dist2 = dist2 * pair + (1.0 - pair) * 100.0
    nn_dist = torch.sqrt(dist2.min(dim=2).values.clamp(min=1e-8))
    valid = (nn_dist < 1.0).to(keys.dtype) * m
    pitch = (nn_dist * valid).sum(dim=1, keepdim=True) / (valid.sum(dim=1, keepdim=True) + 1e-4)
    return pitch.clamp(0.04, 0.35)


class Features(nn.Module):
    """(x, y) → kinematic features: 8ch legacy, 9ch sincos, 11ch dwell_sincos / dwell_sincos_norm, or 12ch pareto_12ch."""

    def __init__(self, mode: str = "legacy"):
        super().__init__()
        if mode not in ("legacy", "sincos", "dwell_sincos", "dwell_sincos_norm", "pareto_12ch"):
            raise ValueError(f"unsupported kinematics mode: {mode}")
        self.mode = mode
        self.out_channels = {
            "legacy": 8,
            "sincos": 9,
            "dwell_sincos": 11,
            "dwell_sincos_norm": 11,
            "pareto_12ch": 12,
        }[mode]
        k = savgol_kernels()  # [3, 7]
        # Applied per axis: weight [6, 1, 7] with groups=2 → x: value, vel, acc; y: same
        self.register_buffer("kernel", k.repeat(2, 1).unsqueeze(1), persistent=False)
        if mode in ("dwell_sincos_norm", "pareto_12ch"):
            idx = torch.arange(POINTS, dtype=torch.float32)
            dt = (idx.unsqueeze(1) - idx.unsqueeze(0)) / 5.0
            w = torch.exp(-0.5 * dt * dt)
            w = w / w.sum(dim=1, keepdim=True)
            self.register_buffer("time_window", w.unsqueeze(0), persistent=False)

    def forward(
        self,
        path: torch.Tensor,
        pitch_x: torch.Tensor | None = None,
        pitch_y: torch.Tensor | None = None,
        keys: torch.Tensor | None = None,
        mask: torch.Tensor | None = None,
    ) -> torch.Tensor:  # [B, 2, T] → [B, C, T]
        padded = F.pad(path, (3, 3), mode="replicate")
        f = F.conv1d(padded.repeat_interleave(3, dim=1), self.kernel, groups=6)
        x, vx, ax, y, vy, ay = f.unbind(1)
        speed = torch.sqrt(vx * vx + vy * vy + 1e-12)
        if self.mode == "legacy":
            heading = torch.atan2(vy, vx)
            turn = heading[:, 1:] - heading[:, :-1]
            turn = torch.remainder(turn + math.pi, 2 * math.pi) - math.pi
            curvature = F.pad(turn, (1, 0)).clamp(-2.0, 2.0)
            return torch.stack([x, y, vx, vy, ax, ay, speed, curvature], dim=1)
        if self.mode == "pareto_12ch":
            p_key = pitch_x if pitch_x is not None else path.new_full((path.shape[0], 1), 0.10)
            norm = speed.clamp(min=1e-6)
            ux, uy = vx / norm, vy / norm
            cos_raw = F.pad(ux[:, 1:] * ux[:, :-1] + uy[:, 1:] * uy[:, :-1], (1, 0), value=1.0)
            sin_raw = F.pad(ux[:, :-1] * uy[:, 1:] - uy[:, :-1] * ux[:, 1:], (1, 0), value=0.0)
            s_pair = F.pad(torch.minimum(speed[:, 1:], speed[:, :-1]), (1, 0), value=0.0)
            eps_v = 0.04 * p_key
            gate = (s_pair * s_pair) / (s_pair * s_pair + eps_v * eps_v)
            cos_turn = gate * cos_raw + (1.0 - gate)
            sin_turn = gate * sin_raw
            ref_speed = (speed * speed).mean(dim=1, keepdim=True) / (speed.mean(dim=1, keepdim=True) + 1e-4) + 1e-4
            rel_dwell = torch.log((ref_speed / (speed + 1e-4)).clamp(0.2, 8.0))
            sigma_s = (0.40 * p_key).unsqueeze(-1)
            dx = (x.unsqueeze(2) - x.unsqueeze(1)) / sigma_s
            dy = (y.unsqueeze(2) - y.unsqueeze(1)) / sigma_s
            spatial_density = (torch.exp(-0.5 * (dx * dx + dy * dy)) * self.time_window).sum(dim=2)
            if keys is not None and mask is not None:
                mf = mask.to(x.dtype).unsqueeze(2)
                kdx = (x.unsqueeze(1) - keys[:, :, 0].unsqueeze(2)) / sigma_s
                kdy = (y.unsqueeze(1) - keys[:, :, 1].unsqueeze(2)) / sigma_s
                kd2 = (kdx * kdx + kdy * kdy) * mf + (1.0 - mf) * 100.0
                key_density = torch.exp(-0.5 * kd2.min(dim=1).values)
            else:
                key_density = torch.zeros_like(x)
            return torch.stack(
                [x, y, vx, vy, ax, ay, speed, cos_turn, sin_turn, rel_dwell, spatial_density, key_density],
                dim=1,
            )
        if self.mode == "dwell_sincos_norm":
            px = pitch_x if pitch_x is not None else path.new_full((path.shape[0], 1), 0.10)
            py = pitch_y if pitch_y is not None else path.new_full((path.shape[0], 1), 1.0 / 3.0)
            vx_k, vy_k = vx / px, vy / py
            ax_k, ay_k = ax / px, ay / py
            speed_k = torch.sqrt(vx_k * vx_k + vy_k * vy_k + 1e-12)
            norm = speed_k.clamp(min=1e-6)
            ux, uy = vx_k / norm, vy_k / norm
            cos_turn = F.pad(ux[:, 1:] * ux[:, :-1] + uy[:, 1:] * uy[:, :-1], (1, 0), value=1.0)
            sin_turn = F.pad(ux[:, :-1] * uy[:, 1:] - uy[:, :-1] * ux[:, 1:], (1, 0), value=0.0)
            ref_speed = (speed_k * speed_k).mean(dim=1, keepdim=True) / (speed_k.mean(dim=1, keepdim=True) + 1e-3) + 1e-3
            rel_dwell = torch.log((ref_speed / (speed_k + 1e-3)).clamp(0.2, 6.0))
            sx, sy = (0.5 * px).unsqueeze(-1), (0.35 * py).unsqueeze(-1)
            dx = (x.unsqueeze(2) - x.unsqueeze(1)) / sx
            dy = (y.unsqueeze(2) - y.unsqueeze(1)) / sy
            spatial_density = (torch.exp(-0.5 * (dx * dx + dy * dy)) * self.time_window).sum(dim=2)
            return torch.stack(
                [x, y, vx_k, vy_k, ax_k, ay_k, speed_k, cos_turn, sin_turn, rel_dwell, spatial_density],
                dim=1,
            )
        norm = speed.clamp(min=1e-6)
        ux, uy = vx / norm, vy / norm
        cos_turn = F.pad(ux[:, 1:] * ux[:, :-1] + uy[:, 1:] * uy[:, :-1], (1, 0), value=1.0)
        sin_turn = F.pad(ux[:, :-1] * uy[:, 1:] - uy[:, :-1] * ux[:, 1:], (1, 0), value=0.0)
        if self.mode == "sincos":
            return torch.stack([x, y, vx, vy, ax, ay, speed, cos_turn, sin_turn], dim=1)
        mean_speed = speed.mean(dim=1, keepdim=True) + 1e-4
        rel_dwell = torch.log((mean_speed / (speed + 1e-4)).clamp(0.1, 20.0))
        dx = x.unsqueeze(2) - x.unsqueeze(1)
        dy = y.unsqueeze(2) - y.unsqueeze(1)
        spatial_density = torch.exp(-(dx * dx + dy * dy) * (1.0 / (2.0 * 0.06 * 0.06))).mean(dim=2)
        return torch.stack([x, y, vx, vy, ax, ay, speed, cos_turn, sin_turn, rel_dwell, spatial_density], dim=1)


class GRN1d(nn.Module):
    """Global response normalisation (ConvNeXt V2) over the time axis."""

    def __init__(self, channels: int):
        super().__init__()
        self.gamma = nn.Parameter(torch.zeros(1, channels, 1))
        self.beta = nn.Parameter(torch.zeros(1, channels, 1))

    def forward(self, x):
        g = torch.sqrt((x * x).sum(dim=2, keepdim=True) + 1e-6)
        n = g / (g.mean(dim=1, keepdim=True) + 1e-6)
        return self.gamma * (x * n) + self.beta + x


class SqueezeExcite(nn.Module):
    def __init__(self, channels: int, ratio: int):
        super().__init__()
        self.down = nn.Conv1d(channels, channels // ratio, 1)
        self.up = nn.Conv1d(channels // ratio, channels, 1)

    def forward(self, x):
        s = x.mean(dim=2, keepdim=True)
        return x * torch.sigmoid(self.up(F.silu(self.down(s))))


class Block(nn.Module):
    """1-D ConvNeXt block: dilated depthwise conv, BN, 1×1 expansion + GLU, GRN, 1×1
    projection, squeeze-excite, dropout, residual."""

    def __init__(self, c: int, dilation: int, cfg: EncoderConfig):
        super().__init__()
        hidden = c * cfg.expansion // 2
        self.dw = nn.Conv1d(c, c, cfg.kernel, padding=dilation * (cfg.kernel // 2), dilation=dilation, groups=c)
        self.bn = nn.BatchNorm1d(c)
        self.expand = nn.Conv1d(c, 2 * hidden, 1)
        self.grn = GRN1d(hidden)
        self.project = nn.Conv1d(hidden, c, 1)
        self.se = SqueezeExcite(c, cfg.se_ratio)
        self.drop = nn.Dropout(cfg.dropout)

    def forward(self, x):
        h = self.bn(self.dw(x))
        h = F.glu(self.expand(h), dim=1)
        h = self.project(self.grn(h))
        return x + self.drop(self.se(h))


class SwipeEncoder(nn.Module):
    def __init__(self, cfg: EncoderConfig | None = None):
        super().__init__()
        self.cfg = cfg = cfg or EncoderConfig()
        self.features = Features(cfg.kinematics)
        in_ch = self.features.out_channels
        self.input_norm = nn.BatchNorm1d(in_ch)
        self.stem = nn.Sequential(nn.Conv1d(in_ch, cfg.width, 7, padding=3), nn.BatchNorm1d(cfg.width), nn.GELU())
        self.blocks = nn.Sequential(*(Block(cfg.width, d, cfg) for d in cfg.dilations))
        self.adapter = nn.Sequential(nn.Conv1d(cfg.width, cfg.head_width, 2, stride=2), nn.BatchNorm1d(cfg.head_width), nn.GELU())
        self.coef = nn.Linear(cfg.head_width, cfg.dct * cfg.dct)
        self.gate = nn.Linear(cfg.head_width, 1)
        for layer in (self.coef, self.gate):
            nn.init.zeros_(layer.weight)
            nn.init.zeros_(layer.bias)
        freq = torch.arange(cfg.dct, dtype=torch.float32) * math.pi
        self.register_buffer("freq", freq, persistent=False)

    def basis(self, keys: torch.Tensor) -> torch.Tensor:
        """Key centres [B, K, 2] → Φ [B, K, N²] (eq. 1)."""
        cx = torch.cos(keys[..., 0:1] * self.freq)  # [B, K, N]
        cy = torch.cos(keys[..., 1:2] * self.freq)
        return (cx.unsqueeze(-1) * cy.unsqueeze(-2)).flatten(-2)

    def hidden(
        self,
        path: torch.Tensor,
        keys: torch.Tensor | None = None,
        mask: torch.Tensor | None = None,
    ) -> torch.Tensor:  # [B, 2, 64] → [B, 32, H]
        if self.cfg.kinematics == "pareto_12ch" and keys is not None and mask is not None:
            p_key = key_pitch_se2(keys, mask)
            feats = self.features(path, p_key, p_key, keys, mask)
        elif self.cfg.kinematics == "dwell_sincos_norm" and keys is not None and mask is not None:
            px, py = layout_pitch(keys, mask)
            feats = self.features(path, px, py)
        else:
            feats = self.features(path)
        h = self.stem(self.input_norm(feats))
        return self.adapter(self.blocks(h)).transpose(1, 2)

    def forward(self, path, keys, mask, return_gate: bool = False, return_hidden: bool = False):
        h = self.hidden(path, keys, mask)
        coef = self.coef(h)  # [B, 32, N²]
        gate = self.gate(h).squeeze(-1)  # [B, 32] (logit of λ)
        logits = coef @ self.basis(keys).transpose(1, 2)  # [B, 32, K]
        logits = logits.masked_fill(~mask.unsqueeze(1), NEG)
        log_keys = F.log_softmax(logits, dim=-1) + F.logsigmoid(gate).unsqueeze(-1)
        log_blank = F.logsigmoid(-gate).unsqueeze(-1)
        out = torch.cat([log_keys, log_blank], dim=-1)  # [B, 32, K + 1]
        if return_hidden:
            return out, torch.sigmoid(gate), h
        return (out, torch.sigmoid(gate)) if return_gate else out


class AuxSpectralAED(nn.Module):
    """Training-only layout-agnostic causal Attention-Encoder-Decoder head (T2.3a).

    Kept outside `SwipeEncoder` so Core ML export, checkpoint weights, bundle size, and
    inference latency stay 100% identical to the base CTC encoder.
    """

    def __init__(self, head_width: int = 256, dct: int = 8, d_model: int = 128,
                 heads: int = 4, layers: int = 2, max_len: int = 32, dropout: float = 0.1):
        super().__init__()
        self.basis_dim = dct * dct
        self.max_len = max_len
        self.bos = nn.Parameter(torch.zeros(1, 1, d_model))
        nn.init.normal_(self.bos, std=0.02)
        self.key_in = nn.Linear(self.basis_dim, d_model)
        self.tgt_pos = nn.Embedding(max_len, d_model)
        self.mem_proj = nn.Linear(head_width, d_model)
        self.mem_pos = nn.Embedding(32, d_model)
        dec_layer = nn.TransformerDecoderLayer(
            d_model=d_model, nhead=heads, dim_feedforward=4 * d_model,
            dropout=dropout, activation="gelu", batch_first=True, norm_first=True,
        )
        self.decoder = nn.TransformerDecoder(dec_layer, num_layers=layers)
        self.out_coef = nn.Linear(d_model, self.basis_dim)
        self.out_eos = nn.Linear(d_model, 1)

    def forward(
        self,
        hidden: torch.Tensor,   # [B, 32, head_width]
        phi: torch.Tensor,      # [B, K, dct²]
        mask: torch.Tensor,     # [B, K] bool
        labels: torch.Tensor,   # [B, S] int64 key slots
        lengths: torch.Tensor,  # [B] int64
    ) -> torch.Tensor:
        b, k, _ = phi.shape
        device = hidden.device
        max_word = int(min(int(lengths.max().item()), self.max_len - 1))
        if max_word <= 0:
            return hidden.new_zeros(())
        l_len = max_word + 1  # step 0 predicts label[0]; step lengths[b] predicts EOS (k)

        safe_labels = labels[:, :max_word].clamp(min=0, max=k - 1).long()
        gather_idx = safe_labels.unsqueeze(-1).expand(-1, -1, self.basis_dim)
        prev_phi = phi.gather(1, gather_idx)  # [B, max_word, dct²]
        prev_emb = self.key_in(prev_phi)
        prev_valid = (torch.arange(max_word, device=device).unsqueeze(0) < lengths.unsqueeze(1)).unsqueeze(-1)
        prev_emb = prev_emb * prev_valid.to(prev_emb.dtype)

        tgt = torch.cat([self.bos.expand(b, -1, -1), prev_emb], dim=1) + self.tgt_pos.weight[:l_len]
        causal = torch.triu(torch.ones(l_len, l_len, device=device, dtype=torch.bool), diagonal=1)
        tgt_pad = torch.arange(l_len, device=device).unsqueeze(0) > lengths.clamp(max=max_word).unsqueeze(1)
        memory = self.mem_proj(hidden) + self.mem_pos.weight[: hidden.shape[1]]
        dec_h = self.decoder(tgt, memory, tgt_mask=causal, tgt_key_padding_mask=tgt_pad)

        key_logits = self.out_coef(dec_h) @ phi.transpose(1, 2)  # [B, l_len, K]
        key_logits = key_logits.masked_fill(~mask.unsqueeze(1), NEG)
        eos_logit = self.out_eos(dec_h)  # [B, l_len, 1]
        logits = torch.cat([key_logits, eos_logit], dim=-1)  # [B, l_len, K + 1]

        targets = torch.full((b, l_len), -100, device=device, dtype=torch.long)
        pos = torch.arange(l_len, device=device).unsqueeze(0)
        eff_len = lengths.clamp(max=max_word).unsqueeze(1)
        is_word = pos < eff_len
        padded_labels = torch.zeros((b, l_len), device=device, dtype=torch.long)
        padded_labels[:, :max_word] = safe_labels
        targets = torch.where(is_word, padded_labels, targets)
        is_eos = pos == eff_len
        targets = torch.where(is_eos, torch.full_like(targets, k), targets)
        return F.cross_entropy(logits.reshape(-1, k + 1).float(), targets.reshape(-1), ignore_index=-100)


def parameter_count(model: nn.Module) -> int:
    return sum(p.numel() for p in model.parameters())


if __name__ == "__main__":
    m = SwipeEncoder()
    print(f"{parameter_count(m):,} parameters")
    out = m(torch.rand(2, 2, POINTS), torch.rand(2, MAX_KEYS, 2), torch.ones(2, MAX_KEYS, dtype=torch.bool))
    print(tuple(out.shape))
