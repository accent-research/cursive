"""Swipe data: JSON Lines → preprocessed caches → tensors.

Preprocessing matches the app (`SwipeDecoderEngine.resample` in CursiveKeyboardKit): resample
by time to 60 Hz, then to 64 evenly spaced points by index. The encoder computes its own
features from these 64 (x, y) points.

Cache per source (`data/cache/<source>.npz`), built once by `python -m cursive_train.data`:
  points [N, 64, 2] float32, labels (concatenated key-slot indices, uint8) with
  label_offsets [N+1], layout [N] (index into LAYOUT_NAMES), language [N], distance [N],
  session [N] (crc32 of the anonymised session id), words (newline-joined), context
  (newline-joined: the prompt sentence's text before the word, for scoring in context;
  older caches lack it).
Dropped swipes are counted by reason in `<source>.stats.json`.
"""

import argparse
import json
import multiprocessing as mp
import time
import unicodedata
import zlib
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from .layouts import LAYOUT_NAMES, Layout, load_all
from .paths import CACHE_DIR, DATASET_DIR

POINTS = 64  # encoder input length
STEPS = 32  # encoder output length (CTC time steps)
RESAMPLE_HZ = 60.0

SOURCES = {
    "swipe1-train": "train.jsonl",
    "swipe1-dev": "dev.jsonl",
    "swipe1-test": "test.jsonl",
    "swipe2": "swipe-2/swipe2.jsonl",
    "swipe3": "swipe-3/swipe3.jsonl",
    "swipe4": "swipe-4/swipe4.jsonl",
    "swipe5": "swipe-5/swipe5.jsonl",
}
LANGUAGES = ("en", "de", "fr", "es", "pl", "lt", "tok", "shaw")

# distance values at or above this are codes, not distances (100001–100003 undocumented,
# 100004 = dual-finger). Kept in the cache; filtering is a training-config choice.
DISTANCE_CODE = 100000


def resample(t: np.ndarray, xy: np.ndarray) -> np.ndarray:
    """[n] times (ms), [n, 2] points → [64, 2]. Mirrors SwipeDecoderEngine.resample exactly,
    including its handling of non-monotonic timestamps (first sample at or after each time)."""
    duration = float(t[-1] - t[0])
    series = xy
    if duration > 1e-3:
        count = max(2, int(round(duration / (1000.0 / RESAMPLE_HZ))) + 1)
        times = t[0] + (t[-1] - t[0]) * np.arange(count) / (count - 1)
        at_or_after = t[None, :] >= times[:, None]  # [count, n]
        found = at_or_after.any(axis=1)
        nxt = np.where(found, at_or_after.argmax(axis=1), len(t) - 1)
        lo = np.maximum(nxt - 1, 0)
        span = t[nxt] - t[lo]
        frac = np.where(span > 0, (times - t[lo]) / np.where(span > 0, span, 1), 0.0)
        series = xy[lo] + (xy[nxt] - xy[lo]) * frac[:, None]
        series[nxt == 0] = xy[0]
        series[~found] = xy[-1]
    pos = (len(series) - 1) * np.arange(POINTS) / (POINTS - 1)
    lower = pos.astype(np.int64)
    upper = np.minimum(lower + 1, len(series) - 1)
    frac = (pos - lower)[:, None]
    return (series[lower] + (series[upper] - series[lower]) * frac).astype(np.float32)


def word_to_label(word: str, index: dict[str, int]) -> list[int] | None:
    """Lower-cased letters as key slots. Punctuation not on the layout (apostrophes,
    hyphens, trailing full stops) is dropped; any other character off the layout (digits,
    accents on QWERTY) rejects the swipe."""
    label = []
    for ch in unicodedata.normalize("NFC", word.lower()):
        if ch in index:
            label.append(index[ch])
        elif unicodedata.category(ch).startswith("P") or ch in "’`´":
            continue
        else:
            return None
    return label


def ctc_length(label: list[int]) -> int:
    """Time steps CTC needs: one per letter plus a blank between repeated letters."""
    return len(label) + sum(a == b for a, b in zip(label, label[1:]))


@dataclass
class _Chunk:
    source: str
    lines: list[str]


_LAYOUTS: dict[str, Layout] = {}
_INDEX: dict[str, dict[str, int]] = {}


def _init_worker():
    _LAYOUTS.update(load_all())
    _INDEX.update({name: layout.index() for name, layout in _LAYOUTS.items()})


