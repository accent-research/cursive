#!/usr/bin/env python3
"""Builds a Wave-1 offline language pack (.tsv, .lexicon, compact CNG3 v4 .ngram, and optional .aar).

Pure Python standard library (zero external dependencies). Designed for permissively licensed
corpora such as C4 multilingual shards (ODC-By 1.0) and regional SCOWL wordlists (MIT-like).
"""

from __future__ import annotations

import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
import gzip
import json
import math
from pathlib import Path
import re
import struct
import subprocess
import unicodedata

SUPPORTED_LANGS = {
    "en-GB", "en-CA", "en-AU", "es", "fr-FR", "fr-CA", "de", "pt", "it", "nl",
}
ELISION_PREFIXES = {
    "fr-FR": ("jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"),
    "fr-CA": ("jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"),
    "it": (
        "quest", "quell", "anch", "bell", "dall", "dell", "nell", "sant", "sull",
        "all", "com", "un", "c", "d", "l", "m", "n", "s", "t", "v",
    ),
}
SENTENCE_SPLIT = re.compile(r"(?<=[.!?])[\"')\]]*\s+|\n+")
TOKEN_RE = re.compile(r"[^\W\d_]+(?:['’-][^\W\d_]+)*", re.UNICODE)
LATIN_LETTER_RE = re.compile(r"^[A-Za-zÀ-ÖØ-öø-ÿŒœẞß'’-]+$")

START_TOKEN = "<s>"
UNK_TOKEN = "<unk>"
STEP = 0.1
BACKOFF = math.log(0.4)
ID_BITS = 18
ID_MASK = (1 << ID_BITS) - 1


def pad4(data: bytes) -> bytes:
    rem = len(data) % 4
    return data if rem == 0 else data + b"\x00" * (4 - rem)


