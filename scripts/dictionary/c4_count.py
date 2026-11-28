#!/usr/bin/env python3
"""Count word tokens in one C4 (allenai/c4, `en`) shard, keeping apostrophes.

Google Books Ngram merges or splits contractions ("don't" becomes "do not", "it's"
becomes "it 's"), so it can't weight them. C4 is web text with contractions intact;
the dictionary build uses these counts only for apostrophe words, scaled to Ngram
units (see build_wordlist.py).

Reads the gzipped JSON Lines shard on stdin (streamed from curl), hashes the
compressed bytes, and writes `token<TAB>count` for tokens seen at least MIN_COUNT
times. Curly apostrophes are normalised to '.

It also writes CONTEXT_TSV, for lowercased tokens seen at least MIN_COUNT times:
`token<TAB>count<TAB>documents<TAB>english<TAB>split`, which build_wordlist.py uses to
judge words SCOWL lacks (web text is noisy; see `web_rows` there):
  documents  how many documents use it (spam repeats a word on few pages)
  english    uses next to a common English function word ("the", "to", "your" …):
             low for foreign words and keyword spam
  split      uses written as two words ("every time" for "everytime"), counted once the
             joined spelling has been seen in the shard

Usage: c4_count.py MIN_COUNT OUT_TSV SHA_OUT CONTEXT_TSV < c4-train.NNNNN-of-01024.json.gz
Standard library only. Part of scripts/fetch-dictionary.sh.
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations

import hashlib
import json
import re
import sys
import zlib
from collections import Counter

# Letters with inner apostrophes or hyphens ("don't", "o'clock", "e-mail"); a trailing
# "s'" possessive keeps its apostrophe ("players'").
TOKEN = re.compile(r"[^\W\d_]+(?:['-][^\W\d_]+)*'?")
# Function words that are English only ("a", "in", "die", "on" are words in other languages too).
ENGLISH = frozenset(
    "the to of and is for with that this your my our was are be have has it you we they will can "
    "from by at an or not".split()
)


def main() -> None:
    min_count, out_path, sha_path, context_path = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    counts: Counter[str] = Counter()
    lower: Counter[str] = Counter()
    documents: Counter[str] = Counter()
    english: Counter[str] = Counter()
    split: Counter[str] = Counter()
    pending = b""

    def handle(line: bytes) -> None:
        text = json.loads(line)["text"].replace("’", "'").replace("‘", "'")
        found = TOKEN.findall(text)
        counts.update(found)
        words = [token.lower() for token in found]
        lower.update(words)
        documents.update(set(words))
        last = len(words) - 1
        for i, word in enumerate(words):
            if (i > 0 and words[i - 1] in ENGLISH) or (i < last and words[i + 1] in ENGLISH):
                english[word] += 1
            if i < last and (joined := word + words[i + 1]) in lower:
                split[joined] += 1

    while chunk := sys.stdin.buffer.read(1 << 20):
        digest.update(chunk)
        data = pending + inflate.decompress(chunk)
        while inflate.eof and inflate.unused_data:
            rest = inflate.unused_data
            inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
            data += inflate.decompress(rest)
        lines = data.split(b"\n")
        pending = lines.pop()
        for line in lines:
            if line:
                handle(line)
    if not inflate.eof:
        sys.exit("error: gzip stream ended early")
    for line in (pending + inflate.flush()).split(b"\n"):
        if line:
            handle(line)

    with open(out_path, "w", encoding="utf-8") as out:
        for token, n in counts.items():
            # A trailing apostrophe is only kept for plural possessives ("players'").
            if token.endswith("'") and not token.endswith("s'"):
                continue
            if n >= min_count:
                out.write(f"{token}\t{n}\n")
    with open(context_path, "w", encoding="utf-8") as out:
        for word, n in lower.items():
            if n >= min_count:
                out.write(f"{word}\t{n}\t{documents[word]}\t{english[word]}\t{split[word]}\n")
    with open(sha_path, "w", encoding="utf-8") as f:
        f.write(digest.hexdigest() + "\n")
    print(f"{sum(counts.values())} tokens, {len(counts)} distinct", file=sys.stderr)


if __name__ == "__main__":
    main()
