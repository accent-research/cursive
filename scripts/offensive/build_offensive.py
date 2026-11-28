"""Builds the keyboard's OffensiveWords.tsv (see scripts/fetch-offensive-words.sh).

Usage: build_offensive.py <LDNOOBW en> <dictionary en-US.tsv> <slurs.sha256> <everyday.txt> <out>

Output lines: "<dictionary spelling>\t<slur|profanity>". Only words the dictionary has (user,
2026-11-20: nothing is added to it); LDNOOBW's phrases are dropped (a swipe is one word).
Slurs: dictionary words whose lowercase SHA-256 is in slurs.sha256. Profanity: LDNOOBW's other
single words, but those in everyday.txt.
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations
import hashlib
import sys


def lines(path):
    with open(path, encoding="utf-8") as f:
        return [l.strip() for l in f if l.strip() and not l.startswith("#")]


ldnoobw, dictionary, slur_file, everyday_file, out = sys.argv[1:]
slur_hashes = set(lines(slur_file))
everyday = set(lines(everyday_file))
listed = {w.lower() for w in lines(ldnoobw) if " " not in w and w.replace("-", "").isalpha()}

spellings = {}  # lowercase → dictionary spellings
for line in lines(dictionary):
    word = line.split("\t")[0]
    spellings.setdefault(word.lower(), set()).add(word)

levels = {}
for lower, found in spellings.items():
    if hashlib.sha256(lower.encode()).hexdigest() in slur_hashes:
        level = "slur"
    elif lower in listed and lower not in everyday:
        level = "profanity"
    else:
        continue
    for spelling in found:
        levels[spelling] = level

with open(out, "w", encoding="utf-8") as f:
    for word in sorted(levels):
        f.write(f"{word}\t{levels[word]}\n")
counts = {k: sum(v == k for v in levels.values()) for k in ("slur", "profanity")}
print(f"OffensiveWords.tsv: {counts['slur']} slur and {counts['profanity']} profanity spellings")
