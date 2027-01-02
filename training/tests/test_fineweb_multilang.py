"""Unit tests for the FineWeb + FineWeb-2 256x4 regional & multilingual ContextLM pipeline."""

import json
import struct

import numpy as np
import torch

from cursive_train import fineweb_multilang as fwml
from cursive_train.lm_export import pack_cvoc
from cursive_train.lm_model import BOS, MORPH_SPECIALS, UNK_CAP, UNK_ING
from cursive_train.morph_unk import (
    AGGLUTINATIVE_PRIORITY,
    compile_morph_classifier,
    count_specials,
    is_morph_special,
    specials_for_lang,
)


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


def test_fineweb_100bt_shard_rollover_and_failure_marker_push(tmp_path, monkeypatch):
    assert fwml.fineweb_100bt_shard_relpath(0) == "sample/100BT/000_00000.parquet"
    assert fwml.fineweb_100bt_shard_relpath(9) == "sample/100BT/000_00009.parquet"
    assert fwml.fineweb_100bt_shard_relpath(10) == "sample/100BT/001_00000.parquet"
    assert fwml.fineweb_100bt_shard_relpath(21) == "sample/100BT/002_00001.parquet"

    lang_dir = tmp_path / "en-CA"
    lang_dir.mkdir()
    (lang_dir / "PREPARE_FAILED").write_text("boom\n", encoding="utf-8")
    calls = []

    def fake_run(cmd, check=False):
        calls.append(cmd)

    monkeypatch.setattr(fwml.subprocess, "run", fake_run)
    fwml.push_failure_marker(lang_dir, "host:/remote/root")
    assert len(calls) == 1
    assert "--include=PREPARE_FAILED" in calls[0]
    assert "--exclude=*" in calls[0]
    assert calls[0][-2] == f"{lang_dir}/"
    assert calls[0][-1] == "host:/remote/root/en-CA/"


def test_agglutinative_morph_rules_and_swift_parity():
    assert len(AGGLUTINATIVE_PRIORITY) == 12
    for lang in AGGLUTINATIVE_PRIORITY:
        specs = specials_for_lang(lang)
        assert 9 <= len(specs) <= 12
        assert specs[:3] == ["<pad>", "<s>", "<unk>"]
        assert all(is_morph_special(tok) for tok in specs[3:])
        assert count_specials(specs + ["word"]) == len(specs)

    tr_classify = compile_morph_classifier(specials_for_lang("tr"))
    assert tr_classify("İSTANBUL'DA", False) == 6
    assert tr_classify("Ankara'dan", False) == 5
    assert tr_classify("Işık'tan", False) == 5
    assert tr_classify("evlerimizden", False) == 5
    assert tr_classify("geliyor", False) == 8
    assert tr_classify("2027'de", False) == 3
    assert tr_classify("Mehmet", False) == 11
    assert tr_classify("Mehmet", True) == 2
    assert tr_classify("TBMM", True) == 11

    ko_classify = compile_morph_classifier(specials_for_lang("ko"))
    assert ko_classify("서울에서", False) == 4
    assert ko_classify("맛집을", False) == 5
    assert ko_classify("했습니다", False) == 6
    assert ko_classify("먹었다", False) == 7
    assert ko_classify("사람들이", False) == 5
    assert ko_classify("2027년", False) == 3

    ka_classify = compile_morph_classifier(specials_for_lang("ka"))
    assert ka_classify("საქართველოს", False) == 7
    assert ka_classify("თბილისში", False) == 5
    assert ka_classify("ბავშვები", False) == 6


