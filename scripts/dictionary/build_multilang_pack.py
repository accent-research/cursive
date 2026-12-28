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
import statistics
import struct
import subprocess
import unicodedata

LANG_SCRIPT: dict[str, str] = {
    # Latin (40 packs)
    "en-GB": "latin", "en-CA": "latin", "en-AU": "latin",
    "es": "latin", "fr-FR": "latin", "fr-CA": "latin", "de": "latin", "pt": "latin", "it": "latin", "nl": "latin",
    "tr": "latin", "pl": "latin", "sv": "latin", "no": "latin", "da": "latin", "fi": "latin",
    "cs": "latin", "sk": "latin", "hu": "latin", "ro": "latin", "ca": "latin", "id": "latin",
    "vi": "latin", "ms": "latin",
    "sl": "latin", "lt": "latin", "lv": "latin", "et": "latin", "is": "latin", "sq": "latin",
    "eu": "latin", "gl": "latin", "cy": "latin", "ga": "latin", "mt": "latin", "af": "latin",
    "sw": "latin", "fil": "latin", "az": "latin", "uz": "latin",
    # Cyrillic (10 packs)
    "ru": "cyrillic", "kk": "cyrillic", "uk": "cyrillic", "bg": "cyrillic", "be": "cyrillic",
    "sr": "cyrillic", "mk": "cyrillic", "ky": "cyrillic", "mn": "cyrillic", "tg": "cyrillic",
    # Non-Latin LTR alphabetic (3 packs)
    "el": "greek", "hy": "armenian", "ka": "georgian",
    # RTL abjads (4 packs)
    "ar": "arabic", "he": "hebrew", "fa": "arabic", "ur": "arabic",
    # Korean Hangul (1 pack)
    "ko": "hangul",
}
CASED_SCRIPTS = {"latin", "cyrillic", "greek", "armenian"}
ELISION_PREFIXES = {
    "fr-FR": ("jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"),
    "fr-CA": ("jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"),
    "it": (
        "quest", "quell", "anch", "bell", "dall", "dell", "nell", "sant", "sull",
        "all", "com", "un", "c", "d", "l", "m", "n", "s", "t", "v",
    ),
    "ca": ("l", "d", "s", "m", "t", "n"),
}
SENTENCE_SPLIT = re.compile(r"(?<=[.!?؟۔։՞՜])[\"')\]]*\s+|\n+")
TOKEN_RE = re.compile(r"[^\W\d_]+(?:['’ʻʼ\u200c\u05f3\u05f4-][^\W\d_]+)*", re.UNICODE)
ARABIC_MARKS_RE = re.compile(r"[\u0640\u064B-\u065F\u0670\u06D6-\u06ED]")
HEBREW_MARKS_RE = re.compile(r"[\u0591-\u05C7]")
SCRIPT_LETTER_RE: dict[str, re.Pattern[str]] = {
    "latin": re.compile(r"^[A-Za-zÀ-ÖØ-öø-ÿ\u0100-\u024F\u1E00-\u1EFF'’ʻʼ-]+$"),
    "cyrillic": re.compile(r"^[\u0400-\u052F\u2DE0-\u2DFF'’-]+$"),
    "greek": re.compile(r"^[\u0370-\u03FF\u1F00-\u1FFF'’-]+$"),
    "armenian": re.compile(r"^[\u0530-\u058F'’-]+$"),
    "georgian": re.compile(r"^[\u10A0-\u10FF\u1C90-\u1CBF'’-]+$"),
    "hebrew": re.compile(r"^[\u05D0-\u05F4\u05BE'’-]+$"),
    "arabic": re.compile(r"^[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\u200C'’-]+$"),
    "hangul": re.compile(r"^[\u1100-\u11FF\u3130-\u318F\uAC00-\uD7A3]+$"),
}

START_TOKEN = "<s>"
UNK_TOKEN = "<unk>"
STEP = 0.1
BACKOFF = math.log(0.4)
ID_BITS = 18
ID_MASK = (1 << ID_BITS) - 1
ID_BITS_2 = 2 * ID_BITS
ID_BITS_3 = 3 * ID_BITS
KN_STEP = 0.08
PRUNE_EVERY_DOCS = 40_000
MAX_TRIGRAM_ENTRIES = 2_500_000
MAX_FOURGRAM_ENTRIES = 3_500_000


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
    script = LANG_SCRIPT[lang]
    text = unicodedata.normalize("NFC", text).replace("’", "'").replace("‘", "'")
    if script == "arabic":
        text = ARABIC_MARKS_RE.sub("", text)
    elif script == "hebrew":
        text = HEBREW_MARKS_RE.sub("", text)
    letter_re = SCRIPT_LETTER_RE[script]
    sentences: list[list[str]] = []
    for raw_sent in SENTENCE_SPLIT.split(text):
        words: list[str] = []
        for tok in TOKEN_RE.findall(raw_sent):
            tok = strip_elision(tok, lang).strip("'-ʻʼ\u200c")
            if tok and len(tok) <= 32 and letter_re.fullmatch(tok):
                words.append(tok)
        if words:
            sentences.append(words)
    return sentences


