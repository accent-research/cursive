"""Unit tests for Hindi Pair 4-gram (`CPAR` v1) trainer (`scripts/dictionary/hindi_pair_model.py`)."""

from collections import Counter
from pathlib import Path
import struct
import sys

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "dictionary"))

import hindi_pair_model as hpm  # noqa: E402


def test_cpar_v1_header_and_phonetic_filter(tmp_path: Path) -> None:
    assert hpm.is_phonetic_pair("bitcoin", "बिटकॉइन")
    assert hpm.is_phonetic_pair("police", "पुलिस")
    assert not hpm.is_phonetic_pair("dictionary", "शब्दकोश")
    assert not hpm.is_phonetic_pair("date", "दिनांक")

    unigrams = Counter({
        "नमस्ते": 500,
        "भारत": 800,
        "सरकार": 600,
        "करना": 700,
        "लड़की": 400,
        "हिंदी": 650,
        "दिल्ली": 550,
        "पुलिस": 450,
        "ज़िंदगी": 350,
        "धन्यवाद": 300,
    })
    mined = Counter({("police", "पुलिस"): 15, ("bitcoin", "बिटकॉइन"): 20})
    out_path = tmp_path / "hi.pair"
    stats = hpm.build_hindi_pair_model(
        out_path, unigrams, mined_pairs=mined, prune_tri=0.0, prune_quad=0.0
    )
    raw = out_path.read_bytes()
    magic, version, g_count, bos_id, eos_id, bi_c, tri_c, quad_c, ctx2_c, ctx3_c = struct.unpack_from(
        "<IIHBBIIIII", raw, 0
    )
    assert magic == hpm.MAGIC
    assert version == 1
    assert 1 <= g_count <= hpm.MAX_GRAPHONES
    assert bos_id == g_count and eos_id == g_count + 1
    assert bi_c > 0 and tri_c > 0 and quad_c > 0
    assert ctx2_c > 0 and ctx3_c > 0
    assert stats["bytes"] == len(raw)
    assert stats["mined"] == 2