def test_agglutinative_pack_reuse_ngrams_and_smoke_train(tmp_path):
    packs_dir = tmp_path / "packs"
    work_dir = tmp_path / "work"
    out_dir = tmp_path / "out"
    reuse_dir = tmp_path / "reuse"

    for lang, lex_words, train_sent, test_sent, expected_spec, expected_oov_bucket in (
        (
            "tr",
            ["ve", "bir", "bu", "ev", "cok", "güzel"],
            ["ve", "bir", "bu", "ev", "evlerimizden", "geliyor", "Ankara'dan"],
            ["ve", "bir", "İSTANBUL'DA", "2027'de", "Mehmet"],
            12,
            6,
        ),
        (
            "ko",
            ["그리고", "오늘", "정말", "좋은", "날씨", "입니다"],
            ["그리고", "오늘", "서울에서", "맛집을", "했습니다", "사람들이"],
            ["그리고", "오늘", "서울에서", "먹었다", "2027년"],
            11,
            4,
        ),
    ):
        (packs_dir / lang).mkdir(parents=True)
        (packs_dir / lang / f"{lang}.lexicon").write_bytes(_build_tiny_cvlx(lex_words))
        # Build a valid CNG3 v5 ngram once to verify --reuse-ngrams-dir skips recounting.
        seed_acc = fwml.PackAccumulator(lang, packs_dir, reuse_dir, target_train=500)
        for _ in range(25):
            seed_acc.add_sentences([lex_words], 1, is_test=False)
        seed_acc.add_sentences([lex_words], 1, is_test=True)
        seed_acc.finalize(packs_dir)
        seed_ngram = reuse_dir / lang / f"{lang}.ngram"
        assert seed_ngram.is_file()

        acc = fwml.PackAccumulator(
            lang, packs_dir, work_dir, target_train=1500, reuse_ngram_path=seed_ngram
        )
        assert acc.n_specials == expected_spec
        for _ in range(60):
            acc.add_sentences([train_sent], 1, is_test=False)
        assert len(acc.id_bi) == 0 and len(acc.id_tri) == 0 and len(acc.id_quad) == 0
        for _ in range(15):
            acc.add_sentences([test_sent], 1, is_test=True)
        meta = acc.finalize(packs_dir)
        assert meta["n_specials"] == expected_spec
        assert meta["specials"] == specials_for_lang(lang)
        assert (work_dir / lang / f"{lang}.ngram").read_bytes() == seed_ngram.read_bytes()

        cvoc_bytes = (work_dir / lang / f"{lang}.cvoc").read_bytes()
        vocab_txt = work_dir / lang / "vocab.txt"
        repacked = tmp_path / f"{lang}-repacked.cvoc"
        pack_cvoc(vocab_txt, repacked)
        assert repacked.read_bytes() == cvoc_bytes

        test_ids = np.load(work_dir / lang / "test.npy").tolist()
        assert expected_oov_bucket in test_ids

        cfg_path = work_dir / lang / "config.json"
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        cfg |= {"dim": 32, "layers": 1, "heads": 4, "mlp": 64, "batch": 4, "window": 8, "steps": 4, "chat_steps": 2, "warmup": 1}
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        res = fwml.train_one_256x4(lang, work_dir, out_dir, torch.device("cpu"))
        assert res["words"] > 0
        assert (out_dir / lang / "best.pt").is_file()


def test_sync_cached_to_remote_pushes_only_local_arrays_and_clears_failed(tmp_path, monkeypatch):
    en_dir = tmp_path / "en-GB"
    en_dir.mkdir()
    (en_dir / "READY").write_text("ok\n", encoding="utf-8")

    ko_dir = tmp_path / "ko"
    ko_dir.mkdir()
    (ko_dir / "READY").write_text("ok\n", encoding="utf-8")
    (ko_dir / "train.npy").write_bytes(b"arr")
    (ko_dir / "PREPARE_FAILED").write_text("timeout\n", encoding="utf-8")

    pushed = []

    def fake_push(lang_work, remote_root, keep_arrays=False):
        assert not (lang_work / "PREPARE_FAILED").exists()
        pushed.append((lang_work.name, remote_root, keep_arrays))

    monkeypatch.setattr(fwml, "push_language_to_remote", fake_push)
    res = fwml.sync_cached_to_remote(tmp_path, "host:/remote/root", langs=["en-GB", "ko", "id"], keep_arrays=False)
    assert res == ["ko"]
    assert pushed == [("ko", "host:/remote/root", False)]


def test_download_parquet_with_sha_retries_truncated_missing_par1_footer(tmp_path, monkeypatch):
    dest = tmp_path / "shard.parquet"
    attempts = []

    def fake_run(cmd, check=False, stdout=None, stderr=None):
        attempts.append(cmd)
        out_path = cmd[cmd.index("-o") + 1]
        assert "--http1.1" in cmd
        if len(attempts) == 1:
            # Truncated stream: valid PAR1 header, missing PAR1 footer.
            open(out_path, "wb").write(b"PAR1" + b"\x00" * 32)
        else:
            open(out_path, "wb").write(b"PAR1" + b"\x01" * 32 + b"PAR1")

    monkeypatch.setattr(fwml.subprocess, "run", fake_run)
    monkeypatch.setattr(fwml.time, "sleep", lambda _s: None)
    sha = fwml.download_parquet_with_sha("https://example.invalid/000.parquet", dest)
    assert len(attempts) == 2
    assert len(sha) == 64
    assert dest.is_file()
    assert fwml._has_valid_parquet_magic(dest)


def test_export_all_defaults_to_fp16_and_sha256_file(tmp_path):
    args = fwml.build_parser().parse_args([
        "export-all",
        "--work-dir", str(tmp_path / "work"),
        "--runs-dir", str(tmp_path / "runs"),
        "--packs-dir", str(tmp_path / "packs"),
        "--dist-dir", str(tmp_path / "dist"),
    ])
    assert args.precision == "fp16"

    sample = tmp_path / "blob.bin"
    sample.write_bytes(b"cursive-fp16-provenance")
    import hashlib
    expected = hashlib.sha256(b"cursive-fp16-provenance").hexdigest()
    assert fwml.sha256_file(sample) == expected
