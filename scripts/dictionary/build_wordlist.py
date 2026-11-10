#!/usr/bin/env python3
"""Join SCOWL word lists with Google Books Ngram counts into one weighted word list.

Usage: build_wordlist.py SCOWL_DIR NGRAM_TSV OUT_TSV

SCOWL_DIR holds wl-35.txt … wl-80.txt (one word per line, each size including the
smaller ones). NGRAM_TSV holds `token<TAB>count` lines (case-sensitive). The output
is `word<TAB>count<TAB>size<TAB>source`, most frequent first, where
  - size is the smallest SCOWL size containing the word (35 = most common),
  - source is `ngram` when the count comes from the Ngram data, or `estimate` when
    the word has no usable count (contractions and possessives, which Ngram v3
    splits into separate tokens, and rare words) and gets a floor for its size.

Only SCOWL words are emitted: Ngram supplies weights, not vocabulary (book OCR
has too much junk to add words from it unchecked). Standard library only.
"""

import statistics
import sys
from collections import defaultdict
from pathlib import Path

SIZES = [35, 50, 60, 70, 80]
# Floor for words without a count: this percentile of the counted words of the same size.
FLOOR_PERCENTILE = 25


def main() -> None:
    scowl_dir, ngram_path, out_path = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])

    size_of: dict[str, int] = {}
    for size in SIZES:
        for line in (scowl_dir / f"wl-{size}.txt").read_text(encoding="utf-8").splitlines():
            word = line.strip()
            if word and word not in size_of:
                size_of[word] = size

    counts: dict[str, int] = defaultdict(int)
    with ngram_path.open(encoding="utf-8") as f:
        for line in f:
            token, count = line.rstrip("\n").split("\t")
            counts[token.replace("’", "'")] += int(count)

    # Case folding: a lowercase SCOWL word also gets the counts of its capitalised
    # forms (sentence starts, headings), unless that form is its own SCOWL entry
    # ("Polish" vs "polish", "March" vs "march").
    by_lower: dict[str, list[str]] = defaultdict(list)
    for token in counts:
        by_lower[token.lower()].append(token)

    def count_for(word: str) -> int:
        if word != word.lower():
            return counts.get(word, 0)
        return sum(
            counts[form] for form in by_lower.get(word, []) if form == word or form not in size_of
        )

    rows = []
    missing: list[str] = []
    for word, size in size_of.items():
        c = count_for(word)
        if c > 0:
            rows.append((word, c, size, "ngram"))
        else:
            missing.append(word)

    floors = {}
    for size in SIZES:
        sample = [c for _, c, s, _ in rows if s == size]
        floors[size] = (
            int(statistics.quantiles(sample, n=100)[FLOOR_PERCENTILE - 1]) if len(sample) > 100 else 1
        )
    for word in missing:
        rows.append((word, max(1, floors[size_of[word]]), size_of[word], "estimate"))

    rows.sort(key=lambda r: (-r[1], r[0]))
    with out_path.open("w", encoding="utf-8") as out:
        for word, c, size, source in rows:
            out.write(f"{word}\t{c}\t{size}\t{source}\n")

    print(
        f"{len(rows)} words ({len(rows) - len(missing)} with Ngram counts, "
        f"{len(missing)} estimated); floors by size: {floors}",
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