def iter_texts(corpus_path: Path):
    name = corpus_path.name.lower()
    if name.endswith(".json.gz") or name.endswith(".jsonl.gz"):
        with gzip.open(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if not line.strip():
                    continue
                obj = json.loads(line)
                text = obj.get("text")
                if isinstance(text, str) and text:
                    yield text
    elif name.endswith(".gz"):
        with gzip.open(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
            yield handle.read()
    else:
        yield corpus_path.read_text(encoding="utf-8", errors="replace")


def strip_elision(token: str, lang: str) -> str:
    prefixes = ELISION_PREFIXES.get(lang)
    if not prefixes:
        return token
    norm = token.replace("’", "'")
    if "'" not in norm:
        return token
    prefix, rest = norm.split("'", 1)
    if rest and prefix.lower() in prefixes:
        return rest
    return token


def tokenize_sentences(text: str, lang: str) -> list[list[str]]:
    text = unicodedata.normalize("NFC", text).replace("’", "'").replace("‘", "'")
    sentences: list[list[str]] = []
    for raw_sent in SENTENCE_SPLIT.split(text):
        words: list[str] = []
        for tok in TOKEN_RE.findall(raw_sent):
            tok = strip_elision(tok, lang).strip("'-")
            if tok and len(tok) <= 32 and LATIN_LETTER_RE.fullmatch(tok):
                words.append(tok)
        if words:
            sentences.append(words)
    return sentences


def count_corpora(corpora: list[Path], lang: str, max_docs: int | None):
    uni_counts: Counter[str] = Counter()
    casing_votes: dict[str, Counter[str]] = defaultdict(Counter)
    bi_counts: Counter[tuple[str, str]] = Counter()
    tri_counts: Counter[tuple[str, str, str]] = Counter()
    docs = 0

    for corpus in corpora:
        for text in iter_texts(corpus):
            docs += 1
            for sent in tokenize_sentences(text, lang):
                lower_sent = [START_TOKEN]
                for idx, tok in enumerate(sent):
                    low = tok.lower()
                    uni_counts[low] += 1
                    # Exclude sentence-initial words from casing votes so German nouns keep
                    # their capital while ordinary words ("der", "le", "el") stay lowercase.
                    if idx > 0:
                        casing_votes[low][tok] += 1
                    lower_sent.append(low)
                for idx in range(1, len(lower_sent)):
                    prev = lower_sent[idx - 1]
                    curr = lower_sent[idx]
                    bi_counts[(prev, curr)] += 1
                    if idx >= 2:
                        tri_counts[(lower_sent[idx - 2], prev, curr)] += 1
            if max_docs is not None and docs >= max_docs:
                return uni_counts, casing_votes, bi_counts, tri_counts, docs
    return uni_counts, casing_votes, bi_counts, tri_counts, docs


def choose_display_spelling(low: str, casing_votes: dict[str, Counter[str]]) -> str:
    votes = casing_votes.get(low)
    if not votes:
        return low
    best, best_count = votes.most_common(1)[0]
    total = sum(votes.values())
    if best != low and best_count >= max(2, int(total * 0.6)):
        return best
    return low


def load_wordlist(path: Path) -> list[tuple[str, float]]:
    entries: list[tuple[str, float]] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        try:
            weight = float(parts[1])
        except ValueError:
            continue
        if weight > 0 and parts[0]:
            entries.append((parts[0], weight))
    return entries


def write_tsv(
    out_tsv: Path,
    wordlist: list[tuple[str, float]] | None,
    uni_counts: Counter[str],
    casing_votes: dict[str, Counter[str]],
    min_count: int,
    max_words: int,
) -> list[tuple[str, float]]:
    if wordlist is not None:
        rows = sorted(wordlist, key=lambda item: (-item[1], item[0]))[:max_words]
    else:
        rows = [
            (choose_display_spelling(low, casing_votes), float(count))
            for low, count in uni_counts.most_common()
            if count >= min_count and low != START_TOKEN and low != UNK_TOKEN
        ][:max_words]
    out_tsv.write_text("".join(f"{word}\t{int(max(1, round(count)))}\n" for word, count in rows), encoding="utf-8")
    return rows


def read_lexicon_ids(lexicon_path: Path) -> tuple[dict[str, int], int, int]:
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version != 1:
        raise SystemExit(f"{lexicon_path}: not a CVLX v1 lexicon")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        word = data[pool_at + offset : pool_at + offset + length].decode("utf-8").replace("’", "'").lower()
        ids.setdefault(word, index)
    return ids, entries, pool


def lloyd_codebook(values: list[float], levels: int, iterations: int = 16) -> list[float]:
    if not values:
        return [0.0] * levels
    ordered = sorted(values)
    n_vals = len(ordered)
    centres = [ordered[min(n_vals - 1, int((idx + 0.5) * n_vals / levels))] for idx in range(levels)]
    for _ in range(iterations):
        sums = [0.0] * levels
        counts = [0] * levels
        edges = [(centres[idx] + centres[idx + 1]) * 0.5 for idx in range(levels - 1)]
        for val in values:
            code = bisect_right(edges, val)
            sums[code] += val
            counts[code] += 1
        centres = sorted(sums[idx] / counts[idx] if counts[idx] else centres[idx] for idx in range(levels))
    return centres


def quantize_code(val: float, codebook: list[float]) -> int:
    edges = [(codebook[idx] + codebook[idx + 1]) * 0.5 for idx in range(len(codebook) - 1)]
    return bisect_right(edges, val)


def pack_entries3(pairs: list[tuple[int, int]]) -> bytes:
    buf = bytearray()
    for word_id, code in pairs:
        packed = (word_id & ID_MASK) | (code << ID_BITS)
        buf += struct.pack("<I", packed)[:3]
    return pad4(bytes(buf))


def build_starts(keys_first: list[int], vocab_size: int) -> bytes:
    starts = [0] * (vocab_size + 1)
    pos = 0
    total = len(keys_first)
    for word_id in range(vocab_size + 1):
        while pos < total and keys_first[pos] < word_id:
            pos += 1
        starts[word_id] = pos
    return struct.pack(f"<{vocab_size + 1}I", *starts)


def write_cng3_v4(
    lexicon_path: Path,
    out_ngram: Path,
    uni_counts: Counter[str],
    bi_counts: Counter[tuple[str, str]],
    tri_counts: Counter[tuple[str, str, str]],
    min_bigram: int,
    min_trigram: int,
    prune: float,
    bits: int,
) -> tuple[int, int, int]:
    ids, lex_entries, lex_pool = read_lexicon_ids(lexicon_path)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1

    def map_id(word: str) -> int:
        if word == START_TOKEN:
            return start_id
        return ids.get(word, unk_id)

    uni = [0] * vocab_size
    for word, count in uni_counts.items():
        uni[map_id(word)] += count
    total = max(1, sum(uni) - uni[start_id])
    uni_logp = [math.log(max(count, 1) / total) for count in uni]
    uni_q = bytes(min(255, max(0, round(-lp / STEP))) for lp in uni_logp)
    uni_norm = math.log(max(1e-30, sum(math.exp(-q * STEP) for q in uni_q[:-2])))

    id_bi: Counter[tuple[int, int]] = Counter()
    for (u_word, w_word), count in bi_counts.items():
        id_bi[(map_id(u_word), map_id(w_word))] += count
    kept_bi: dict[tuple[int, int], float] = {}
    for (u_id, w_id), count in id_bi.items():
        if count < min_bigram:
            continue
        score = math.log(min(1.0, count / max(uni[u_id], 1)))
        if count * abs(score - (BACKOFF + uni_logp[w_id])) >= prune:
            kept_bi[(u_id, w_id)] = score

    id_tri: Counter[tuple[int, int, int]] = Counter()
    for (u_word, v_word, w_word), count in tri_counts.items():
        id_tri[(map_id(u_word), map_id(v_word), map_id(w_word))] += count
    kept_tri: dict[tuple[int, int, int], float] = {}
    for (u_id, v_id, w_id), count in id_tri.items():
        if count < min_trigram:
            continue
        ctx_count = id_bi.get((u_id, v_id), 0)
        if ctx_count <= 0:
            continue
        score = math.log(min(1.0, count / ctx_count))
        fallback = BACKOFF + kept_bi[(v_id, w_id)] if (v_id, w_id) in kept_bi else 2 * BACKOFF + uni_logp[w_id]
        if count * abs(score - fallback) >= prune:
            kept_tri[(u_id, v_id, w_id)] = score

    levels = 1 << bits
    b_book = lloyd_codebook(list(kept_bi.values()), levels)
    t_book = lloyd_codebook(list(kept_tri.values()), levels)

    sorted_bi = sorted(kept_bi.items())
    b_u = [pair[0] for pair, _ in sorted_bi]
    b_entries = [(pair[1], quantize_code(score, b_book)) for pair, score in sorted_bi]

    contexts_map: dict[tuple[int, int], list[tuple[int, int]]] = defaultdict(list)
    for (u_id, v_id, w_id), score in sorted(kept_tri.items()):
        contexts_map[(u_id, v_id)].append((w_id, quantize_code(score, t_book)))
    sorted_contexts = sorted(contexts_map.items())
    c_u = [ctx[0] for ctx, _ in sorted_contexts]
    c_entries = [(ctx[1], 0) for ctx, _ in sorted_contexts]
    t_starts: list[int] = []
    t_entries: list[tuple[int, int]] = []
    for _, entries in sorted_contexts:
        t_starts.append(len(t_entries))
        t_entries.extend(entries)
    t_starts.append(len(t_entries))

    header = b"CNG3" + struct.pack(
        "<IIIIIIfIIf",
        4,
        vocab_size,
        len(b_entries),
        len(c_entries),
        len(t_entries),
        levels,
        STEP,
        lex_entries,
        lex_pool,
        uni_norm,
    )
    payload = b"".join([
        pad4(header),
        pad4(uni_q),
        struct.pack(f"<{levels}f", *b_book),
        struct.pack(f"<{levels}f", *t_book),
        build_starts(b_u, vocab_size),
        pack_entries3(b_entries),
        build_starts(c_u, vocab_size),
        pack_entries3(c_entries),
        struct.pack(f"<{len(t_starts)}I", *t_starts),
        pack_entries3(t_entries),
    ])
    out_ngram.write_bytes(payload)
    return len(b_entries), len(c_entries), len(t_entries)


def write_ba_manifest(manifest_path: Path, lang: str, out_dir: Path) -> None:
    pack_id = f"lang-{lang.lower()}"
    manifest = {
        "assetPackID": pack_id,
        "downloadPolicy": {"onDemand": {}},
        "fileSelectors": [
            {"fileSource": str((out_dir / f"{lang}.lexicon").name), "fileDestination": f"{lang}.lexicon"},
            {"fileSource": str((out_dir / f"{lang}.ngram").name), "fileDestination": f"{lang}.ngram"},
        ],
        "platforms": ["iOS"],
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lang", required=True, choices=sorted(SUPPORTED_LANGS))
    parser.add_argument("--corpus", action="append", default=[], type=Path)
    parser.add_argument("--wordlist", type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=70000)
    parser.add_argument("--min-count", type=int, default=3)
    parser.add_argument("--min-bigram", type=int, default=3)
    parser.add_argument("--min-trigram", type=int, default=4)
    parser.add_argument("--prune", type=float, default=120.0)
    parser.add_argument("--bits", type=int, default=4)
    parser.add_argument("--max-docs", type=int)
    parser.add_argument("--package-aar", type=Path)
    args = parser.parse_args()

    if not args.corpus and not args.wordlist:
        parser.error("at least one of --corpus or --wordlist is required")

    args.out_dir.mkdir(parents=True, exist_ok=True)
    uni_counts, casing_votes, bi_counts, tri_counts, docs = count_corpora(args.corpus, args.lang, args.max_docs)
    wordlist = load_wordlist(args.wordlist) if args.wordlist else None

    out_tsv = args.out_dir / f"{args.lang}.tsv"
    out_lex = args.out_dir / f"{args.lang}.lexicon"
    out_ngram = args.out_dir / f"{args.lang}.ngram"
    out_manifest = args.out_dir / f"{args.lang}-manifest.json"

    rows = write_tsv(out_tsv, wordlist, uni_counts, casing_votes, args.min_count, args.max_words)
    if wordlist is not None and not args.corpus:
        uni_counts = Counter({word.lower(): int(max(1, round(count))) for word, count in rows})

    subprocess.run([str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words)], check=True)
    nb, nc, nt = write_cng3_v4(
        out_lex, out_ngram, uni_counts, bi_counts, tri_counts, args.min_bigram, args.min_trigram, args.prune, args.bits
    )
    write_ba_manifest(out_manifest, args.lang, args.out_dir)

    print(
        f"[{args.lang}] docs={docs} words={len(rows)} bigrams={nb} contexts={nc} trigrams={nt} "
        f"lex={out_lex.stat().st_size // 1024}KB ngram={out_ngram.stat().st_size // 1024}KB"
    )

    if args.package_aar:
        args.package_aar.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["xcrun", "ba-package", "package", out_manifest.name, "--output-path", str(args.package_aar.resolve())],
            cwd=str(args.out_dir.resolve()),
            check=True,
        )
        print(f"[{args.lang}] packaged {args.package_aar} ({args.package_aar.stat().st_size // 1024}KB)")


if __name__ == "__main__":
    main()
