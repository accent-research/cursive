"""Tests for 9-special morphological masking in lm_select/conversation_eval and lm_wiseft."""

from types import SimpleNamespace

import numpy as np
import torch

from cursive_train import conversation_eval as ce
from cursive_train import lm_select as ls
from cursive_train import lm_wiseft as lw
from cursive_train.lm_model import BOS, ContextLM


def _tiny_scorer(n_specials: int = 9, context: int = 8):
    model = ContextLM(dim=16, layers=1, heads=2, mlp=32, context=context, n_specials=n_specials).eval()
    ids = {f"<s{i}>": i for i in range(n_specials)}
    for i, w in enumerate(["hello", "world", "test", "sentence", "here", "today"], start=n_specials):
        ids[w] = i
    return SimpleNamespace(
        model=model,
        context=context,
        n_specials=n_specials,
        morph_unk=(n_specials > 3),
        ids=ids,
        token_id=lambda w, is_sentence_start=False: ids.get(w.lower(), 3 if is_sentence_start else 2),
    )


def test_conversation_eval_masks_all_nine_specials():
    scorer = _tiny_scorer(n_specials=9, context=8)
    lp = ce.neural_batch(scorer, [["hello", "world"], ["UnknownWord", "test"]], device="cpu")
    assert lp.shape == (2, 32768)
    assert np.all(lp[:, :9] < -1e6)
    probs = np.exp(lp[:, 9:]).sum(axis=1)
    assert np.allclose(probs, 1.0, atol=1e-4)


def test_lm_select_skips_morph_unk_tokens(tmp_path):
    scorer = _tiny_scorer(n_specials=9, context=8)
    arr = np.array([BOS, 9, 3, 10, 11, 12, 13], dtype=np.uint16)
    shard = tmp_path / "00000.npy"
    np.save(shard, arr)

    class _FakeArpa:
        start = 0
        unk = 1

    class _FakeMobile:
        a = _FakeArpa()
        map = np.array([0 if i in (3, 9, 10, 11, 12, 13) else -1 for i in range(32768)])

        def __init__(self):
            self.seen = []

        def logp(self, h1, h2, w):
            self.seen.append((h1, h2, w))
            return -1.0

    mobile = _FakeMobile()
    starts, ends, scores = ls.score_shard(shard, scorer, mobile, device="cpu")
    assert len(starts) == 1
    assert np.isfinite(scores[0])
    assert len(mobile.seen) == 5


def test_lm_wiseft_interpolate_and_validation():
    a = {"w": torch.tensor([1.0, 2.0]), "idx": torch.tensor([7], dtype=torch.long)}
    b = {"w": torch.tensor([5.0, 6.0]), "idx": torch.tensor([9], dtype=torch.long)}
    merged = lw.interpolate_state_dicts(a, b, 0.25)
    assert torch.allclose(merged["w"], torch.tensor([2.0, 3.0]))
    assert torch.equal(merged["idx"], torch.tensor([7], dtype=torch.long))


def test_lm_select_cross_entropy_matches_log_softmax_gather():
    import torch.nn.functional as F

    torch.manual_seed(0)
    scorer = _tiny_scorer(n_specials=9, context=8)
    tokens = torch.tensor([[BOS, 9, 3, 10, 11, 12, 13, 0]], dtype=torch.long)
    with torch.no_grad():
        raw = scorer.model(tokens).float()
        raw[..., :scorer.n_specials] = -1e9
        ref = torch.log_softmax(raw, -1)[:, :-1].gather(-1, tokens[:, 1:, None])[..., 0]
        fast = -F.cross_entropy(
            raw[:, :-1].reshape(-1, raw.size(-1)),
            tokens[:, 1:].reshape(-1),
            reduction="none",
        ).reshape(1, 7)
    assert torch.allclose(fast, ref, atol=1e-5)