def lowercase_token(tok: str, lang: str) -> str:
    if LANG_SCRIPT[lang] not in CASED_SCRIPTS:
        return tok
    if lang in ("tr", "az"):
        return tok.replace("İ", "i").replace("I", "ı").lower()
    return tok.lower()


def count_unigrams(
    corpora: list[Path], lang: str, max_docs: int | None
) -> tuple[Counter[str], dict[str, Counter[str]], int]:
    """Pass 1: count lowercase unigrams and non-sentence-initial casing votes."""
    uni_counts: Counter[str] = Counter()
    casing_votes: dict[str, Counter[str]] = defaultdict(Counter)
    docs = 0

    for corpus in corpora:
        for text in iter_texts(corpus):
            docs += 1
            for sent in tokenize_sentences(text, lang):
                for idx, tok in enumerate(sent):
                    low = lowercase_token(tok, lang)
                    uni_counts[low] += 1
                    # Exclude sentence-initial words from casing votes so German nouns keep
                    # their capital while ordinary words ("der", "le", "el") stay lowercase.
                    if idx > 0:
                        casing_votes[low][tok] += 1
            if max_docs is not None and docs >= max_docs:
                return uni_counts, casing_votes, docs
    return uni_counts, casing_votes, docs


def count_id_ngrams(
    corpora: list[Path],
    lang: str,
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
) -> tuple[list[int], Counter[int], Counter[int], int]:
    """Pass 2: stream corpora directly into packed integer-ID unigram, bigram, and trigram counts."""
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    docs = 0

    for corpus in corpora:
        for text in iter_texts(corpus):
            docs += 1
            for sent in tokenize_sentences(text, lang):
                prev2 = -1
                prev = start_id
                for tok in sent:
                    wid = ids.get(lowercase_token(tok, lang), unk_id)
                    uni[wid] += 1
                    if wid != unk_id:
                        if prev != unk_id:
                            id_bi[(prev << ID_BITS) | wid] += 1
                            if prev2 != -1 and prev2 != unk_id:
                                id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                    prev2 = prev
                    prev = wid
            if docs % PRUNE_EVERY_DOCS == 0 and len(id_tri) > MAX_TRIGRAM_ENTRIES:
                id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
            if max_docs is not None and docs >= max_docs:
                return uni, id_bi, id_tri, docs
    return uni, id_bi, id_tri, docs


def choose_display_spelling(low: str, casing_votes: dict[str, Counter[str]], lang: str) -> str:
    if LANG_SCRIPT[lang] not in CASED_SCRIPTS:
        return low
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
    lang: str,
) -> list[tuple[str, float]]:
    if wordlist is not None:
        rows = sorted(wordlist, key=lambda item: (-item[1], item[0]))[:max_words]
    else:
        rows = [
            (choose_display_spelling(low, casing_votes, lang), float(count))
            for low, count in uni_counts.most_common()
            if count >= min_count and low != START_TOKEN and low != UNK_TOKEN
        ][:max_words]
    out_tsv.write_text("".join(f"{word}\t{int(max(1, round(count)))}\n" for word, count in rows), encoding="utf-8")
    return rows


def read_lexicon_ids(lexicon_path: Path, lang: str) -> tuple[dict[str, int], int, int]:
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version not in (1, 2):
        raise SystemExit(f"{lexicon_path}: not a CVLX v1/v2 lexicon (version={version})")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        raw = data[pool_at + offset : pool_at + offset + length].decode("utf-8").replace("’", "'")
        word = lowercase_token(raw, lang)
        ids.setdefault(word, index)
    return ids, entries, pool


def count_id_ngrams_v5(
    corpora: list[Path],
    lang: str,
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
) -> tuple[list[int], Counter[int], Counter[int], Counter[int], int, tuple[int, int, int, int]]:
    """Pass 2 (v5): stream corpora into packed integer-ID 1..4-gram counts plus unbiased 4-gram coc."""
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    id_quad: Counter[int] = Counter()
    pruned_q1 = 0
    docs = 0

    for corpus in corpora:
        for text in iter_texts(corpus):
            docs += 1
            for sent in tokenize_sentences(text, lang):
                prev3 = -1
                prev2 = -1
                prev = start_id
                for tok in sent:
                    wid = ids.get(lowercase_token(tok, lang), unk_id)
                    uni[wid] += 1
                    if wid != unk_id and prev != unk_id:
                        id_bi[(prev << ID_BITS) | wid] += 1
                        if prev2 != -1 and prev2 != unk_id:
                            id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += 1
                            if prev3 != -1 and prev3 != unk_id:
                                qkey = (prev3 << ID_BITS_3) | (prev2 << ID_BITS_2) | (prev << ID_BITS) | wid
                                id_quad[qkey] += 1
                    prev3 = prev2
                    prev2 = prev
                    prev = wid
            if docs % PRUNE_EVERY_DOCS == 0:
                if len(id_tri) > MAX_TRIGRAM_ENTRIES:
                    id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
                if len(id_quad) > MAX_FOURGRAM_ENTRIES:
                    kept_quad: dict[int, int] = {}
                    for key, count in id_quad.items():
                        if count > 1:
                            kept_quad[key] = count
                        else:
                            pruned_q1 += 1
                    id_quad = Counter(kept_quad)
            if max_docs is not None and docs >= max_docs:
                break
        if max_docs is not None and docs >= max_docs:
            break

    n1 = pruned_q1
    n2 = n3 = n4 = 0
    for count in id_quad.values():
        if count == 1:
            n1 += 1
        elif count == 2:
            n2 += 1
        elif count == 3:
            n3 += 1
        elif count == 4:
            n4 += 1
    return uni, id_bi, id_tri, id_quad, docs, (n1, n2, n3, n4)


