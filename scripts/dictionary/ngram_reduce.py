#!/usr/bin/env python3
"""Reduce one Google Books Ngram v3 1-gram shard to a small word-count file.

Reads the gzipped shard on stdin (piped straight from curl, so the ~270 MB file is
never stored), hashes the compressed bytes, and writes `token<TAB>count` lines for
tokens that look like words, with counts summed over a range of years.

Usage: ngram_reduce.py FIRST_YEAR LAST_YEAR MIN_COUNT OUT_TSV SHA_OUT < shard.gz

The SHA-256 of the compressed input goes to SHA_OUT so the caller can check it
against the pinned value. Standard library only. Part of scripts/fetch-dictionary.sh.
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations

import hashlib
import re
import sys
import zlib

# Letters (including accented Latin), with inner apostrophes, hyphens or periods.
# Rejects POS-tagged duplicates ("run_VERB"), bare tags ("_NOUN_"), numbers and
# punctuation.
WORD = re.compile(r"^[^\W\d_](?:[^\W\d_]|['’.-](?=[^\W\d_]))*\.?$")


def main() -> None:
    first, last, min_count = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
    out_path, sha_path = sys.argv[4], sys.argv[5]

    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    pending = b""
    kept = 0

    with open(out_path, "w", encoding="utf-8") as out:

        def handle(line: bytes) -> None:
            nonlocal kept
            parts = line.decode("utf-8", "replace").split("\t")
            token = parts[0]
            if len(token) > 40 or not WORD.match(token):
                return
            total = 0
            for field in parts[1:]:
                year, count, _volumes = field.split(",")
                y = int(year)
                if first <= y <= last:
                    total += int(count)
            if total >= min_count:
                out.write(f"{token}\t{total}\n")
                kept += 1

        def inflate_all(chunk: bytes) -> bytes:
            # The shards may be multi-member gzip files; start a new decoder at each member.
            nonlocal inflate
            out = inflate.decompress(chunk)
            while inflate.eof and inflate.unused_data:
                rest = inflate.unused_data
                inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
                out += inflate.decompress(rest)
            return out

        while chunk := sys.stdin.buffer.read(1 << 20):
            digest.update(chunk)
            data = pending + inflate_all(chunk)
            lines = data.split(b"\n")
            pending = lines.pop()
            for line in lines:
                if line:
                    handle(line)
        if not inflate.eof:
            # A failed download (curl's exit status is lost in the pipe) shows up here.
            sys.exit("error: gzip stream ended early")
        data = pending + inflate.flush()
        for line in data.split(b"\n"):
            if line:
                handle(line)

    with open(sha_path, "w", encoding="utf-8") as f:
        f.write(digest.hexdigest() + "\n")
    print(f"kept {kept} tokens", file=sys.stderr)


if __name__ == "__main__":
    main()
