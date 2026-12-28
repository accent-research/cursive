"""Unit tests for the FineWeb + FineWeb-2 256x4 regional & multilingual ContextLM pipeline."""

import json
import struct

import numpy as np
import torch

from cursive_train import fineweb_multilang as fwml
from cursive_train.lm_model import BOS, MORPH_SPECIALS, UNK_CAP, UNK_ING


def _build_tiny_cvlx(words: list[str]) -> bytes:
    """Builds a minimal valid CVLX v1 buffer matching `mlm.read_cvlx_vocab_info`."""
    entries = []
    pool = bytearray()
    for word in words:
        raw = word.encode("utf-8")
        entries.append((len(pool), len(raw), 100))
        pool.extend(raw)
    nodes = 1
    header = struct.pack("<8I", 0x584C5643, 1, nodes, len(entries), len(pool), 0, 0, 0)
    node_bytes = b"\x00" * (12 * nodes)
    entry_bytes = b"".join(struct.pack("<IBBxx", off, ln, fr) for off, ln, fr in entries)
    return header + node_bytes + entry_bytes + bytes(pool)


def test_priority_packs_cover_all_63_optional_packs():
    assert len(fwml.PRIORITY_PACKS) == 63
    assert len(set(fwml.PRIORITY_PACKS)) == 63
    assert fwml.PRIORITY_PACKS[:4] == ["en-GB", "en-CA", "en-AU", "fr-CA"]
    for lang in fwml.PRIORITY_PACKS:
        assert (lang in fwml.ENGLISH_REGIONAL_TLDS) or (lang in fwml.FINEWEB2_SUBSETS)


def test_tld_routing_for_regional_english_and_french():
    assert fwml.match_english_region("https://www.bbc.co.uk/news") == "en-GB"
    assert fwml.match_english_region("http://gov.uk:8080/guidance") == "en-GB"
    assert fwml.match_english_region("https://www.cbc.ca/news") == "en-CA"
    assert fwml.match_english_region("https://www.abc.net.au/news") == "en-AU"
    assert fwml.match_english_region("https://www.nytimes.com/section/world") is None
    assert fwml.match_english_region("not a url") is None
    assert fwml.url_tld("https://ici.radio-canada.ca/nouvelle") == "ca"


def test_regional_english_uses_9_specials_and_keeps_colour(tmp_path):
    packs_dir = tmp_path / "packs"
    work_dir = tmp_path / "work"
    (packs_dir / "en-GB").mkdir(parents=True)
    lex_path = packs_dir / "en-GB" / "en-GB.lexicon"
    lex_path.write_bytes(_build_tiny_cvlx(["the", "colour", "favourite", "tea"]))

    acc = fwml.PackAccumulator("en-GB", packs_dir, work_dir, target_train=500)
    assert acc.morph_unk is True
    for _ in range(4):
        acc.add_sentences([["the", "colour", "favourite", "tea", "Brambleton", "frolicking"]], 1, is_test=False)
    acc.add_sentences([["the", "favourite", "tea", "London", "jogging"]], 1, is_test=True)
    meta = acc.finalize(packs_dir)

    assert meta["n_specials"] == 9
    vocab = (work_dir / "en-GB" / "vocab.txt").read_text(encoding="utf-8").splitlines()
    assert vocab[:9] == MORPH_SPECIALS
    assert "colour" in vocab
    assert "favourite" in vocab
    test_ids = np.load(work_dir / "en-GB" / "test.npy").tolist()
    assert BOS in test_ids
    assert UNK_CAP in test_ids
    assert UNK_ING in test_ids
    assert (work_dir / "en-GB" / "READY").is_file()
    assert not (work_dir / "en-GB" / "_raw_train.u32").exists()
    assert not (work_dir / "en-GB" / "_raw_test.u32").exists()


def test_push_language_to_remote_orders_ready_last(tmp_path, monkeypatch):
    lang_dir = tmp_path / "en-GB"
    lang_dir.mkdir()
    for name in ("train.npy", "conversational.npy", "test.npy", "config.json", "READY"):
        (lang_dir / name).write_bytes(b"ok")
    calls = []

    def fake_run(cmd, check=False):
        calls.append(cmd)

    monkeypatch.setattr(fwml.subprocess, "run", fake_run)
    fwml.push_language_to_remote(lang_dir, "host:/remote/root", keep_arrays=False)
    assert len(calls) == 2
    assert "--exclude=READY" in calls[0]
    assert calls[1][-1].endswith("/en-GB/READY")
    assert not (lang_dir / "train.npy").exists()
    assert not (lang_dir / "conversational.npy").exists()
    assert not (lang_dir / "test.npy").exists()
    assert (lang_dir / "READY").is_file()
    assert (lang_dir / "config.json").is_file()


def test_conversational_filter_and_adaptive_hparams():
    assert fwml.is_conversational_sentence([9, 10, 11, 12, 13, 14], unk_id=2, n_specials=9, vocab_limit=32768)
    assert not fwml.is_conversational_sentence([9, 10], unk_id=2, n_specials=9, vocab_limit=32768)
    assert not fwml.is_conversational_sentence([2, 2, 2, 9, 10], unk_id=2, n_specials=9, vocab_limit=32768)
    assert fwml.adaptive_256x4_hparams(260_000_000)["base_steps"] == 90_000
    assert fwml.adaptive_256x4_hparams(180_000_000)["base_steps"] == 65_000
    assert 30_000 <= fwml.adaptive_256x4_hparams(100_000_000)["base_steps"] <= 60_000


def test_smoke_train_and_wiseft_selection(tmp_path):
    packs_dir = tmp_path / "packs"
    work_dir = tmp_path / "work"
    out_dir = tmp_path / "out"
    (packs_dir / "en-GB").mkdir(parents=True)
    words = ["the", "colour", "favourite", "tea", "and", "warm", "biscuits", "here"]
    (packs_dir / "en-GB" / "en-GB.lexicon").write_bytes(_build_tiny_cvlx(words))
    acc = fwml.PackAccumulator("en-GB", packs_dir, work_dir, target_train=2000)
    for _ in range(120):
        acc.add_sentences([["the", "colour", "and", "favourite", "tea", "warm", "biscuits", "here"]], 1, is_test=False)
    for _ in range(30):
        acc.add_sentences([["the", "colour", "and", "favourite", "tea", "warm", "biscuits", "here"]], 1, is_test=True)
    acc.finalize(packs_dir)

    cfg_path = work_dir / "en-GB" / "config.json"
    cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
    cfg |= {"dim": 32, "layers": 1, "heads": 4, "mlp": 64, "batch": 4, "window": 8, "steps": 4, "chat_steps": 2, "warmup": 1}
    cfg_path.write_text(json.dumps(cfg), encoding="utf-8")

    res = fwml.train_one_256x4("en-GB", work_dir, out_dir, torch.device("cpu"))
    assert res["words"] > 0
    assert res["wiseft_tau"] in fwml.WISEFT_TAUS
    assert (out_dir / "en-GB" / "best.pt").is_file()
    assert (out_dir / "en-GB" / "eval.json").is_file()
