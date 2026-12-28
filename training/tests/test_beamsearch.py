import numpy as np

from cursive_train import beamsearch as bs


def _mini_centres() -> list[tuple[float, float] | None]:
    centres: list[tuple[float, float] | None] = [None] * 26
    for i in range(26):
        centres[i] = ((i % 10 + 0.5) / 10.0, (i // 10 + 0.5) / 3.0)
    return centres


def test_trie_load_reads_best_freq():
    if not bs.LEXICON.exists():
        return
    trie = bs.Trie.load(bs.LEXICON)
    assert len(trie.best_freq) == len(trie.letters)
    assert trie.best_freq[0] > 200
    assert any(f > 0 for f in trie.best_freq[1:27])


def test_swipe_template_exact_and_shifted():
    geom = bs.SwipeTemplateGeometry(_mini_centres())
    assert abs(geom.unit - 0.10) < 1e-6
    pts = [geom.centres[ord(ch) - 97] for ch in "abc"]
    ideal = bs._resample_polyline(pts)
    assert geom.term(ideal, pts[0], pts[-1], "abc") == 0.0
    shifted = [(x + 0.05, y) for x, y in ideal]
    assert geom.term(shifted, shifted[0], shifted[-1], "abc") < -0.5


def test_mcnemar_exact_values():
    assert bs.mcnemar_exact(0, 0) == 1.0
    assert bs.mcnemar_exact(5, 5) == 1.0
    assert bs.mcnemar_exact(10, 0) < 0.01
