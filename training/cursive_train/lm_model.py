"""The neural context model (0.5): a small causal transformer over the words of the current sentence.

Shape after FUTO's published model (as probed: 16 words of context, ~32K words, tied embeddings), our
own design otherwise (`docs/training-plan.md` → Neural context model for 0.5):

- Words in, the next word's log-probabilities out, over `lm_data`'s vocabulary (ids 0–2 are <pad>,
  <s>, <unk>).
- Rotary position encoding: attention depends only on the distance between words, so a window's
  every position trains the model, and in the keyboard the sentence is simply right-aligned in the
  16 slots with <pad> before it.
- Attention never reaches before the latest <s> (the keyboard passes only the current sentence) nor
  further back than `context` words.
- Output: the input word vectors (tied) plus a per-word bias, so a later on-device step can learn
  per-word biases or the output layer alone (`docs/decisions.md`, 2026-11-24).
"""

import math

import torch
from torch import nn
from torch.nn import functional as F

PAD, BOS, UNKNOWN = 0, 1, 2
UNK_CAP, UNK_ING, UNK_ED, UNK_LY, UNK_S, UNK_NUM = 3, 4, 5, 6, 7, 8
MORPH_SPECIALS = ["<pad>", "<s>", "<unk>", "<unk-cap>", "<unk-ing>", "<unk-ed>", "<unk-ly>", "<unk-s>", "<unk-num>"]


def rotary_tables(length: int, dim: int, base: float = 10000.0) -> tuple[torch.Tensor, torch.Tensor]:
    inv = 1.0 / base ** (torch.arange(0, dim, 2, dtype=torch.float32) / dim)
    angles = torch.arange(length, dtype=torch.float32)[:, None] * inv[None, :]
    return angles.cos(), angles.sin()


def rotate(x: torch.Tensor, cos: torch.Tensor, sin: torch.Tensor) -> torch.Tensor:
    """x: [batch, heads, length, dim]; rotates pairs (even, odd) by position."""
    even, odd = x[..., 0::2], x[..., 1::2]
    return torch.stack((even * cos - odd * sin, even * sin + odd * cos), dim=-1).flatten(-2)


class Block(nn.Module):
    def __init__(self, dim: int, heads: int, mlp: int, dropout: float):
        super().__init__()
        self.heads = heads
        self.dim = dim
        self.head_dim = dim // heads
        self.scale = 1.0 / math.sqrt(dim // heads)
        self.norm1 = nn.LayerNorm(dim)
        self.qkv = nn.Linear(dim, 3 * dim, bias=False)
        self.out = nn.Linear(dim, dim, bias=False)
        self.norm2 = nn.LayerNorm(dim)
        self.up = nn.Linear(dim, mlp)
        self.down = nn.Linear(mlp, dim)
        self.drop = nn.Dropout(dropout)

    def forward(self, x: torch.Tensor, mask: torch.Tensor, cos: torch.Tensor, sin: torch.Tensor) -> torch.Tensor:
        qkv = self.qkv(self.norm1(x)).unflatten(-1, (3, self.heads, self.head_dim)).permute(2, 0, 3, 1, 4)
        q, k, v = qkv[0], qkv[1], qkv[2]
        q, k = rotate(q, cos, sin), rotate(k, cos, sin)
        scores = (q @ k.transpose(-1, -2)) * self.scale
        scores = scores.masked_fill(~mask[:, None], -1e4)
        attn = scores.softmax(-1) @ v
        x = x + self.drop(self.out(attn.transpose(1, 2).flatten(2)))
        return x + self.drop(self.down(F.gelu(self.up(self.norm2(x)))))


class ContextLM(nn.Module):
    def __init__(self, vocab: int = 32768, dim: int = 64, layers: int = 2, heads: int = 4, mlp: int | None = None,
                 context: int = 16, dropout: float = 0.0, n_specials: int = 3):
        super().__init__()
        self.context = context
        self.n_specials = n_specials
        self.embed = nn.Embedding(vocab, dim)
        self.blocks = nn.ModuleList(Block(dim, heads, mlp or 4 * dim, dropout) for _ in range(layers))
        self.norm = nn.LayerNorm(dim)
        self.bias = nn.Parameter(torch.zeros(vocab))
        nn.init.normal_(self.embed.weight, std=dim ** -0.5)
        self.max_length = 64
        cos, sin = rotary_tables(self.max_length, dim // heads)
        self.register_buffer("cos", cos, persistent=False)
        self.register_buffer("sin", sin, persistent=False)

    def attention_mask(self, tokens: torch.Tensor) -> torch.Tensor:
        """[batch, n, n]: query i sees key j ≤ i, within `context` words, not <pad>, not before the
        latest <s> at or before i."""
        b, n = tokens.shape
        pos = torch.arange(n, device=tokens.device)
        causal = (pos[None, :] <= pos[:, None]) & (pos[:, None] - pos[None, :] < self.context)
        # The latest <s> at or before each position (−1 if none): a running max over <s> positions.
        starts = torch.where(tokens == BOS, pos[None, :].expand(b, n), torch.full_like(tokens, -1))
        latest = torch.cummax(starts, dim=1).values
        same_sentence = pos[None, None, :] >= latest[:, :, None]
        not_pad = (tokens != PAD)[:, None, :]
        return causal[None] & same_sentence & not_pad

    def hidden(self, tokens: torch.Tensor) -> torch.Tensor:
        n = tokens.shape[1]
        mask = self.attention_mask(tokens)
        cos, sin = self.cos[:n], self.sin[:n]
        x = self.embed(tokens)
        for block in self.blocks:
            x = block(x, mask, cos, sin)
        return self.norm(x)

    def logits(self, hidden: torch.Tensor) -> torch.Tensor:
        return hidden @ self.embed.weight.t() + self.bias

    def forward(self, tokens: torch.Tensor) -> torch.Tensor:
        """Next-word logits at every position: [batch, n, vocab]."""
        return self.logits(self.hidden(tokens))

    def keyboard_log_probs(self, tokens: torch.Tensor, end_token: bool = False) -> torch.Tensor:
        """The keyboard's call (Core ML export): one sentence, right-aligned with <pad> before it
        (<s> first unless it's longer than the window), so the mask is just causal and not <pad>,
        without `attention_mask`'s running max. Log-probabilities of the next word: [batch, vocab],
        never <pad>, <s> or <unk>. When `end_token` is set, slot 1 (<s>) carries
        log P(sentence ends | context) over {<s>} ∪ words while word slots stay exact."""
        n = self.context  # a fixed shape for Core ML: tokens are [batch, context]
        pos = torch.arange(n, device=tokens.device)
        causal = pos[None, :] <= pos[:, None]
        mask = causal[None] & (tokens != PAD)[:, None, :]
        cos, sin = self.cos[:n], self.sin[:n]
        x = self.embed(tokens)
        for block in self.blocks:
            x = block(x, mask, cos, sin)
        logits = self.logits(self.norm(x)[:, -1])
        special = torch.zeros_like(self.bias)
        special[:self.n_specials] = -1e4
        word_lp = torch.log_softmax(logits + special, dim=-1)
        if not end_token:
            return word_lp
        end_special = torch.zeros_like(self.bias)
        end_special[PAD] = -1e4
        end_special[2:self.n_specials] = -1e4
        end_lp = torch.log_softmax(logits + end_special, dim=-1)[:, BOS:BOS + 1]
        return torch.cat((word_lp[:, :1], end_lp, word_lp[:, 2:]), dim=-1)


def parameter_count(model: nn.Module) -> int:
    return sum(p.numel() for p in model.parameters())
