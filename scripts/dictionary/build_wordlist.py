#!/usr/bin/env python3
"""Join SCOWL word lists with Google Books Ngram and C4 counts into one weighted word list.

Usage: build_wordlist.py SCOWL_DIR NGRAM_TSV C4_TSV OUT_TSV [ABBREVIATIONS_TXT]

SCOWL_DIR holds wl-35.txt … wl-80.txt (one word per line, each size including the
smaller ones). NGRAM_TSV and C4_TSV hold `token<TAB>count` lines (case-sensitive).
The output is `word<TAB>count<TAB>size<TAB>source`, most frequent first, where
  - size is the smallest SCOWL size containing the word (35 = most common),
  - count is in Google Books Ngram units (uses in 2000–2019 books),
  - source says where the count came from:
      ngram       Google Books Ngram (words without apostrophes)
      c4          words with apostrophes: Google's corpora merge or split them
                  ("don't" becomes "do not", "it's" becomes "it 's"), so these use
                  C4 web-text counts times the median Ngram/C4 ratio of common words
      possessive  rare "X's" words: Ngram count of X times the overall C4 rate of
                  X's per X
      estimate    no usable count: a floor for the word's size (25th percentile of
                  the counted words of that size)
      abbrev      abbreviations with periods ("e.g.", "Mr."), from our own list
                  (`abbreviations.txt`) with Ngram counts, see `abbreviation_rows`
      hyphen      hyphenated words ("built-in", "t-shirt"), which SCOWL leaves out (spell
                  checkers check the parts): C4 counts scaled like apostrophe words, see
                  `hyphenated_rows`

Only SCOWL words are emitted, plus hyphenated words made of common SCOWL words: Ngram
supplies weights, not vocabulary (book OCR has too much junk to add words from it
unchecked). Standard library only.
"""

import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path

SIZES = [35, 50, 60, 70, 80]
# Floor for words without a count: this percentile of the counted words of the same size.
FLOOR_PERCENTILE = 25
# Fewer C4 uses than this and an apostrophe word counts as unseen.
C4_MIN_COUNT = 5
# Hyphenated words: used at least this often in the C4 sample, every part a SCOWL word
# of at most this size, 2 to 4 parts. Below ~300 uses the sample turns up junk
# ("rd-party", "e-m"); at 300 it's ~1,200 clean words (checked 2026-11-11).
HYPHEN_MIN_C4 = 300
HYPHEN_MAX_PART_SIZE = 70
HYPHEN_MAX_PARTS = 4


class Counts:
    """Case-sensitive token counts with SCOWL-aware case folding.

    A lowercase SCOWL word also gets the counts of its capitalised forms (sentence
    starts, headings), unless that form is its own SCOWL entry ("Polish" vs
    "polish", "March" vs "march").
    """

    def __init__(self, path: Path, size_of: dict[str, int]) -> None:
        self.counts: dict[str, int] = defaultdict(int)
        with path.open(encoding="utf-8") as f:
            for line in f:
                token, count = line.rstrip("\n").split("\t")
                self.counts[token.replace("’", "'")] += int(count)
        self.by_lower: dict[str, list[str]] = defaultdict(list)
        for token in self.counts:
            self.by_lower[token.lower()].append(token)
        self.size_of = size_of

    def get(self, word: str) -> int:
        if word != word.lower():
            return self.counts.get(word, 0)
        return sum(
            self.counts[form]
            for form in self.by_lower.get(word, [])
            if form == word or form not in self.size_of
        )


def hyphenated_rows(c4: Counts, size_of: dict[str, int], scale: float) -> list[tuple[str, int, int, str]]:
    """Hyphenated words from C4: lowercase, every part a common SCOWL word, used often.

    The keyboard ignores hyphens when matching swipes, so "e-mail" and "email" are the same
    swipe. A hyphenated word is left out when its joined-up spelling is a SCOWL word at
    least as common in C4 (user, 2026-11-11: the more common spelling should win), so
    swiping "email" keeps giving "email". Where the hyphenated form is more common
    ("co-op" over "coop"), both stay and it ranks first.
    """
    rows = []
    for token in list(c4.counts):
        if "-" not in token or token != token.lower() or token in size_of:
            continue
        parts = token.split("-")
        if not 2 <= len(parts) <= HYPHEN_MAX_PARTS:
            continue
        sizes = [size_of.get(part) for part in parts]
        if any(size is None or size > HYPHEN_MAX_PART_SIZE for size in sizes):
            continue
        count = c4.get(token)
        if count < HYPHEN_MIN_C4:
            continue
        joined = "".join(parts)
        if joined in size_of and c4.get(joined) >= count:
            continue
        rows.append((token, round(count * scale), max(sizes), "hyphen"))
    return rows