def lloyd_codebook(values: list[float], levels: int, iterations: int = 16) -> list[float]:
    if not values:
        return [0.0] * levels
    ordered = sorted(values)
    n_vals = len(ordered)
    if n_vals > 150_000:
        step = n_vals / 100_000
        sample = [ordered[min(n_vals - 1, int(idx * step))] for idx in range(100_000)]
    else:
        sample = ordered
    n_samp = len(sample)
    centres = [sample[min(n_samp - 1, int((idx + 0.5) * n_samp / levels))] for idx in range(levels)]
    for _ in range(iterations):
        sums = [0.0] * levels
        counts = [0] * levels
        edges = [(centres[idx] + centres[idx + 1]) * 0.5 for idx in range(levels - 1)]
        for val in sample:
            code = bisect_right(edges, val)
            sums[code] += val
            counts[code] += 1
        centres = sorted(sums[idx] / counts[idx] if counts[idx] else centres[idx] for idx in range(levels))
    return centres


def make_codebook_edges(codebook: list[float]) -> list[float]:
    return [(codebook[idx] + codebook[idx + 1]) * 0.5 for idx in range(len(codebook) - 1)]


def quantize_code(val: float, codebook: list[float], edges: list[float] | None = None) -> int:
    if edges is None:
        edges = make_codebook_edges(codebook)
    return bisect_right(edges, val)


def mkn_discounts(coc: tuple[int, int, int, int]) -> tuple[float, float, float]:
    """Chen & Goodman (1998) Modified Kneser-Ney discounts (D1, D2, D3+)."""
    n1, n2, n3, n4 = coc
    if n1 == 0 or n2 == 0 or n3 == 0 or n4 == 0:
        return (0.75, 1.0, 1.25)
    y_val = n1 / (n1 + 2.0 * n2)
    d1 = 1.0 - 2.0 * y_val * (n2 / n1)
    d2 = 2.0 - 3.0 * y_val * (n3 / n2)
    d3 = 3.0 - 4.0 * y_val * (n4 / n3)
    return (
        min(max(d1, 0.05), 0.99),
        min(max(d2, 0.10), 1.99),
        min(max(d3, 0.15), 2.99),
    )


def _count_of_counts(counts_iter) -> tuple[int, int, int, int]:
    n1 = n2 = n3 = n4 = 0
    for count in counts_iter:
        if count == 1:
            n1 += 1
        elif count == 2:
            n2 += 1
        elif count == 3:
            n3 += 1
        elif count == 4:
            n4 += 1
    return (n1, n2, n3, n4)


def _discount_for(count: int, discounts: tuple[float, float, float]) -> float:
    if count == 1:
        return discounts[0]
    if count == 2:
        return discounts[1]
    return discounts[2]


