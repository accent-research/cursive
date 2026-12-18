"""Data for the neural context model (0.5; `docs/training-plan.md` → Neural context model for 0.5).

    uv run python -m cursive_train.lm_data vocab                 # data/lm/vocab.txt, from the n-gram counts
    uv run python -m cursive_train.lm_data tokenize --shards 16  # word ids per C4 shard, in CURSIVE_LM_DATA

`vocab`: the most common words in the pinned C4 shards that the app's dictionary has, lowercased like
the n-gram table, ranked by the unigram counts `ngrams count` cached (CURSIVE_NGRAM_COUNTS). Ids 0–2
are <pad>, <s> (a sentence start) and <unk>; words follow from id 3, most common first.

`tokenize`: streams the same pinned shards as the n-gram table (`c4-shards.txt`, SHA-256 checked),
drops documents sharing an 8-word run with the evaluation prompts (as `ngrams count` does), and writes
each shard's sentences as one uint16 array (`<shard>.npy`: <s> then the sentence's word ids, repeated)
to CURSIVE_LM_DATA (default data/lm/tokens; ~250 MB a shard: keep it out of a synced folder). Shard
00063 is never used: it's the autocorrect evaluation set (`typo_eval.py`).
"""

import argparse
import hashlib
import json
import os
import subprocess
import time
import zlib
from multiprocessing import Pool
from pathlib import Path

import numpy as np

from .ngrams import C4_URL, COUNTS_DIR, SENTENCE, START, TOKEN, UNK, eval_hashes, shards, tokens, vocabulary, window_hashes
from .lm_model import MORPH_SPECIALS, UNK_CAP, UNK_ED, UNK_ING, UNK_LY, UNK_NUM, UNK_S
from .paths import DATA_DIR

LM_DIR = DATA_DIR / "lm"
VOCAB = Path(os.environ.get("CURSIVE_LM_VOCAB", LM_DIR / "vocab.txt")).expanduser()
TOKENS_DIR = Path(os.environ.get("CURSIVE_LM_DATA", LM_DIR / "tokens")).expanduser()
SPECIALS = ["<pad>", "<s>", "<unk>"]
PAD, BOS, UNKNOWN = 0, 1, 2
VOCAB_SIZE = 32768
HELD_OUT = {"00063"}


def cased_tokens(text: str) -> list[list[str]]:
    text = text.replace("’", "'").replace("‘", "'")
    return [found for s in SENTENCE.split(text) if (found := TOKEN.findall(s))]


def classify_unk(raw_word: str, is_sentence_start: bool = False) -> int:
    low = raw_word.replace("’", "'").replace("‘", "'").lower()
    if any(c.isdigit() for c in low):
        return UNK_NUM
    if low.endswith("ing") and len(low) >= 5:
        return UNK_ING
    if low.endswith("ed") and len(low) >= 4:
        return UNK_ED
    if low.endswith("ly") and len(low) >= 4:
        return UNK_LY
    if (not is_sentence_start and raw_word and raw_word[0].isupper() and not low.endswith("'s")) or (
        len(raw_word) >= 2 and raw_word.isupper() and raw_word.isalpha()
    ):
        return UNK_CAP
    if (low.endswith("'s") and len(low) >= 4) or (
        low.endswith("s") and len(low) >= 4 and not low.endswith(("ss", "us", "is"))
    ):
        return UNK_S
    return UNKNOWN


def build_vocab(size: int = VOCAB_SIZE, morph_unk: bool = False) -> list[str]:
    specials = MORPH_SPECIALS if morph_unk else SPECIALS
    files = sorted(COUNTS_DIR.glob("*.npz"))
    base_vocab = LM_DIR / "vocab.txt"
    if not files and base_vocab.exists():
        lines = base_vocab.read_text().splitlines()
        words = [w for w in lines if w and not (w.startswith("<") and w.endswith(">"))]
        chosen = words[: size - len(specials)]
        print(f"{len(chosen):,} words derived from existing {base_vocab}")
        return specials + chosen
    ngram_vocab = vocabulary()
    counts = np.zeros(len(ngram_vocab), dtype=np.int64)
    if not files:
        raise SystemExit(f"no n-gram counts in {COUNTS_DIR}: run `ngrams count` first (or set CURSIVE_NGRAM_COUNTS)")
    for path in files:
        with np.load(path) as z:
            counts += z["uni"].astype(np.int64)
    order = [i for i in np.argsort(-counts, kind="stable") if ngram_vocab[i] not in (START, UNK) and counts[i] > 0]
    chosen = order[: size - len(specials)]
    words_total = counts.sum() - counts[ngram_vocab.index(START)]
    print(f"{len(chosen):,} words from {len(files)} shards' counts cover "
          f"{100 * counts[chosen].sum() / words_total:.2f} % of word tokens")
    return specials + [ngram_vocab[i] for i in chosen]


