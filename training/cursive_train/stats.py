"""Counts per source, layout and language from the caches (aggregate numbers only).

    uv run python -m cursive_train.stats
"""

from collections import Counter

import numpy as np

from .data import DISTANCE_CODE, LANGUAGES, SOURCES, SwipeSet
from .layouts import LAYOUT_NAMES
from .paths import CACHE_DIR


def main():
    for source in SOURCES:
        if not (CACHE_DIR / f"{source}.npz").exists():
            continue
        data = SwipeSet.load(source)
        coded = data.distance >= DISTANCE_CODE
        print(f"{source}: {len(data):,} swipes, distance codes {coded.sum():,}, sessions {len(np.unique(data.session)):,}")
        by = Counter(zip(data.layout.tolist(), data.language.tolist()))
        if len(by) > 1:
            for (lay, lang), n in by.most_common():
                print(f"  {LAYOUT_NAMES[lay]:18} {LANGUAGES[lang]:5} {n:7,}")


if __name__ == "__main__":
    main()