def _safe_log_backoff(kept_sum: float, lower_sum: float) -> float:
    numer = max(1.0 - kept_sum, 1e-6)
    denom = max(1.0 - lower_sum, 1e-6)
    alpha = min(max(numer / denom, 1e-4), 10.0)
    return math.log(alpha)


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
    out_ngram: Path,
    lex_entries: int,
    lex_pool: int,
    uni: list[int],
    id_bi: Counter[int],
    id_tri: Counter[int],
    min_bigram: int,
    min_trigram: int,
    prune: float,
    bits: int,
) -> tuple[int, int, int]:
    vocab_size = lex_entries + 2
    start_id = lex_entries
    total = max(1, sum(uni) - uni[start_id])
    uni_logp = [math.log(max(count, 1) / total) for count in uni]
    uni_q = bytes(min(255, max(0, round(-lp / STEP))) for lp in uni_logp)
    uni_norm = math.log(max(1e-30, sum(math.exp(-q * STEP) for q in uni_q[:-2])))

    kept_bi: dict[int, float] = {}
    for bi_key, count in id_bi.items():
        if count < min_bigram:
            continue
        u_id = bi_key >> ID_BITS
        w_id = bi_key & ID_MASK
        score = math.log(min(1.0, count / max(uni[u_id], 1)))
        if count * abs(score - (BACKOFF + uni_logp[w_id])) >= prune:
            kept_bi[bi_key] = score

    kept_tri: dict[int, float] = {}
    for tri_key, count in id_tri.items():
        if count < min_trigram:
            continue
        ctx_key = tri_key >> ID_BITS
        ctx_count = id_bi.get(ctx_key, 0)
        if ctx_count <= 0:
            continue
        v_id = ctx_key & ID_MASK
        w_id = tri_key & ID_MASK
        score = math.log(min(1.0, count / ctx_count))
        vw_key = (v_id << ID_BITS) | w_id
        fallback = BACKOFF + kept_bi[vw_key] if vw_key in kept_bi else 2 * BACKOFF + uni_logp[w_id]
        if count * abs(score - fallback) >= prune:
            kept_tri[tri_key] = score

    levels = 1 << bits
    b_book = lloyd_codebook(list(kept_bi.values()), levels)
    t_book = lloyd_codebook(list(kept_tri.values()), levels)

    sorted_bi = sorted(kept_bi.items())
    b_u = [bi_key >> ID_BITS for bi_key, _ in sorted_bi]
    b_entries = [(bi_key & ID_MASK, quantize_code(score, b_book)) for bi_key, score in sorted_bi]

    contexts_map: dict[int, list[tuple[int, int]]] = defaultdict(list)
    for tri_key, score in sorted(kept_tri.items()):
        contexts_map[tri_key >> ID_BITS].append((tri_key & ID_MASK, quantize_code(score, t_book)))
    sorted_contexts = sorted(contexts_map.items())
    c_u = [ctx_key >> ID_BITS for ctx_key, _ in sorted_contexts]
    c_entries = [(ctx_key & ID_MASK, 0) for ctx_key, _ in sorted_contexts]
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


