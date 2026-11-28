"""Builds the keyboard's emoji list (`CursiveKeyboard/Emoji/Emoji.tsv`) from Unicode's
`emoji-test.txt` and CLDR's English annotations (names and search keywords). Run by
`scripts/fetch-emoji.sh`; standard library only.

One line per emoji the picker shows, in Unicode's recommended (CLDR) order:
    category <TAB> emoji <TAB> name <TAB> keywords (|-separated) <TAB> skin tones
`category` is one of the picker's pages (Apple's order, with Unicode's "Smileys & Emotion"
and "People & Body" on one page). `skin tones` is empty, or 5 variants (light to dark) for
one person, or 25 for two (row = the first person's tone, column = the second's), space-
separated. Skin-tone variants and Unicode's components (bare tones, hair) get no line of
their own; hair styles ("man: red hair") are emoji of their own, as on Apple's keyboard.

    python3 build_emoji.py <emoji-test.txt> <annotations.json> <annotationsDerived.json> <out.tsv>
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations

import json
import re
import sys

CATEGORIES = {
    "Smileys & Emotion": "people",
    "People & Body": "people",
    "Animals & Nature": "nature",
    "Food & Drink": "food",
    "Activities": "activities",
    "Travel & Places": "travel",
    "Objects": "objects",
    "Symbols": "symbols",
    "Flags": "flags",
}
ORDER = ["people", "nature", "food", "activities", "travel", "objects", "symbols", "flags"]
TONES = ["light skin tone", "medium-light skin tone", "medium skin tone", "medium-dark skin tone", "dark skin tone"]
LINE = re.compile(r"^([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*(\S+)\s+E[\d.]+\s+(.*)$")


def split_tones(name: str) -> tuple[str, list[int]]:
    """("thumbs up: light skin tone") → ("thumbs up", [0]); other qualifiers stay in the name."""
    if ": " not in name:
        return name, []
    head, tail = name.split(": ", 1)
    parts = [p.strip() for p in tail.split(",")]
    tones = [TONES.index(p) for p in parts if p in TONES]
    rest = [p for p in parts if p not in TONES]
    return (head + ": " + ", ".join(rest) if rest else head), tones


def main(test_path, ann_path, derived_path, out_path):
    notes = {}
    for path in (derived_path, ann_path):  # the hand-written annotations win
        data = json.load(open(path, encoding="utf-8"))
        notes.update(next(iter(data.values()))["annotations"])

    def note(emoji):
        return notes.get(emoji) or notes.get(emoji.replace("️", "")) or {}

    entries, by_name, group = [], {}, None
    variants: dict[str, dict[tuple[int, int], str]] = {}
    for line in open(test_path, encoding="utf-8"):
        if line.startswith("# group: "):
            group = line[9:].strip()
            continue
        m = LINE.match(line)
        if not m or group not in CATEGORIES:
            continue
        emoji, name = m.group(2), m.group(3)
        base, tones = split_tones(name)
        if tones:
            key = (tones[0], tones[-1])  # one tone: both people (or the one person) have it
            variants.setdefault(base, {})[key] = emoji
            continue
        by_name[base] = len(entries)
        entries.append([CATEGORIES[group], emoji, name])

    # "kiss: person, person, light skin tone, …" belongs to "kiss" (its base has no qualifier).
    for base in [b for b in variants if b not in by_name and b.split(": ")[0] in by_name]:
        variants.setdefault(base.split(": ")[0], {}).update(variants.pop(base))
    lines, counts = [], {}
    for category, emoji, name in sorted(entries, key=lambda e: ORDER.index(e[0])):
        info = note(emoji)
        title = (info.get("tts") or [name])[0]
        keywords = [k for k in info.get("default", []) if k != title]
        tones = variants.get(name, {})
        if any(a != b for a, b in tones):
            row = [tones[(a, b)] for a in range(5) for b in range(5)]
        else:
            row = [tones[(a, a)] for a in range(5)] if tones else []
        counts[len(row)] = counts.get(len(row), 0) + 1
        clean = lambda s: s.replace("\t", " ").replace("|", "/")
        lines.append("\t".join([category, emoji, clean(title), "|".join(map(clean, keywords)), " ".join(row)]))
    missing = set(variants) - set(by_name)
    if missing:
        sys.exit(f"skin-tone variants without a base emoji: {sorted(missing)[:5]}")
    with open(out_path, "w", encoding="utf-8") as out:
        out.write("\n".join(lines) + "\n")
    print(f"{len(lines)} emoji; with skin tones: {counts.get(5, 0)} one person, {counts.get(25, 0)} two")


if __name__ == "__main__":
    main(*sys.argv[1:5])