def abbreviation_rows(
    path: Path, ngram: Counts, rows: list[tuple[str, int, int, str]]
) -> list[tuple[str, int, int, str]]:
    """Abbreviations with periods from `path`, weighted by their Ngram counts.

    The keyboard ignores periods (and apostrophes and hyphens) when matching a swipe, so an
    abbreviation shares its swipe with any word of the same letters. It's ranked below a
    common everyday word there (lowercase, SCOWL size 35: "a.m." under "am", "U.S." under
    "us", "Wed." under "wed" and "we'd"); against anything else (the bare abbreviation as
    SCOWL lists it, "Mr", "dr", "Eg", "IE") it keeps its own count, so "Mr.", "e.g." and
    "etc." usually come first.
    """
    def letters_key(word: str) -> str:
        return "".join(ch for ch in word.lower() if ch not in ".'’-")

    counts = {word: count for word, count, _, _ in rows}
    common = {word for word, _, size, _ in rows if size == 35 and word == word.lower()}
    by_letters: dict[str, list[str]] = defaultdict(list)
    for word in counts:
        by_letters[letters_key(word)].append(word)
    added = []
    skipped = []
    removed: set[str] = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        spellings = [s for s in line.split() if not s.startswith("!")]
        removed.update(s[1:] for s in line.split() if s.startswith("!"))
        if not spellings or spellings[0].startswith("#") or spellings[0] in counts:
            continue
        # Other ways of writing it ("A.M. a.m.") add their counts.
        abbreviation = spellings[0]
        count = sum(ngram.get(spelling) for spelling in spellings)
        if count <= 0:
            skipped.append(abbreviation)
            continue
        others = [counts[w] for w in by_letters.get(letters_key(abbreviation), []) if w in common]
        if others:
            count = min(count, min(others) // 2)
        added.append((abbreviation, max(count, 1), 50, "abbrev"))
    if skipped:
        print(f"abbreviations without an Ngram count, skipped: {' '.join(skipped)}", file=sys.stderr)
    # Spellings marked ! ("!pm") leave the dictionary: the abbreviation replaces them.
    rows[:] = [row for row in rows if row[0] not in removed]
    return added


def main() -> None:
    scowl_dir, ngram_path, c4_path, out_path = (Path(a) for a in sys.argv[1:5])
    abbreviations_path = Path(sys.argv[5]) if len(sys.argv) > 5 else None

    size_of: dict[str, int] = {}
    for size in SIZES:
        for line in (scowl_dir / f"wl-{size}.txt").read_text(encoding="utf-8").splitlines():
            word = line.strip()
            if word and word not in size_of:
                size_of[word] = size

    ngram = Counts(ngram_path, size_of)
    c4 = Counts(c4_path, size_of)

    # Scale C4 counts to Ngram units: median ratio over common apostrophe-free words.
    anchors = sorted(
        (w for w in size_of if "'" not in w and c4.get(w) >= 1000 and ngram.get(w) > 0),
        key=lambda w: -c4.get(w),
    )[:5000]
    scale = statistics.median(ngram.get(w) / c4.get(w) for w in anchors)

    # Overall rate of "X's" per "X" in C4, for possessives too rare to count directly.
    hosts = [w[:-2] for w in size_of if w.endswith("'s") and w[:-2] in size_of]
    host_total = sum(c4.get(h) for h in hosts if c4.get(h) >= 100)
    poss_total = sum(c4.get(h + "'s") for h in hosts if c4.get(h) >= 100)
    poss_rate = poss_total / host_total if host_total else 0.0

    rows = []
    missing: list[str] = []
    for word, size in size_of.items():
        if "'" in word:
            if c4.get(word) >= C4_MIN_COUNT:
                rows.append((word, round(c4.get(word) * scale), size, "c4"))
            elif word.endswith("'s") and ngram.get(word[:-2]) * poss_rate >= 1:
                rows.append((word, round(ngram.get(word[:-2]) * poss_rate), size, "possessive"))
            else:
                missing.append(word)
            continue
        c = ngram.get(word)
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
    # After the floors, which are for SCOWL words only.
    rows.extend(hyphenated_rows(c4, size_of, scale))
    if abbreviations_path:
        rows.extend(abbreviation_rows(abbreviations_path, ngram, rows))

    rows.sort(key=lambda r: (-r[1], r[0]))
    with out_path.open("w", encoding="utf-8") as out:
        for word, c, size, source in rows:
            out.write(f"{word}\t{c}\t{size}\t{source}\n")

    sources = Counter(r[3] for r in rows)
    print(
        f"{len(rows)} words: {dict(sources)}; C4→Ngram scale {scale:.2f}, "
        f"possessive rate {poss_rate:.4f}, floors by size {floors}",
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