def write_cng3_v5(
    out_ngram: Path,
    lex_entries: int,
    lex_pool: int,
    uni: list[int],
    id_bi: Counter[int],
    id_tri: Counter[int],
    id_quad: Counter[int],
    min_bigram: int,
    min_trigram: int,
    min_fourgram: int,
    prune: float,
    fourgram_prune: float | None = None,
    bits: int = 6,
    backoff_bits: int = 6,
    quad_coc: tuple[int, int, int, int] | None = None,
) -> tuple[int, int, int, int, int]:
    """Writes compact CNG3 v5 Modified Kneser-Ney 4-gram table (64-byte header, 6-bit codebooks)."""
    if fourgram_prune is None:
        fourgram_prune = prune * 1.25
    vocab_size = lex_entries + 2
    start_id = lex_entries
    total_raw = max(1, sum(uni) - uni[start_id])
    uni_logp = [math.log(max(count, 1) / total_raw) for count in uni]
    uni_q = bytes(min(255, max(0, round(-lp / STEP))) for lp in uni_logp)
    uni_norm = math.log(max(1e-30, sum(math.exp(-q * STEP) for q in uni_q[:-2])))

    # MKN continuation unigrams P_KN1(w) proportional to distinct left contexts N_1+(., w).
    cont_left = [0] * vocab_size
    for bi_key in id_bi:
        w_id = bi_key & ID_MASK
        if w_id != start_id:
            cont_left[w_id] += 1
    total_bi_types = max(1, sum(cont_left))
    smoothed_cont = [
        0.0
        if wid == start_id
        else (
            cont_left[wid]
            if cont_left[wid] > 0
            else 0.25 * (max(uni[wid], 1) / total_raw) * total_bi_types
        )
        for wid in range(vocab_size)
    ]
    cont_sum = max(1e-30, sum(smoothed_cont))
    kn_raw_logp = [
        -20.0 if wid == start_id else math.log(max(smoothed_cont[wid] / cont_sum, 1e-12))
        for wid in range(vocab_size)
    ]
    kn_uni_q = bytes(
        255 if wid == start_id else min(255, max(0, round(-kn_raw_logp[wid] / KN_STEP)))
        for wid in range(vocab_size)
    )
    kn_uni_norm = math.log(
        max(1e-30, sum(math.exp(-q * KN_STEP) for wid, q in enumerate(kn_uni_q) if wid != start_id))
    )
    kn_uni_prob = [
        0.0 if wid == start_id else math.exp(-kn_uni_q[wid] * KN_STEP - kn_uni_norm)
        for wid in range(vocab_size)
    ]

    d_bi = mkn_discounts(_count_of_counts(id_bi.values()))
    d_tri = mkn_discounts(_count_of_counts(id_tri.values()))
    d_quad = mkn_discounts(quad_coc if quad_coc is not None else _count_of_counts(id_quad.values()))

    levels = 1 << bits
    bo_levels = 1 << backoff_bits
    mask2 = (1 << ID_BITS_2) - 1

    # Order 2 (bigrams): aggregate context stats only for contexts with >=1 candidate >= min_bigram.
    cand_bi_by_u: dict[int, list[tuple[int, int]]] = defaultdict(list)
    for bi_key, cnt in id_bi.items():
        if cnt >= min_bigram:
            w_id = bi_key & ID_MASK
            if w_id != start_id:
                cand_bi_by_u[bi_key >> ID_BITS].append((w_id, cnt))
    bi_stats: dict[int, list[int]] = {u_id: [0, 0, 0, 0] for u_id in cand_bi_by_u}
    for bi_key, cnt in id_bi.items():
        st = bi_stats.get(bi_key >> ID_BITS)
        if st is not None:
            st[0] += cnt
            if cnt == 1:
                st[1] += 1
            elif cnt == 2:
                st[2] += 1
            else:
                st[3] += 1

    kept_bi_scores: list[float] = []
    kept_bi_by_u: dict[int, list[tuple[int, float]]] = {}
    for u_id, items in cand_bi_by_u.items():
        c1, n1, n2, n3p = bi_stats[u_id]
        if c1 <= 0:
            continue
        gamma1 = (d_bi[0] * n1 + d_bi[1] * n2 + d_bi[2] * n3p) / c1
        kept_list: list[tuple[int, float]] = []
        for w_id, cnt in items:
            lower_p = kn_uni_prob[w_id]
            p_mkn = max(cnt - _discount_for(cnt, d_bi), 0.0) / c1 + gamma1 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma1 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= prune:
                kept_list.append((w_id, score))
                kept_bi_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_bi_by_u[u_id] = kept_list
    del cand_bi_by_u, bi_stats

    b_book = lloyd_codebook(kept_bi_scores, levels)
    del kept_bi_scores
    b_edges = make_codebook_edges(b_book)
    kept_bi_qprob: dict[int, float] = {}
    sorted_bi_entries: list[tuple[int, int]] = []
    b_u_keys: list[int] = []
    bo1_vals: dict[int, float] = {}
    for u_id in sorted(kept_bi_by_u):
        kept_sum = 0.0
        lower_sum = 0.0
        for w_id, score in kept_bi_by_u[u_id]:
            code = quantize_code(score, b_book, b_edges)
            q_lp = b_book[code]
            b_u_keys.append(u_id)
            sorted_bi_entries.append((w_id, code))
            q_p = math.exp(q_lp)
            kept_bi_qprob[(u_id << ID_BITS) | w_id] = q_p
            kept_sum += q_p
            lower_sum += kn_uni_prob[w_id]
        bo1_vals[u_id] = _safe_log_backoff(kept_sum, lower_sum)

    bo1_book = lloyd_codebook(list(bo1_vals.values()) or [0.0], bo_levels)
    bo1_edges = make_codebook_edges(bo1_book)
    uni_bo_q = bytes(
        quantize_code(bo1_vals[u_id], bo1_book, bo1_edges) if u_id in bo1_vals else 0
        for u_id in range(vocab_size)
    )
    bo1_exp = [math.exp(val) for val in bo1_book]

    def p2_runtime(v_id: int, w_id: int) -> float:
        qp = kept_bi_qprob.get((v_id << ID_BITS) | w_id)
        if qp is not None:
            return qp
        alpha = bo1_exp[uni_bo_q[v_id]] if v_id in kept_bi_by_u else 1.0
        return alpha * kn_uni_prob[w_id]

    # Order 3 (trigrams): aggregate stats only for uv contexts with >=1 candidate >= min_trigram.
    cand_tri_by_uv: dict[int, list[tuple[int, int]]] = defaultdict(list)
    for tri_key, cnt in id_tri.items():
        if cnt >= min_trigram:
            w_id = tri_key & ID_MASK
            if w_id != start_id:
                cand_tri_by_uv[tri_key >> ID_BITS].append((w_id, cnt))
    tri_stats: dict[int, list[int]] = {uv_key: [0, 0, 0, 0] for uv_key in cand_tri_by_uv}
    for tri_key, cnt in id_tri.items():
        st = tri_stats.get(tri_key >> ID_BITS)
        if st is not None:
            st[0] += cnt
            if cnt == 1:
                st[1] += 1
            elif cnt == 2:
                st[2] += 1
            else:
                st[3] += 1

    kept_tri_scores: list[float] = []
    kept_tri_by_uv: dict[int, list[tuple[int, float]]] = {}
    for uv_key, items in cand_tri_by_uv.items():
        obs_sum, n1_raw, n2, n3p = tri_stats[uv_key]
        c2 = max(id_bi.get(uv_key, 0), obs_sum)
        if c2 <= 0:
            continue
        n1 = max(0, c2 - obs_sum) + n1_raw
        gamma2 = (d_tri[0] * n1 + d_tri[1] * n2 + d_tri[2] * n3p) / c2
        v_id = uv_key & ID_MASK
        kept_list = []
        for w_id, cnt in items:
            lower_p = p2_runtime(v_id, w_id)
            p_mkn = max(cnt - _discount_for(cnt, d_tri), 0.0) / c2 + gamma2 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma2 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= prune:
                kept_list.append((w_id, score))
                kept_tri_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_tri_by_uv[uv_key] = kept_list
    del cand_tri_by_uv, tri_stats

    t_book = lloyd_codebook(kept_tri_scores, levels)
    del kept_tri_scores
    t_edges = make_codebook_edges(t_book)
    kept_tri_qprob: dict[int, float] = {}
    kept_tri_packed: dict[int, list[tuple[int, int]]] = {}
    bo2_vals: dict[int, float] = {}
    for uv_key, kept_list in kept_tri_by_uv.items():
        v_id = uv_key & ID_MASK
        kept_sum = 0.0
        lower_sum = 0.0
        packed_list: list[tuple[int, int]] = []
        for w_id, score in kept_list:
            code = quantize_code(score, t_book, t_edges)
            packed_list.append((w_id, code))
            q_p = math.exp(t_book[code])
            kept_tri_qprob[(uv_key << ID_BITS) | w_id] = q_p
            kept_sum += q_p
            lower_sum += p2_runtime(v_id, w_id)
        kept_tri_packed[uv_key] = packed_list
        bo2_vals[uv_key] = _safe_log_backoff(kept_sum, lower_sum)

    bo2_book = lloyd_codebook(list(bo2_vals.values()) or [0.0], bo_levels)
    bo2_edges = make_codebook_edges(bo2_book)
    bo2_codes = {uv_key: quantize_code(val, bo2_book, bo2_edges) for uv_key, val in bo2_vals.items()}
    bo2_exp = [math.exp(val) for val in bo2_book]

    def p3_runtime(uv_key: int, w_id: int) -> float:
        qp = kept_tri_qprob.get((uv_key << ID_BITS) | w_id)
        if qp is not None:
            return qp
        v_id = uv_key & ID_MASK
        lower_p = p2_runtime(v_id, w_id)
        alpha = bo2_exp[bo2_codes[uv_key]] if uv_key in bo2_codes else 1.0
        return alpha * lower_p

    # Order 4 (fourgrams): aggregate stats only for tuv contexts with >=1 candidate >= min_fourgram.
    cand_quad_by_tuv: dict[int, list[tuple[int, int]]] = defaultdict(list)
    for q_key, cnt in id_quad.items():
        if cnt >= min_fourgram:
            w_id = q_key & ID_MASK
            if w_id != start_id:
                cand_quad_by_tuv[q_key >> ID_BITS].append((w_id, cnt))
    quad_stats: dict[int, list[int]] = {tuv_key: [0, 0, 0, 0] for tuv_key in cand_quad_by_tuv}
    for q_key, cnt in id_quad.items():
        st = quad_stats.get(q_key >> ID_BITS)
        if st is not None:
            st[0] += cnt
            if cnt == 1:
                st[1] += 1
            elif cnt == 2:
                st[2] += 1
            else:
                st[3] += 1

    kept_quad_scores: list[float] = []
    kept_quad_by_tuv: dict[int, list[tuple[int, float]]] = {}
    for tuv_key, items in cand_quad_by_tuv.items():
        obs_sum, n1_raw, n2, n3p = quad_stats[tuv_key]
        c3 = max(id_tri.get(tuv_key, 0), obs_sum)
        if c3 <= 0:
            continue
        n1 = max(0, c3 - obs_sum) + n1_raw
        gamma3 = (d_quad[0] * n1 + d_quad[1] * n2 + d_quad[2] * n3p) / c3
        uv_key = tuv_key & mask2
        kept_list = []
        for w_id, cnt in items:
            lower_p = p3_runtime(uv_key, w_id)
            p_mkn = max(cnt - _discount_for(cnt, d_quad), 0.0) / c3 + gamma3 * lower_p
            score = math.log(min(1.0, max(p_mkn, 1e-12)))
            fallback = math.log(max(gamma3 * lower_p, 1e-12))
            if cnt * abs(score - fallback) >= fourgram_prune:
                kept_list.append((w_id, score))
                kept_quad_scores.append(score)
        if kept_list:
            kept_list.sort()
            kept_quad_by_tuv[tuv_key] = kept_list
    del cand_quad_by_tuv, quad_stats

    q_book = lloyd_codebook(kept_quad_scores, levels)
    q_edges = make_codebook_edges(q_book)
    kept_quad_packed: dict[int, list[tuple[int, int]]] = {}
    bo3_vals: dict[int, float] = {}
    for tuv_key, kept_list in kept_quad_by_tuv.items():
        uv_key = tuv_key & mask2
        kept_sum = 0.0
        lower_sum = 0.0
        packed_list = []
        for w_id, score in kept_list:
            code = quantize_code(score, q_book, q_edges)
            packed_list.append((w_id, code))
            kept_sum += math.exp(q_book[code])
            lower_sum += p3_runtime(uv_key, w_id)
        kept_quad_packed[tuv_key] = packed_list
        bo3_vals[tuv_key] = _safe_log_backoff(kept_sum, lower_sum)

    bo3_book = lloyd_codebook(list(bo3_vals.values()) or [0.0], bo_levels)
    bo3_edges = make_codebook_edges(bo3_book)
    bo3_codes = {tuv_key: quantize_code(val, bo3_book, bo3_edges) for tuv_key, val in bo3_vals.items()}

    # Build union of c2(u, v) contexts and suffix-group c3(t, u, v) by c2 index.
    all_c2 = sorted(set(kept_tri_packed) | {tuv_key & mask2 for tuv_key in kept_quad_packed})
    c2_index = {uv_key: idx for idx, uv_key in enumerate(all_c2)}
    c2_u = [uv_key >> ID_BITS for uv_key in all_c2]
    c2_entries = [(uv_key & ID_MASK, bo2_codes.get(uv_key, 0)) for uv_key in all_c2]

    t_starts: list[int] = []
    t_entries: list[tuple[int, int]] = []
    for uv_key in all_c2:
        t_starts.append(len(t_entries))
        entries = kept_tri_packed.get(uv_key)
        if entries:
            t_entries.extend(entries)
    t_starts.append(len(t_entries))

    c3_by_c2: list[list[tuple[int, int, int]]] = [[] for _ in range(len(all_c2))]
    for tuv_key in kept_quad_packed:
        c2_idx = c2_index[tuv_key & mask2]
        t_id = tuv_key >> ID_BITS_2
        c3_by_c2[c2_idx].append((t_id, tuv_key, bo3_codes[tuv_key]))

    c3_starts: list[int] = []
    c3_entries: list[tuple[int, int]] = []
    q_starts: list[int] = []
    q_entries: list[tuple[int, int]] = []
    for bucket in c3_by_c2:
        c3_starts.append(len(c3_entries))
        bucket.sort(key=lambda item: item[0])
        for t_id, tuv_key, bo3_code in bucket:
            c3_entries.append((t_id, bo3_code))
            q_starts.append(len(q_entries))
            q_entries.extend(kept_quad_packed[tuv_key])
    c3_starts.append(len(c3_entries))
    q_starts.append(len(q_entries))

    header = b"CNG3" + struct.pack(
        "<IIIIIIIIfIIfIff",
        5,
        vocab_size,
        len(sorted_bi_entries),
        len(c2_entries),
        len(t_entries),
        len(c3_entries),
        len(q_entries),
        levels,
        STEP,
        lex_entries,
        lex_pool,
        uni_norm,
        bo_levels,
        KN_STEP,
        kn_uni_norm,
    )
    payload = b"".join([
        header,
        pad4(uni_q),
        pad4(kn_uni_q),
        struct.pack(f"<{levels}f", *b_book),
        struct.pack(f"<{levels}f", *t_book),
        struct.pack(f"<{levels}f", *q_book),
        struct.pack(f"<{bo_levels}f", *bo1_book),
        struct.pack(f"<{bo_levels}f", *bo2_book),
        struct.pack(f"<{bo_levels}f", *bo3_book),
        pad4(uni_bo_q),
        build_starts(b_u_keys, vocab_size),
        pack_entries3(sorted_bi_entries),
        build_starts(c2_u, vocab_size),
        pack_entries3(c2_entries),
        struct.pack(f"<{len(t_starts)}I", *t_starts),
        pack_entries3(t_entries),
        struct.pack(f"<{len(c3_starts)}I", *c3_starts),
        pack_entries3(c3_entries),
        struct.pack(f"<{len(q_starts)}I", *q_starts),
        pack_entries3(q_entries),
    ])
    out_ngram.write_bytes(payload)
    return len(sorted_bi_entries), len(c2_entries), len(t_entries), len(c3_entries), len(q_entries)


