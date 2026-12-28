"""Unit tests for T2.5 multilang_lm helpers and CMLC v1 archive packing."""

import struct

from cursive_train import multilang_lm as mlm
import build_multilang_pack as bml


def test_compute_split_and_vocab_rounding():
    tr, te = mlm.compute_split(100_000)
    assert tr == 97_000 and te == 3_000
    tr2, te2 = mlm.compute_split(20_000)
    assert tr2 == 19_000 and te2 == 1_000
    tr3, te3 = mlm.compute_split(5_000)
    assert tr3 == 4_500 and te3 == 500
    assert mlm.round_vocab_size(100) == 1024
    assert mlm.round_vocab_size(32768) == 32768
    assert mlm.round_vocab_size(12000) % 64 == 0


def test_pack_cmlc_archive_format_matches_swift(tmp_path):
    model_dir = tmp_path / "es.mlmodelc"
    (model_dir / "weights").mkdir(parents=True)
    (model_dir / "model.mil").write_bytes(b"program(1.0){}")
    (model_dir / "weights" / "weight.bin").write_bytes(b"\x01\x02\x03\x04")
    out_pack = tmp_path / "es.mlmodelc.pack"
    bml.pack_cmlc_archive(model_dir, out_pack)

    raw = out_pack.read_bytes()
    magic, version, count = struct.unpack_from("<III", raw, 0)
    assert magic == 0x434C4D43
    assert version == 1
    assert count == 2
    cursor = 12
    entries = []
    for _ in range(count):
        path_len, byte_len = struct.unpack_from("<HQ", raw, cursor)
        cursor += 10
        rel = raw[cursor : cursor + path_len].decode("utf-8")
        cursor += path_len
        payload = raw[cursor : cursor + byte_len]
        cursor += byte_len
        entries.append((rel, payload))
    assert cursor == len(raw)
    assert entries == [("model.mil", b"program(1.0){}"), ("weights/weight.bin", b"\x01\x02\x03\x04")]


def test_adaptive_hparams_scales_with_corpus_size():
    small = mlm.adaptive_hparams(1_000_000)
    med = mlm.adaptive_hparams(10_000_000)
    large = mlm.adaptive_hparams(30_000_000)
    assert small["steps"] < med["steps"] < large["steps"]
    assert small["dropout"] > med["dropout"] > large["dropout"]