def _context(r: dict) -> str:
    """The prompt sentence's text before the swiped word: FUTO's prompts are sentences, and
    `sentence.split()[word_idx]` is the word in every record checked (swipe-1 test, swipe-5)."""
    sentence, index = r.get("sentence"), r.get("word_idx")
    if not sentence or index is None:
        return ""
    return " ".join(sentence.replace("\n", " ").split()[:index])


def _process(chunk: _Chunk):
    stats: Counter = Counter()
    out = {"points": [], "labels": [], "layout": [], "language": [], "distance": [], "session": [], "words": [], "context": []}
    for line in chunk.lines:
        stats["read"] += 1
        r = json.loads(line)
        if r.get("dual_finger"):
            stats["dual_finger"] += 1
            continue
        layout = r.get("layout", "qwerty")
        if layout not in _INDEX:
            stats["unknown_layout"] += 1
            continue
        pts = r["data"]
        if len(pts) < 2:
            stats["under_2_points"] += 1
            continue
        label = word_to_label(r["word"], _INDEX[layout])
        if label is None:
            stats["off_layout_characters"] += 1
            continue
        if not label:
            stats["empty_word"] += 1
            continue
        if ctc_length(label) > STEPS:
            stats["too_long_for_ctc"] += 1
            continue
        t = np.array([p["t"] for p in pts], dtype=np.float64)
        xy = np.array([[p["x"], p["y"]] for p in pts], dtype=np.float64)
        if not np.isfinite(xy).all() or not np.isfinite(t).all():
            stats["non_finite"] += 1
            continue
        out["points"].append(resample(t, xy))
        out["labels"].append(label)
        out["layout"].append(LAYOUT_NAMES.index(layout))
        out["language"].append(LANGUAGES.index(r.get("language", "en")))
        out["distance"].append(r.get("distance", 0.0))
        out["session"].append(zlib.crc32(r["session"].encode()))
        out["words"].append(r["word"].replace("\n", " "))
        out["context"].append(_context(r))
        stats["kept"] += 1
    return out, stats


def _chunks(path: Path, source: str, size: int = 20000):
    with path.open(encoding="utf-8") as f:
        lines = []
        for line in f:
            lines.append(line)
            if len(lines) == size:
                yield _Chunk(source, lines)
                lines = []
        if lines:
            yield _Chunk(source, lines)


def build_cache(source: str, workers: int | None = None) -> Path:
    path = DATASET_DIR / SOURCES[source]
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    start = time.time()
    parts, stats = [], Counter()
    with mp.Pool(workers or max(1, mp.cpu_count() - 1), initializer=_init_worker) as pool:
        for out, s in pool.imap(_process, _chunks(path, source)):
            parts.append(out)
            stats.update(s)
    labels = [lab for p in parts for lab in p["labels"]]
    offsets = np.zeros(len(labels) + 1, dtype=np.int64)
    offsets[1:] = np.cumsum([len(lab) for lab in labels])
    dest = CACHE_DIR / f"{source}.npz"
    np.savez(
        dest,
        points=np.concatenate([np.stack(p["points"]) for p in parts if p["points"]]),
        labels=np.fromiter((c for lab in labels for c in lab), dtype=np.uint8, count=int(offsets[-1])),
        label_offsets=offsets,
        layout=np.concatenate([np.array(p["layout"], dtype=np.uint8) for p in parts]),
        language=np.concatenate([np.array(p["language"], dtype=np.uint8) for p in parts]),
        distance=np.concatenate([np.array(p["distance"], dtype=np.float32) for p in parts]),
        session=np.concatenate([np.array(p["session"], dtype=np.uint32) for p in parts]),
        words=np.frombuffer("\n".join(w for p in parts for w in p["words"]).encode(), dtype=np.uint8),
        context=np.frombuffer("\n".join(c for p in parts for c in p["context"]).encode(), dtype=np.uint8),
    )
    stats_dict = dict(sorted(stats.items())) | {"seconds": round(time.time() - start, 1)}
    (CACHE_DIR / f"{source}.stats.json").write_text(json.dumps(stats_dict, indent=1) + "\n")
    print(source, stats_dict)
    return dest