CMLC_MAGIC = 0x434C4D43  # "CMLC" little-endian
CMLC_VERSION = 1


def pack_cmlc_archive(model_dir: Path, out_path: Path) -> Path:
    """Packs a compiled `.mlmodelc` directory into a deterministic `CMLC` v1 flat archive."""
    root = model_dir.resolve()
    files = sorted(
        (path.relative_to(root).as_posix(), path)
        for path in root.rglob("*")
        if path.is_file() and not path.name.startswith(".")
    )
    chunks = [struct.pack("<III", CMLC_MAGIC, CMLC_VERSION, len(files))]
    for rel_path, file_path in files:
        rel_bytes = rel_path.encode("utf-8")
        payload = file_path.read_bytes()
        chunks.append(struct.pack("<HQ", len(rel_bytes), len(payload)))
        chunks.append(rel_bytes)
        chunks.append(payload)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(b"".join(chunks))
    return out_path


def write_ba_manifest(manifest_path: Path, lang: str, out_dir: Path) -> None:
    pack_id = f"lang-{lang.lower()}"
    selectors = [
        {"fileSource": str((out_dir / f"{lang}.lexicon").name), "fileDestination": f"{lang}.lexicon"},
        {"fileSource": str((out_dir / f"{lang}.ngram").name), "fileDestination": f"{lang}.ngram"},
    ]
    for ext in (".conn", ".pair", ".mlmodelc.pack", ".cvoc"):
        extra = out_dir / f"{lang}{ext}"
        if extra.is_file():
            selectors.append({"fileSource": extra.name, "fileDestination": extra.name})
    manifest = {
        "assetPackID": pack_id,
        "downloadPolicy": {"onDemand": {}},
        "fileSelectors": selectors,
        "platforms": ["iOS"],
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lang", required=True, choices=sorted(LANG_SCRIPT))
    parser.add_argument("--corpus", action="append", default=[], type=Path)
    parser.add_argument("--wordlist", type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=70000)
    parser.add_argument("--min-count", type=int, default=3)
    parser.add_argument("--cng-version", type=int, choices=(4, 5), default=5)
    parser.add_argument("--min-bigram", type=int, default=3)
    parser.add_argument("--min-trigram", type=int, default=4)
    parser.add_argument("--min-fourgram", type=int, default=4)
    parser.add_argument("--prune", type=float, default=120.0)
    parser.add_argument("--fourgram-prune", type=float)
    parser.add_argument("--bits", type=int)
    parser.add_argument("--max-docs", type=int)
    parser.add_argument("--package-aar", type=Path)
    args = parser.parse_args()
    bits = args.bits if args.bits is not None else (6 if args.cng_version == 5 else 4)

    if not args.corpus and not args.wordlist:
        parser.error("at least one of --corpus or --wordlist is required")

    args.out_dir.mkdir(parents=True, exist_ok=True)
    wordlist = load_wordlist(args.wordlist) if args.wordlist else None
    uni_counts: Counter[str] = Counter()
    casing_votes: dict[str, Counter[str]] = {}
    docs = 0
    if wordlist is None:
        uni_counts, casing_votes, docs = count_unigrams(args.corpus, args.lang, args.max_docs)

    out_tsv = args.out_dir / f"{args.lang}.tsv"
    out_lex = args.out_dir / f"{args.lang}.lexicon"
    out_ngram = args.out_dir / f"{args.lang}.ngram"
    out_manifest = args.out_dir / f"{args.lang}-manifest.json"

    script = LANG_SCRIPT[args.lang]
    rows = write_tsv(out_tsv, wordlist, uni_counts, casing_votes, args.min_count, args.max_words, args.lang)
    subprocess.run(
        [str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words), "--script", script],
        check=True,
    )

    ids, lex_entries, lex_pool = read_lexicon_ids(out_lex, args.lang)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")

    id_quad: Counter[int] = Counter()
    quad_coc: tuple[int, int, int, int] | None = None
    if args.corpus:
        if args.cng_version == 5:
            uni, id_bi, id_tri, id_quad, docs, quad_coc = count_id_ngrams_v5(
                args.corpus, args.lang, ids, vocab_size, start_id, unk_id, args.max_docs
            )
        else:
            uni, id_bi, id_tri, docs = count_id_ngrams(
                args.corpus, args.lang, ids, vocab_size, start_id, unk_id, args.max_docs
            )
        if wordlist is not None:
            ratios = [
                uni[ids[lowercase_token(word, args.lang)]] / count
                for word, count in rows
                if lowercase_token(word, args.lang) in ids and count > 0
                and uni[ids[lowercase_token(word, args.lang)]] >= 20
            ]
            scale = statistics.median(ratios) if ratios else 1e-3
            for word, count in rows:
                wid = ids.get(lowercase_token(word, args.lang))
                if wid is not None and uni[wid] == 0:
                    uni[wid] = max(1, round(count * scale))
    else:
        uni = [0] * vocab_size
        id_bi = Counter()
        id_tri = Counter()
        for word, count in rows:
            wid = ids.get(lowercase_token(word, args.lang))
            if wid is not None:
                uni[wid] += int(max(1, round(count)))

    if args.cng_version == 5:
        nb, nc2, nt, nc3, nq = write_cng3_v5(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri, id_quad,
            args.min_bigram, args.min_trigram, args.min_fourgram,
            args.prune, args.fourgram_prune, bits, quad_coc=quad_coc,
        )
        counts_summary = f"bigrams={nb} ctx2={nc2} trigrams={nt} ctx3={nc3} fourgrams={nq}"
    else:
        nb, nc, nt = write_cng3_v4(
            out_ngram, lex_entries, lex_pool, uni, id_bi, id_tri,
            args.min_bigram, args.min_trigram, args.prune, bits,
        )
        counts_summary = f"bigrams={nb} contexts={nc} trigrams={nt}"
    write_ba_manifest(out_manifest, args.lang, args.out_dir)

    print(
        f"[{args.lang}] docs={docs} words={len(rows)} {counts_summary} "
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
