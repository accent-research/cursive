import numpy as np

from cursive_train.data import POINTS, ctc_length, resample, word_to_label

QWERTY = {ch: i for i, ch in enumerate("abcdefghijklmnopqrstuvwxyz")}


def test_resample_straight_line_is_even():
    t = np.array([0.0, 100.0, 1000.0])
    xy = np.array([[0.0, 0.0], [0.1, 0.0], [1.0, 0.0]])
    out = resample(t, xy)
    assert out.shape == (POINTS, 2)
    np.testing.assert_allclose(out[:, 0], np.linspace(0, 1, POINTS), atol=1e-6)


def test_resample_uses_time_not_index():
    # most samples bunched at the start in time: the 60 Hz pass spreads them by time
    t = np.array([0.0, 1.0, 2.0, 3.0, 1000.0])
    xy = np.array([[0.0, 0.0], [0.001, 0], [0.002, 0], [0.003, 0], [1.0, 0]])
    out = resample(t, xy)
    assert abs(out[POINTS // 2, 0] - 0.5) < 0.02


def test_resample_zero_duration_and_non_monotonic():
    out = resample(np.array([5.0, 5.0]), np.array([[0.2, 0.3], [0.4, 0.5]]))
    np.testing.assert_allclose(out[0], [0.2, 0.3], atol=1e-6)
    np.testing.assert_allclose(out[-1], [0.4, 0.5], atol=1e-6)
    out = resample(np.array([0.0, 50.0, 20.0, 100.0]), np.array([[0, 0], [0.5, 0], [0.2, 0], [1, 0]], dtype=float))
    assert np.isfinite(out).all()


def test_word_to_label():
    assert word_to_label("Don't", QWERTY) == [3, 14, 13, 19]
    assert word_to_label("lava.", QWERTY) == [11, 0, 21, 0]
    assert word_to_label("café", QWERTY) is None
    assert word_to_label("b2b", QWERTY) is None
    assert word_to_label("...", QWERTY) == []


def test_ctc_length_counts_repeats():
    assert ctc_length([1, 2, 3]) == 3
    assert ctc_length([11, 11]) == 3  # "ll" needs a blank between