@dataclass
class SwipeSet:
    """One source loaded from its cache (numpy, CPU)."""

    source: str
    points: np.ndarray
    labels: np.ndarray
    label_offsets: np.ndarray
    layout: np.ndarray
    language: np.ndarray
    distance: np.ndarray
    session: np.ndarray
    words_blob: np.ndarray
    context_blob: np.ndarray | None = None

    def __len__(self) -> int:
        return len(self.points)

    @classmethod
    def load(cls, source: str) -> "SwipeSet":
        path = CACHE_DIR / f"{source}.npz"
        if not path.exists():
            raise FileNotFoundError(f"{path} missing: run `uv run python -m cursive_train.data {source}`")
        with np.load(path) as z:
            return cls(source, *(z[k] for k in (
                "points", "labels", "label_offsets", "layout", "language", "distance", "session", "words",
            )), z["context"] if "context" in z.files else None)

    def words(self) -> list[str]:
        return self.words_blob.tobytes().decode().split("\n")

    def contexts(self) -> list[str] | None:
        """Per swipe, the prompt sentence's text before the word (None: cache built without it)."""
        return None if self.context_blob is None else self.context_blob.tobytes().decode().split("\n")

    def subset(self, keep: np.ndarray) -> "SwipeSet":
        idx = np.flatnonzero(keep) if keep.dtype == bool else keep
        lengths = np.diff(self.label_offsets)[idx]
        offsets = np.zeros(len(idx) + 1, dtype=np.int64)
        offsets[1:] = np.cumsum(lengths)
        starts = self.label_offsets[idx]
        gather = np.concatenate([np.arange(s, s + n) for s, n in zip(starts, lengths)]) if len(idx) else np.zeros(0, np.int64)
        words, contexts = self.words(), self.contexts()
        return SwipeSet(
            self.source, self.points[idx], self.labels[gather], offsets, self.layout[idx],
            self.language[idx], self.distance[idx], self.session[idx],
            np.frombuffer("\n".join(words[i] for i in idx).encode(), dtype=np.uint8),
            None if contexts is None else np.frombuffer("\n".join(contexts[i] for i in idx).encode(), dtype=np.uint8),
        )

    def padded_labels(self) -> tuple[np.ndarray, np.ndarray]:
        """[N, STEPS] int64 labels (padded with 0) and [N] lengths."""
        lengths = np.diff(self.label_offsets)
        out = np.zeros((len(self), STEPS), dtype=np.int64)
        rows = np.repeat(np.arange(len(self)), lengths)
        cols = np.arange(len(self.labels)) - np.repeat(self.label_offsets[:-1], lengths)
        out[rows, cols] = self.labels
        return out, lengths


def select(data: SwipeSet, spec: dict, seed: int) -> SwipeSet:
    """Applies a source spec from a training config:
    layouts / exclude_layouts / languages: name lists; max_distance: drop swipes above it
    (codes count as above); keep_distance_codes: keep coded swipes anyway (swipe-1 is
    already filtered upstream); session_split: {"part": "train"|"dev", "dev_fraction": f}
    splits by session hash; fraction: random share of what's left (smoke tests); repeat: n copies
    of what's left (oversampling small sources, such as the few non-QWERTY layouts)."""
    keep = np.ones(len(data), dtype=bool)
    if "layouts" in spec:
        keep &= np.isin(data.layout, [LAYOUT_NAMES.index(n) for n in spec["layouts"]])
    if "exclude_layouts" in spec:
        keep &= ~np.isin(data.layout, [LAYOUT_NAMES.index(n) for n in spec["exclude_layouts"]])
    if "languages" in spec:
        keep &= np.isin(data.language, [LANGUAGES.index(n) for n in spec["languages"]])
    if "max_distance" in spec:
        coded = data.distance >= DISTANCE_CODE
        ok = data.distance <= spec["max_distance"]
        keep &= ok | (coded & spec.get("keep_distance_codes", False))
    if "session_split" in spec:
        split = spec["session_split"]
        in_dev = (data.session % 1000) < int(1000 * split["dev_fraction"])
        keep &= in_dev if split["part"] == "dev" else ~in_dev
    if spec.get("fraction", 1.0) < 1.0:
        rng = np.random.default_rng(seed)
        keep &= rng.random(len(data)) < spec["fraction"]
    idx = np.flatnonzero(keep)
    return data.subset(np.tile(idx, spec.get("repeat", 1)))


def main():
    parser = argparse.ArgumentParser(description="Build the preprocessed swipe caches.")
    parser.add_argument("sources", nargs="*", default=list(SOURCES), help=f"default: all ({', '.join(SOURCES)})")
    parser.add_argument("--workers", type=int)
    parser.add_argument("--missing", action="store_true", help="only build caches that don't exist yet")
    args = parser.parse_args()
    for source in args.sources:
        if args.missing and (CACHE_DIR / f"{source}.npz").exists():
            print(f"{source}: cache exists")
            continue
        if not (DATASET_DIR / SOURCES[source]).exists():
            print(f"skipping {source}: {SOURCES[source]} not fetched")
            continue
        build_cache(source, args.workers)


if __name__ == "__main__":
    main()
