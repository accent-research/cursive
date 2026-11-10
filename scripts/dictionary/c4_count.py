#!/usr/bin/env python3
"""Count word tokens in one C4 (allenai/c4, `en`) shard, keeping apostrophes.

Google Books Ngram merges or splits contractions ("don't" becomes "do not", "it's"
becomes "it 's"), so it can't weight them. C4 is web text with contractions intact;
the dictionary build uses these counts only for apostrophe words, scaled to Ngram
units (see build_wordlist.py).

Reads the gzipped JSON Lines shard on stdin (streamed from curl), hashes the
compressed bytes, and writes `token<TAB>count` for tokens seen at least MIN_COUNT
times. Curly apostrophes are normalised to '.

Usage: c4_count.py MIN_COUNT OUT_TSV SHA_OUT < c4-train.NNNNN-of-01024.json.gz
Standard library only. Part of scripts/fetch-dictionary.sh.
"""

import hashlib
import json
import re
import sys
import zlib
from collections import Counter

# Letters with inner apostrophes or hyphens ("don't", "o'clock", "e-mail"); a trailing
# "s'" possessive keeps its apostrophe ("players'").
TOKEN = re.compile(r"[^\W\d_]+(?:['-][^\W\d_]+)*'?")


def main() -> None:
    min_count, out_path, sha_path = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    counts: Counter[str] = Counter()
    pending = b""

    def handle(line: bytes) -> None:
        text = json.loads(line)["text"].replace("’", "'").replace("‘", "'")
        counts.update(TOKEN.findall(text))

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
    with open(sha_path, "w", encoding="utf-8") as f:
        f.write(digest.hexdigest() + "\n")
    print(f"{sum(counts.values())} tokens, {len(counts)} distinct", file=sys.stderr)


if __name__ == "__main__":
    main()
