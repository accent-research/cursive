"""Drops a PNG's eXIf chunk (its EXIF tags, such as orientation): strip_exif.py <file.png>."""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations
import struct
import sys

path = sys.argv[1]
data = open(path, "rb").read()
out, index = data[:8], 8
while index < len(data):
    length = struct.unpack(">I", data[index : index + 4])[0]
    chunk = data[index : index + 12 + length]
    if chunk[4:8] != b"eXIf":
        out += chunk
    index += 12 + length
open(path, "wb").write(out)