def load_vocab(path: Path | None = None) -> dict[str, int]:
    words = (path or VOCAB).read_text().split("\n")
    return {w: i for i, w in enumerate(words) if w}


def tokenize_shard(args) -> str:
    shard, sha, commit = args
    out = TOKENS_DIR / f"{shard}.npy"
    if out.exists():
        return f"{shard}: cached"
    started = time.time()
    index = load_vocab()
    morph_unk = "<unk-cap>" in index
    n_specials = 9 if morph_unk else 3
    # The evaluation-overlap filter works on its own ids (any word→id map with <s> and <unk>).
    hash_index = {w: i for w, i in index.items() if i >= n_specials}
    hash_index[START], hash_index[UNK] = BOS, UNKNOWN
    contaminated = eval_hashes(hash_index)
    parts, docs, dropped = [], 0, 0

    def handle(line: bytes):
        nonlocal docs, dropped
        docs += 1
        ids = []
        text = json.loads(line)["text"]
        if morph_unk:
            for sent in cased_tokens(text):
                ids.append(BOS)
                for pos, raw_w in enumerate(sent):
                    found = index.get(raw_w.lower())
                    ids.append(found if found is not None and found >= n_specials else classify_unk(raw_w, is_sentence_start=(pos == 0)))
        else:
            for sent in tokens(text):
                ids.append(BOS)
                ids.extend(index.get(w, UNKNOWN) for w in sent)
        if not ids:
            return
        arr = np.array(ids, dtype=np.int64)
        hash_arr = np.where((arr >= 2) & (arr < n_specials), UNKNOWN, arr) if morph_unk else arr
        hashes = window_hashes(hash_arr, BOS, UNKNOWN)
        if len(contaminated) and len(hashes):
            hit = contaminated[np.minimum(np.searchsorted(contaminated, hashes), len(contaminated) - 1)] == hashes
            if hit.any():
                dropped += 1
                return
        parts.append(arr.astype(np.uint16))

    digest = hashlib.sha256()
    inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
    pending = b""
    url = C4_URL.format(commit=commit, shard=shard)
    with subprocess.Popen(["curl", "-sSfL", "--retry", "5", url], stdout=subprocess.PIPE) as curl:
        while chunk := curl.stdout.read(1 << 20):
            digest.update(chunk)
            data = pending + inflate.decompress(chunk)
            while inflate.eof and inflate.unused_data:  # concatenated gzip members
                rest = inflate.unused_data
                inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
                data += inflate.decompress(rest)
            lines = data.split(b"\n")
            pending = lines.pop()
            for line in lines:
                if line:
                    handle(line)
    if curl.returncode or not inflate.eof:
        raise SystemExit(f"{shard}: download failed or ended early (curl exit {curl.returncode})")
    for line in (pending + inflate.flush()).split(b"\n"):
        if line:
            handle(line)
    if digest.hexdigest() != sha:
        raise SystemExit(f"{shard}: SHA-256 mismatch")
    ids = np.concatenate(parts)
    TOKENS_DIR.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".tmp.npy")
    np.save(tmp, ids)
    tmp.rename(out)
    unknown = float(((ids >= 2) & (ids < n_specials)).mean())
    extra = ""
    if morph_unk:
        buckets = [("cap", UNK_CAP), ("ing", UNK_ING), ("ed", UNK_ED), ("ly", UNK_LY), ("s", UNK_S), ("num", UNK_NUM), ("other", UNKNOWN)]
        extra = " [" + ", ".join(f"{name} {100 * float((ids == bid).mean()):.2f}%" for name, bid in buckets) + "]"
    return (f"{shard}: {len(ids):,} tokens ({100 * unknown:.2f} % unknown{extra}), {docs:,} docs ({dropped} dropped as "
            f"overlapping the evaluation prompts), {time.time() - started:.0f} s")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    v = sub.add_parser("vocab")
    v.add_argument("--size", type=int, default=VOCAB_SIZE)
    v.add_argument("--morph-unk", action="store_true")
    t = sub.add_parser("tokenize")
    t.add_argument("--shards", type=int, default=16)
    t.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    if args.command == "vocab":
        words = build_vocab(args.size, morph_unk=args.morph_unk)
        VOCAB.parent.mkdir(parents=True, exist_ok=True)
        VOCAB.write_text("\n".join(words) + "\n")
        print(f"wrote {VOCAB} ({len(words):,} entries)")
    else:
        if not VOCAB.exists():
            raise SystemExit(f"{VOCAB} missing: run `lm_data vocab` first")
        commit, pinned = shards()
        jobs = [(shard, sha, commit) for shard, sha in pinned[: args.shards] if shard not in HELD_OUT]
        with Pool(args.workers) as pool:
            for message in pool.imap_unordered(tokenize_shard, jobs):
                print(message, flush=True)


if __name__ == "__main__":
    main()
