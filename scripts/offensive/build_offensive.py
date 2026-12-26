"""Builds the keyboard's OffensiveWords*.tsv files (see scripts/fetch-offensive-words.sh).

Usage:
  English:   build_offensive.py <LDNOOBW en> <dictionary en-US.tsv> <slurs.sha256> <everyday.txt> <out>
  Multilang: build_offensive.py --multilang <scope> <LDNOOBW file> <slurs-multilang.sha256> <out> [--everyday <file>] [--opencc-chars <file>]

Output lines: "<spelling>\t<slur|profanity>". LDNOOBW phrases are dropped (a swipe is one word).
English keeps only words the dictionary has; multilang keeps NFC single-word letter tokens and
classifies hashes in slurs-multilang.sha256 for <scope> as "slur" (others as "profanity").
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations
import hashlib
import sys
import unicodedata


def lines(path: str) -> list[str]:
    with open(path, encoding="utf-8") as handle:
        return [line.strip() for line in handle if line.strip() and not line.startswith("#")]


def lower_for(word: str, lang: str) -> str:
    norm = unicodedata.normalize("NFC", word)
    if lang == "th":
        return norm.replace("\u0e4d\u0e32", "\u0e33")
    if lang in ("tr", "az"):
        return norm.replace("İ", "i").replace("I", "ı").lower()
    return norm.lower()


def is_multilang_word_char(ch: str, lang: str) -> bool:
    if ch.isalpha() or ch in "-'":
        return True
    return lang == "th" and 0x0E01 <= ord(ch) <= 0x0E4E


def build_english(ldnoobw: str, dictionary: str, slur_file: str, everyday_file: str, out: str) -> None:
    slur_hashes = set(lines(slur_file))
    everyday = set(lines(everyday_file))
    listed = {word.lower() for word in lines(ldnoobw) if " " not in word and word.replace("-", "").isalpha()}

    spellings: dict[str, set[str]] = {}
    for line in lines(dictionary):
        word = line.split("\t")[0]
        spellings.setdefault(word.lower(), set()).add(word)

    levels: dict[str, str] = {}
    for lower, found in spellings.items():
        if hashlib.sha256(lower.encode()).hexdigest() in slur_hashes:
            level = "slur"
        elif lower in listed and lower not in everyday:
            level = "profanity"
        else:
            continue
        for spelling in found:
            levels[spelling] = level

    with open(out, "w", encoding="utf-8") as handle:
        for word in sorted(levels):
            handle.write(f"{word}\t{levels[word]}\n")
    counts = {key: sum(val == key for val in levels.values()) for key in ("slur", "profanity")}
    print(f"OffensiveWords.tsv: {counts['slur']} slur and {counts['profanity']} profanity spellings")


def load_opencc_chars(path: str) -> dict[int, str]:
    mapping: dict[int, str] = {}
    for raw in lines(path):
        if "\t" not in raw:
            continue
        src, dst = raw.split("\t", 1)
        target = dst.split()[0]
        if len(src) == 1 and target and target != src:
            mapping[ord(src)] = target
    return str.maketrans(mapping)


def build_multilang(
    scope: str,
    ldnoobw: str,
    slur_file: str,
    out: str,
    everyday_file: str | None = None,
    opencc_chars_file: str | None = None,
) -> None:
    slur_hashes: set[str] = set()
    for line in lines(slur_file):
        parts = line.split("\t")
        if len(parts) == 2 and parts[0] == scope:
            slur_hashes.add(parts[1])
    everyday = {lower_for(word, scope) for word in lines(everyday_file)} if everyday_file else set()
    char_table = load_opencc_chars(opencc_chars_file) if opencc_chars_file else None

    levels: dict[str, str] = {}
    for raw in lines(ldnoobw):
        word = unicodedata.normalize("NFC", raw)
        if scope == "th":
            word = word.replace("\u0e4d\u0e32", "\u0e33")
        if char_table is not None:
            word = word.translate(char_table)
        if not word or " " in word or not all(is_multilang_word_char(ch, scope) for ch in word):
            continue
        low = lower_for(word, scope)
        if low in everyday:
            continue
        digest = hashlib.sha256(low.encode("utf-8")).hexdigest()
        levels[low] = "slur" if digest in slur_hashes else "profanity"

    with open(out, "w", encoding="utf-8") as handle:
        for word in sorted(levels):
            handle.write(f"{word}\t{levels[word]}\n")
    counts = {key: sum(val == key for val in levels.values()) for key in ("slur", "profanity")}
    print(f"OffensiveWords-{scope}.tsv: {counts['slur']} slur and {counts['profanity']} profanity spellings")


def parse_multilang_args(args: list[str]) -> tuple[str, str, str, str, str | None, str | None]:
    scope, ldnoobw, slur_file, out = args[:4]
    everyday_file = None
    opencc_chars_file = None
    idx = 4
    while idx < len(args):
        if args[idx] == "--everyday" and idx + 1 < len(args):
            everyday_file = args[idx + 1]
            idx += 2
        elif args[idx] == "--opencc-chars" and idx + 1 < len(args):
            opencc_chars_file = args[idx + 1]
            idx += 2
        else:
            raise SystemExit(__doc__)
    return scope, ldnoobw, slur_file, out, everyday_file, opencc_chars_file


if len(sys.argv) >= 6 and sys.argv[1] == "--multilang":
    build_multilang(*parse_multilang_args(sys.argv[2:]))
elif len(sys.argv) == 6:
    build_english(*sys.argv[1:])
else:
    raise SystemExit(__doc__)
