#!/usr/bin/env python3
"""Join SCOWL word lists with Google Books Ngram and C4 counts into one weighted word list.

Usage: build_wordlist.py SCOWL_DIR NGRAM_TSV C4_TSV OUT_TSV [ABBREVIATIONS_TXT]
           [--web C4_CONTEXT_TSV --exclusions TXT --slurs SHA256 [--offensive LDNOOBW_EN]
            [--review OUT_TSV]]

SCOWL_DIR holds wl-35.txt … wl-80.txt (one word per line, each size including the
smaller ones), and for --web also wl-95.txt (US spelling) and other-95.txt (every
spelling and variant SCOWL knows). NGRAM_TSV and C4_TSV hold `token<TAB>count` lines
(case-sensitive); C4_CONTEXT_TSV is c4_count.py's context output.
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
      web         everyday words SCOWL lacks or has only at size 80 ("spacebar", "selfie",
                  "onboarding"), from C4 through the filters in `web_rows` (with --web;
                  user, 2026-11-22). Size 99 when SCOWL lacks the word. The keyboard's
                  lexicon takes every web word whatever its size.
      slang       minimal post-2019 slang and low-count chat abbreviations from `slang.txt`
                  (with --slang), weighted by total C4 count floored at `SLANG_FLOOR`.

Apart from web words, only SCOWL words are emitted, plus hyphenated words made of common SCOWL words: Ngram
supplies weights, not vocabulary (book OCR has too much junk to add words from it
unchecked). Standard library only.
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations

import argparse
import hashlib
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
# Web words (`web_rows`), counts over the 4 C4 shards (~500M words). Chosen on 2026-11-24 by
# reading the candidates; see docs/decisions.md.
WEB_MIN_C4 = 50  # about 1 use in 10 million words
WEB_MIN_DOCUMENTS = 25
WEB_MAX_PER_DOCUMENT = 5.0  # spam repeats its keywords on few pages
WEB_MIN_ENGLISH = 0.3  # share of uses next to an English function word (lexicon words: 5th percentile)
WEB_MIN_LOWERCASE = 0.6  # names and brands are mostly capitalised
WEB_MAX_SPLIT = 8.0  # "every time" ≥ 8× "everytime": a run-together, not a word
WEB_TYPO_RATIO = 20  # one slip from a word this many times as common: a typo
WEB_LENGTHS = range(3, 25)
# Short acronyms, initialisms, and chat slang ("omg", "obd", "pid", "bmp", "json", "gifs",
# "fomo", "lmao", "idk", "brb") appear mostly lowercase + ALL-CAPS (or "GIFs") with low
# Title-Case share, unlike brands/proper nouns ("Spotify", "Xbox"). Emitted lowercase.
WEB_ACRO_MAX_LENGTH = 6
WEB_ACRO_MIN_COMBINED = 0.70
WEB_ACRO_MIN_UPPER = 0.20
WEB_ACRO_MIN_LOWER = 0.02
WEB_ACRO_MIN_ENGLISH = 0.22
WEB_ACRO_TYPO_RATIO = 1000
NOT_IN_SCOWL = 99
SLANG_FLOOR = 60_000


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


class Context:
    """Lowercase C4 context counts (c4_count.py): uses, documents, English neighbours, split."""

    def __init__(self, path: Path) -> None:
        self.stats: dict[str, list[int]] = {}
        with path.open(encoding="utf-8") as f:
            for line in f:
                word, *numbers = line.rstrip("\n").split("\t")
                values = [int(n) for n in numbers]
                if word in self.stats:
                    self.stats[word] = [a + b for a, b in zip(self.stats[word], values)]
                else:
                    self.stats[word] = values

    def uses(self, word: str) -> int:
        return self.stats.get(word, [0])[0]


def one_slip(word: str) -> set[str]:
    """Spellings one slip away: a letter swapped, added, dropped or two letters transposed."""
    letters = "abcdefghijklmnopqrstuvwxyz"
    out = set()
    for i in range(len(word) + 1):
        out.update(word[:i] + c + word[i:] for c in letters)
        if i < len(word):
            out.add(word[:i] + word[i + 1 :])
            out.update(word[:i] + c + word[i + 1 :] for c in letters)
        if i < len(word) - 1:
            out.add(word[:i] + word[i + 1] + word[i] + word[i + 2 :])
    out.discard(word)
    return out


def web_rows(
    context: Context,
    rows: list[tuple[str, int, int, str]],
    size_of: dict[str, int],
    us_95: set[str],
    other_95: set[str],
    blocked: set[str],
    slur_hashes: set[str],
    c4: Counts,
    scale: float,
) -> tuple[list[tuple[str, int, int, str]], list[tuple[str, str, list[int]]]]:
    """Everyday words SCOWL lacks (or has only at size 80), from C4 web text (user, 2026-11-22).

    Web text is noisy, so a word must pass every filter: used often, on enough pages and not
    crammed into a few (spam); next to English function words often enough (foreign words and
    keyword spam aren't); lowercase mostly (names, brands) — or a short acronym/initialism/slang
    term (`WEB_ACRO_*`) used in lowercase + ALL-CAPS (or plural acronym like "GIFs") with low
    Title-Case share, emitted lowercase; letters only; not a run-together ("everytime"), a
    stretched word ("soooo"), a contraction without its apostrophe ("dont"), a slip of a much
    more common word ("teh"), or a British or variant spelling SCOWL knows (the dictionary is US
    spelling, variant level 1); not on the review's exclusion list, LDNOOBW's list or the slur
    hashes. Returns the new rows (replacing SCOWL size-80 rows of the same word) and every
    rejected candidate with its reason, for the review.
    """
    known: dict[str, int] = {}
    for word, _, size, _ in rows:
        key = word.lower()
        if size <= 80:
            known[key] = max(known.get(key, 0), context.uses(key))
    in_lexicon = {word.lower() for word, count, size, _ in rows if size <= 70}
    with_apostrophe = {word.replace("'", "") for word in in_lexicon if "'" in word}
    ngram_counts = {word: count for word, count, size, source in rows if size == 80 and source == "ngram"}
    added, rejected = [], []
    for word, (uses, documents, english, split) in context.stats.items():
        if uses < WEB_MIN_C4 or word in in_lexicon:
            continue
        reason = None
        if not (word.isascii() and word.isalpha() and len(word) in WEB_LENGTHS):
            continue
        low_share, acro_share, comb_share = casing_shares(c4, word)
        is_acronym = (
            len(word) <= WEB_ACRO_MAX_LENGTH
            and comb_share >= WEB_ACRO_MIN_COMBINED
            and acro_share >= WEB_ACRO_MIN_UPPER
            and low_share >= WEB_ACRO_MIN_LOWER
        )
        acro_only = is_acronym and low_share < WEB_MIN_LOWERCASE
        min_english = WEB_ACRO_MIN_ENGLISH if acro_only else WEB_MIN_ENGLISH
        typo_ratio = WEB_ACRO_TYPO_RATIO if acro_only else WEB_TYPO_RATIO
        if any(word[i] == word[i + 1] == word[i + 2] for i in range(len(word) - 2)):
            reason = "stretched"
        elif word in blocked or hashlib.sha256(word.encode()).hexdigest() in slur_hashes:
            reason = "excluded"
        elif word in other_95 and word not in us_95:
            reason = "variant"
        elif word in with_apostrophe:
            reason = "apostrophe"
        elif low_share < WEB_MIN_LOWERCASE and not is_acronym:
            reason = "capitalised"
        elif documents < WEB_MIN_DOCUMENTS or uses / documents > WEB_MAX_PER_DOCUMENT:
            reason = "few pages"
        elif english / uses < min_english:
            reason = "not English"
        elif split >= WEB_MAX_SPLIT * uses:
            reason = "two words"
        elif any(known.get(slip, 0) >= typo_ratio * uses for slip in one_slip(word)):
            reason = "typo"
        if reason:
            rejected.append((word, reason, [uses, documents, english, split]))
            continue
        if size_of.get(word) == 80:
            added.append((word, ngram_counts.get(word, round(uses * scale)), 80, "web"))
        else:
            added.append((word, round(uses * scale), NOT_IN_SCOWL, "web"))
    return added, rejected


def casing_shares(c4: Counts, word: str) -> tuple[float, float, float]:
    """Returns `(lower_share, acro_share, lower_share + acro_share)` across all C4 casings."""
    forms = c4.by_lower.get(word, [])
    total = sum(c4.counts[form] for form in forms)
    if not total:
        return 0.0, 0.0, 0.0
    lower_share = c4.counts.get(word, 0) / total
    plural_acro = c4.counts.get(word[:-1].upper() + "s", 0) if word.endswith("s") and len(word) >= 3 else 0
    acro_share = (c4.counts.get(word.upper(), 0) + plural_acro) / total
    return lower_share, acro_share, lower_share + acro_share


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


def slang_rows(
    path: Path,
    c4: Counts,
    rows: list[tuple[str, int, int, str]],
    scale: float,
    slur_hashes: set[str],
    removed: set[str],
) -> tuple[list[tuple[str, int, int, str]], set[str]]:
    """Minimal post-2019 slang and low-count chat abbreviations (`slang.txt`).

    Pre-2020 slang and acronyms are admitted automatically from C4 in `web_rows`; this keeps
    only post-2019 additions and abbreviations below C4's 50-use floor. Weights use total C4
    uses (lowercase + ALL-CAPS + Title-Case) floored at `SLANG_FLOOR` (log-scaled ~118/255).
    """
    in_lexicon = {word.lower() for word, _, size, source in rows if size <= 70 or source == "web"}
    size80 = {word.lower() for word, _, size, _ in rows if size == 80}
    added: list[tuple[str, int, int, str]] = []
    promoted: set[str] = set()
    seen: set[str] = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        word = line.split("#", 1)[0].strip().lower()
        if not word or not word.isascii() or not word.isalpha() or word in seen:
            continue
        seen.add(word)
        if word in in_lexicon or word in removed:
            continue
        if hashlib.sha256(word.encode()).hexdigest() in slur_hashes:
            continue
        if word in size80:
            promoted.add(word)
        c4_total = c4.counts.get(word, 0) + c4.counts.get(word.upper(), 0) + c4.counts.get(word.capitalize(), 0)
        weight = max(round(c4_total * scale), SLANG_FLOOR)
        added.append((word, weight, 50, "slang"))
    return added, promoted


def main() -> None:
    parser = argparse.ArgumentParser()
    for name in ("scowl_dir", "ngram", "c4", "out"):
        parser.add_argument(name, type=Path)
    parser.add_argument("abbreviations", type=Path, nargs="?")
    parser.add_argument("--web", type=Path, help="C4 context counts: add web words")
    parser.add_argument("--exclusions", type=Path, help="web words left out after review")
    parser.add_argument("--slurs", type=Path, help="SHA-256 of slurs, never added as web words")
    parser.add_argument("--offensive", type=Path, help="LDNOOBW's list, never added as web words")
    parser.add_argument("--review", type=Path, help="write web words and rejected candidates here")
    parser.add_argument("--slang", type=Path, help="minimal post-2019 slang list (slang.txt)")
    args = parser.parse_args()
    scowl_dir, ngram_path, c4_path, out_path = args.scowl_dir, args.ngram, args.c4, args.out
    abbreviations_path = args.abbreviations

    size_of: dict[str, int] = {}
    for size in SIZES:
        for line in (scowl_dir / f"wl-{size}.txt").read_text(encoding="utf-8").splitlines():
            word = line.strip()
            if word and word not in size_of:
                size_of[word] = size

    ngram = Counts(ngram_path, size_of)
    # Drop 2-letter Title-Case SCOWL entries (e.g. chemical symbols In/He/As/No/At/Be/Am/Re and
    # It/So/Is/Me) that collide with SCOWL size-35 function words, so Counts.get folds all
    # sentence-start Ngram/C4 occurrences into the lowercase word.
    folded_titles = sorted(
        w for w, size in size_of.items()
        if len(w) == 2 and w[0].isupper() and w[1].islower()
        and size > 35 and size_of.get(w.lower()) == 35
        and ngram.counts.get(w, 0) < ngram.counts.get(w.lower(), 0)
    )
    for w in folded_titles:
        del size_of[w]
    if folded_titles:
        print(f"folded {len(folded_titles)} 2-letter Title-Case SCOWL collisions: {' '.join(folded_titles)}", file=sys.stderr)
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
    if args.web:
        def words(path: Path | None) -> set[str]:
            if not path or not path.exists():
                return set()
            lines = path.read_text(encoding="utf-8").splitlines()
            return {line.split("#")[0].strip().lower() for line in lines} - {""}

        if not (args.offensive and args.offensive.exists()):
            print("warning: no LDNOOBW list (run scripts/fetch-offensive-words.sh, then this again)", file=sys.stderr)
        # Spellings the abbreviations list takes out ("!pm") stay out.
        lines = abbreviations_path.read_text(encoding="utf-8").splitlines() if abbreviations_path else []
        removed = {token[1:].lower() for line in lines if not line.startswith("#") for token in line.split()
                   if token.startswith("!")}
        blocked = words(args.exclusions) | words(args.offensive) | removed
        slur_hashes = {line for line in words(args.slurs) if len(line) == 64}
        added, rejected = web_rows(
            Context(args.web), rows, size_of,
            set((scowl_dir / "wl-95.txt").read_text(encoding="utf-8").split()),
            set((scowl_dir / "other-95.txt").read_text(encoding="utf-8").split()),
            blocked, slur_hashes, c4, scale,
        )
        promoted = {word for word, _, size, _ in added if size == 80}
        rows[:] = [row for row in rows if not (row[0] in promoted and row[2] == 80)]
        rows.extend(added)
        if args.review:
            with args.review.open("w", encoding="utf-8") as out:
                out.write("word\tverdict\tcount\tc4_uses\tdocuments\tenglish\tsplit\n")
                verdicts = [(w, "added" if s == NOT_IN_SCOWL else "added (SCOWL 80)", str(c)) for w, c, s, _ in added]
                verdicts += [(w, reason, "") for w, reason, _ in rejected]
                context = Context(args.web)
                for word, verdict, count in sorted(verdicts, key=lambda v: -context.uses(v[0])):
                    u, d, e, sp = context.stats[word]
                    out.write(f"{word}\t{verdict}\t{count}\t{u}\t{d}\t{e / u:.2f}\t{sp}\n")
    if args.slang and args.slang.exists():
        lines = abbreviations_path.read_text(encoding="utf-8").splitlines() if abbreviations_path else []
        removed = {token[1:].lower() for line in lines if not line.startswith("#") for token in line.split()
                   if token.startswith("!")}
        slur_hashes = set()
        if args.slurs and args.slurs.exists():
            slur_lines = args.slurs.read_text(encoding="utf-8").splitlines()
            slur_hashes = {
                line.split("#")[0].strip().lower() for line in slur_lines
                if len(line.split("#")[0].strip()) == 64
            }
        slang_added, promoted_slang = slang_rows(args.slang, c4, rows, scale, slur_hashes, removed)
        if promoted_slang:
            rows[:] = [row for row in rows if not (row[0].lower() in promoted_slang and row[2] == 80)]
        rows.extend(slang_added)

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
