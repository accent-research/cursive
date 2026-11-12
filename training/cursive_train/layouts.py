"""Key layouts from the dataset (`swipe-5/layouts/*.json`): letters, key centres and radii,
all in the normalised [0, 1]² frame the swipes are recorded in."""

import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from .paths import DATASET_DIR

MAX_KEYS = 64  # fixed key-slot count of the exported encoder (blank is class MAX_KEYS)

# Fixed order, so the layout index stored in the caches never changes meaning.
LAYOUT_NAMES = (
    "qwerty",
    "clearflow",
    "kasroz",
    "azerty",
    "dvorak",
    "german",
    "qwertz",
    "spanish",
    "lithuanian_qwerty",
    "toki_pona",
    "shavian",
)


@dataclass(frozen=True)
class Layout:
    name: str
    letters: str  # class order: key slot k is letters[k]
    keys: np.ndarray  # [K, 4] float32: cx, cy, rx, ry

    @property
    def rows(self) -> int:
        return len({round(float(y), 3) for y in self.keys[:, 1]})

    def index(self) -> dict[str, int]:
        return {ch: i for i, ch in enumerate(self.letters)}


def load_layout(name: str, directory: Path = DATASET_DIR / "swipe-5" / "layouts") -> Layout:
    raw = json.loads((directory / f"{name}.json").read_text(encoding="utf-8"))
    letters = raw["letters"]
    by_letter = {k["letter"]: k for k in raw["keys"]}
    assert sorted(by_letter) == sorted(letters), f"{name}: keys and letters differ"
    keys = np.array(
        [[by_letter[ch][f] for f in ("cx", "cy", "rx", "ry")] for ch in letters], dtype=np.float32
    )
    assert len(letters) <= MAX_KEYS
    return Layout(name, letters, keys)


def load_all() -> dict[str, Layout]:
    return {name: load_layout(name) for name in LAYOUT_NAMES}


def layout_table(layouts: dict[str, Layout]) -> tuple[np.ndarray, np.ndarray]:
    """[L, MAX_KEYS, 4] key table and [L, MAX_KEYS] mask, in LAYOUT_NAMES order."""
    table = np.zeros((len(LAYOUT_NAMES), MAX_KEYS, 4), dtype=np.float32)
    mask = np.zeros((len(LAYOUT_NAMES), MAX_KEYS), dtype=bool)
    for i, name in enumerate(LAYOUT_NAMES):
        keys = layouts[name].keys
        table[i, : len(keys)] = keys
        mask[i, : len(keys)] = True
    return table, mask
