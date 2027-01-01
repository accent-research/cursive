#!/usr/bin/env python3
"""Builds the offline Simplified Chinese Pinyin (`zh-Hans`) language pack.

Pure Python standard library (zero external pip dependencies). Uses only strictly
permissive, commit+SHA-256-pinned sources:
  - allenai/c4 `zh` (ODC-By 1.0): global web text (Mainland, TW, HK, SG, diaspora)
  - BYVoid/OpenCC `TSCharacters.txt` + `TSPhrases.txt` (Apache 2.0): T->S normalization
    so Traditional-Chinese open-web text contributes to Simplified counts and n-grams
  - mozillazg/pinyin-data Unihan/override files (MIT + Unicode License v3):
    kMandarin_8105, kMandarin, kTGHZ2013, kHanyuPinyin, overwrite (NO cc_cedict / zdic)
  - mozillazg/phrase-pinyin-data `pinyin.txt` (MIT): disambiguated phrase readings
    (NO large_pinyin / cc_cedict / zdic)
  - fxsjy/jieba `dict.txt` (MIT): base segmentation vocabulary

Output: zh-Hans.tsv (3-col `key\\tspelling\\tcount`), explicit-key CVLX v1 zh-Hans.lexicon,
compact CNG3 v4 zh-Hans.ngram, zh-Hans-manifest.json, and optional lang-zh-hans.aar.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import gzip
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import unicodedata

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from build_multilang_pack import (  # noqa: E402
    ID_BITS,
    ID_BITS_2,
    ID_BITS_3,
    MAX_FOURGRAM_ENTRIES,
    MAX_TRIGRAM_ENTRIES,
    PRUNE_EVERY_DOCS,
    write_ba_manifest,
    write_cng3_v4,
    write_cng3_v5,
)

SENTENCE_SPLIT_RE = re.compile(r"[。！？；…!?;.\n\r]+")
CJK_RUN_RE = re.compile(r"[\u4e00-\u9fff]+")
CODEPOINT_LINE_RE = re.compile(r"^U\+([0-9A-Fa-f]{4,6}):\s*([^\s#]+)")
BOUNDARY_STOP_CHARS = set("的了在是和与或也就都而及着把被给让向从对为于之吗呢吧啊呀哦嗯啦嘛")
KEY_ASCII_RE = re.compile(r"^[a-z]+$")
MAX_WORD_LEN = 8
MAX_POLYPHONES_PER_CHAR = 4


def load_valid_syllables(swift_path: Path) -> set[str]:
    text = swift_path.read_text(encoding="utf-8")
    match = re.search(r"static let validSyllables:\s*Set<String>\s*=\s*\[(.*?)\]", text, re.S)
    if not match:
        raise SystemExit(f"Could not parse validSyllables from {swift_path}")
    return set(re.findall(r'"([a-z]+)"', match.group(1)))


def normalize_syllable(raw: str, valid_syllables: set[str]) -> str | None:
    text = raw.strip().lower()
    if not text:
        return None
    # Convert ü and its toned forms (plus NFD u+diaeresis) to 'v' before stripping tone marks.
    nfd = unicodedata.normalize("NFD", text)
    out: list[str] = []
    idx = 0
    length = len(nfd)
    while idx < length:
        ch = nfd[idx]
        if ch == "u" and idx + 1 < length and nfd[idx + 1] == "\u0308":
            out.append("v")
            idx += 2
            while idx < length and unicodedata.category(nfd[idx]) == "Mn":
                idx += 1
            continue
        if unicodedata.category(ch) != "Mn" and "a" <= ch <= "z":
            out.append(ch)
        idx += 1
    ascii_key = "".join(out)
    if not ascii_key:
        return None
    if ascii_key in valid_syllables:
        return ascii_key
    # Map common v->u forms when valid (e.g. ju/qu/xu/yu never need v in standard spelling).
    u_variant = ascii_key.replace("v", "u")
    if u_variant in valid_syllables:
        return u_variant
    return None


class OpenCCConverter:
    """Pure-Python OpenCC converter built from Apache-2.0 phrase/character tables."""

    def __init__(self, phrases_path: Path | None, chars_path: Path | None) -> None:
        self.char_map: dict[int, str] = {}
        self.src_char_set: set[str] = set()
        self.dst_char_set: set[str] = set()
        if chars_path is not None:
            for line in chars_path.read_text(encoding="utf-8").splitlines():
                if not line or line.startswith("#") or "\t" not in line:
                    continue
                src, dst = line.split("\t", 1)
                target = dst.split()[0]
                if len(src) == 1 and target and target != src:
                    self.char_map[ord(src)] = target
                    self.src_char_set.add(src)
                    self.dst_char_set.add(target)
        self.char_table = str.maketrans(self.char_map) if self.char_map else None

        phrases: list[tuple[str, str]] = []
        if phrases_path is not None:
            for line in phrases_path.read_text(encoding="utf-8").splitlines():
                if not line or line.startswith("#") or "\t" not in line:
                    continue
                src, dst = line.split("\t", 1)
                target = dst.split()[0]
                if src and target and src != target:
                    phrases.append((src, target))
        self.phrase_map = dict(phrases)
        self.phrase_max_by_first: dict[str, int] = {}
        self.phrase_prefixes: set[str] = set()
        for src, _ in phrases:
            first = src[0]
            slen = len(src)
            if slen > self.phrase_max_by_first.get(first, 0):
                self.phrase_max_by_first[first] = slen
            for k in range(2, slen):
                self.phrase_prefixes.add(src[:k])

    def _replace_phrases(self, text: str) -> str:
        phrase_map = self.phrase_map
        max_by_first = self.phrase_max_by_first
        prefixes = self.phrase_prefixes
        n = len(text)
        out: list[str] = []
        i = 0
        last = 0
        while i < n:
            max_len = max_by_first.get(text[i])
            if max_len is not None:
                best_len = 0
                best_val = ""
                limit = min(max_len, n - i)
                for length in range(2, limit + 1):
                    sub = text[i : i + length]
                    val = phrase_map.get(sub)
                    if val is not None:
                        best_len = length
                        best_val = val
                    elif length < limit and sub not in prefixes:
                        break
                if best_len:
                    if i > last:
                        out.append(text[last:i])
                    out.append(best_val)
                    i += best_len
                    last = i
                    continue
            i += 1
        if last == 0:
            return text
        if last < n:
            out.append(text[last:])
        return "".join(out)

    def convert(self, text: str) -> tuple[str, bool]:
        if not text:
            return text, False
        original = text
        if self.phrase_map:
            text = self._replace_phrases(text)
        converted = text.translate(self.char_table) if self.char_table is not None else text
        return converted, converted != original


class OpenCCChain:
    """Sequential chain of `OpenCCConverter` stages (e.g. STPhrases/STChars -> TWPhrases -> TWVariants)."""

    def __init__(self, stages: list[OpenCCConverter]) -> None:
        self.stages = stages

    def convert(self, text: str) -> tuple[str, bool]:
        if not text:
            return text, False
        original = text
        for stage in self.stages:
            text, _ = stage.convert(text)
        return text, text != original


def load_trad_detector(zh_dir: Path) -> tuple[set[str], set[str]]:
    """Returns (trad_only_chars, simp_only_chars) derived from OpenCC TSCharacters/STCharacters."""
    ts_src: set[str] = set()
    ts_dst: set[str] = set()
    for line in (zh_dir / "TSCharacters.txt").read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#") and "\t" in line:
            src, dst = line.split("\t", 1)
            target = dst.split()[0]
            if len(src) == 1 and target and target != src:
                ts_src.add(src)
                ts_dst.add(target)
    st_src: set[str] = set()
    st_dst: set[str] = set()
    for line in (zh_dir / "STCharacters.txt").read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#") and "\t" in line:
            src, dst = line.split("\t", 1)
            target = dst.split()[0]
            if len(src) == 1 and target and target != src:
                st_src.add(src)
                st_dst.add(target)
    return ts_src - ts_dst, st_src - st_dst


def normalize_doc(
    raw_text: str,
    variant: str,
    converter: OpenCCConverter | OpenCCChain,
    trad_only: set[str],
    simp_only: set[str],
    st_chars_only: OpenCCConverter | None = None,
) -> tuple[str, bool, int]:
    """Normalizes one corpus doc and returns (text, was_converted_or_native_trad, weight)."""
    if variant == "zh-Hans":
        text, changed = converter.convert(raw_text)
        return text, changed, 1
    trad_hits = 0
    simp_hits = 0
    for ch in raw_text:
        if ch in trad_only:
            trad_hits += 1
        elif ch in simp_only:
            simp_hits += 1
    if trad_hits >= 3 and trad_hits > simp_hits:
        text = st_chars_only.convert(raw_text)[0] if st_chars_only is not None else raw_text
        return text, True, 3
    text, _ = converter.convert(raw_text)
    return text, False, 1


def load_char_readings(
    zh_dir: Path, valid_syllables: set[str]
) -> tuple[dict[str, list[str]], set[str]]:
    """Loads single-character readings from Unihan + MIT overwrite files (no cc_cedict/zdic)."""
    readings: dict[str, list[str]] = defaultdict(list)

    def add_reading(char: str, key: str, front: bool = False) -> None:
        if not ("\u4e00" <= char <= "\u9fff"):
            return
        lst = readings[char]
        if key in lst:
            if front and lst[0] != key:
                lst.remove(key)
                lst.insert(0, key)
            return
        if front:
            lst.insert(0, key)
        else:
            lst.append(key)

    def parse_file(path: Path, front: bool = False) -> set[str]:
        seen: set[str] = set()
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            match = CODEPOINT_LINE_RE.match(line)
            if not match:
                continue
            cp = int(match.group(1), 16)
            if not (0x4E00 <= cp <= 0x9FFF):
                continue
            char = chr(cp)
            seen.add(char)
            for part in match.group(2).split(","):
                key = normalize_syllable(part, valid_syllables)
                if key:
                    add_reading(char, key, front=front)
        return seen

    # Primary reading precedence: overwrite -> kMandarin_8105 -> kMandarin -> kTGHZ2013 -> kHanyuPinyin
    parse_file(zh_dir / "kHanyuPinyin.txt")
    parse_file(zh_dir / "kTGHZ2013.txt")
    parse_file(zh_dir / "kMandarin.txt", front=True)
    common_8105 = parse_file(zh_dir / "kMandarin_8105.txt", front=True)
    parse_file(zh_dir / "pinyin-data-overwrite.txt", front=True)
    return readings, common_8105


def load_phrase_readings(
    path: Path,
    converter: OpenCCConverter | OpenCCChain,
    valid_syllables: set[str],
    char_readings: dict[str, list[str]],
    keep_original: bool = False,
) -> dict[str, list[str]]:
    phrases: dict[str, list[str]] = defaultdict(list)
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line or ":" not in line:
            continue
        raw_word, raw_py = line.split(":", 1)
        orig_word = raw_word.strip()
        conv_word, _ = converter.convert(orig_word)
        parts = raw_py.strip().split()
        keys: list[str] = []
        valid = True
        for part in parts:
            norm = normalize_syllable(part, valid_syllables)
            if norm is None:
                valid = False
                break
            keys.append(norm)
        if not valid:
            continue
        joined = "".join(keys)
        if not KEY_ASCII_RE.fullmatch(joined):
            continue
        targets = [conv_word]
        if keep_original and orig_word != conv_word:
            targets.append(orig_word)
        for word in targets:
            if (
                2 <= len(word) <= MAX_WORD_LEN
                and len(parts) == len(word)
                and CJK_RUN_RE.fullmatch(word)
                and joined not in phrases[word]
                and all(syll in char_readings.get(ch, ()) for ch, syll in zip(word, keys))
            ):
                phrases[word].append(joined)
    return phrases


def load_jieba_vocab(path: Path, converter: OpenCCConverter | OpenCCChain) -> dict[str, int]:
    vocab: dict[str, int] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.strip().split()
        if len(parts) < 2:
            continue
        raw_word, raw_freq = parts[0], parts[1]
        try:
            freq = int(raw_freq)
        except ValueError:
            continue
        word, _ = converter.convert(raw_word)
        if 1 <= len(word) <= MAX_WORD_LEN and CJK_RUN_RE.fullmatch(word):
            if freq > vocab.get(word, 0):
                vocab[word] = freq
    return vocab


def iter_c4_texts(corpus_path: Path, max_docs: int | None):
    docs = 0
    with gzip.open(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if not line.strip():
                continue
            obj = json.loads(line)
            text = obj.get("text")
            if isinstance(text, str) and text:
                docs += 1
                yield text
                if max_docs is not None and docs >= max_docs:
                    return


def iter_cjk_runs(text: str):
    for sentence in SENTENCE_SPLIT_RE.split(text):
        for run in CJK_RUN_RE.findall(sentence):
            if run:
                yield run


def discover_phrases(
    corpus_path: Path,
    variant: str,
    converter: OpenCCConverter | OpenCCChain,
    trad_only: set[str],
    simp_only: set[str],
    seed_vocab: set[str],
    max_docs: int | None,
    min_new_phrase: int,
    st_chars_only: OpenCCConverter | None = None,
) -> tuple[Counter[str], Counter[str], int, int]:
    """Pass 1: OpenCC-normalize corpus, count chars and discover cohesive 2-4 char phrases."""
    char_counts: Counter[str] = Counter()
    sub_counts: Counter[str] = Counter()
    total_chars = 0
    docs = 0
    special_docs = 0
    prune_threshold = 2_000_000

    for raw_text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        text, flagged, weight = normalize_doc(
            raw_text, variant, converter, trad_only, simp_only, st_chars_only
        )
        if flagged:
            special_docs += 1
        for run in iter_cjk_runs(text):
            n = len(run)
            total_chars += n * weight
            if weight == 1:
                char_counts.update(run)
            else:
                for ch in run:
                    char_counts[ch] += weight
            if n >= 2:
                for span in (2, 3, 4):
                    if n >= span:
                        for i in range(n - span + 1):
                            sub = run[i : i + span]
                            sub_counts[sub] += weight
        if docs % 10_000 == 0 and len(sub_counts) > prune_threshold:
            sub_counts = Counter({k: v for k, v in sub_counts.items() if v >= 3})

    promoted: Counter[str] = Counter()
    log_total = math.log(max(total_chars, 1))
    for word, count in sub_counts.items():
        if count < min_new_phrase or word in seed_vocab:
            continue
        if word[0] in BOUNDARY_STOP_CHARS or word[-1] in BOUNDARY_STOP_CHARS:
            continue
        n = len(word)
        if n == 2:
            c0 = char_counts[word[0]]
            c1 = char_counts[word[1]]
            if c0 > 0 and c1 > 0:
                pmi = math.log(count) + log_total - math.log(c0) - math.log(c1)
                if pmi >= 4.0:
                    promoted[word] = count
        else:
            # Check minimum binary-split cohesion against shorter n-gram / char counts.
            min_pmi = float("inf")
            for split in range(1, n):
                left = word[:split]
                right = word[split:]
                cl = char_counts[left] if len(left) == 1 else sub_counts.get(left, 0)
                cr = char_counts[right] if len(right) == 1 else sub_counts.get(right, 0)
                if cl <= 0 or cr <= 0:
                    min_pmi = -1.0
                    break
                pmi = math.log(count) + log_total - math.log(cl) - math.log(cr)
                if pmi < min_pmi:
                    min_pmi = pmi
            if min_pmi >= 3.5:
                promoted[word] = count

    return char_counts, promoted, docs, special_docs


def segment_run(run: str, word_logp: dict[str, float], default_char_logp: float) -> list[str]:
    n = len(run)
    if n == 1:
        return [run]
    dp = [-1e18] * (n + 1)
    prev = [0] * (n + 1)
    dp[0] = 0.0
    for end in range(1, n + 1):
        start_min = max(0, end - MAX_WORD_LEN)
        for start in range(start_min, end):
            piece = run[start:end]
            if end - start == 1:
                score = dp[start] + word_logp.get(piece, default_char_logp)
            else:
                lp = word_logp.get(piece)
                if lp is None:
                    continue
                score = dp[start] + lp
            if score > dp[end]:
                dp[end] = score
                prev[end] = start
    tokens: list[str] = []
    cur = n
    while cur > 0:
        p = prev[cur]
        tokens.append(run[p:cur])
        cur = p
    tokens.reverse()
    return tokens


def count_segmented_words(
    corpus_path: Path,
    variant: str,
    converter: OpenCCConverter | OpenCCChain,
    trad_only: set[str],
    simp_only: set[str],
    word_logp: dict[str, float],
    default_char_logp: float,
    max_docs: int | None,
    st_chars_only: OpenCCConverter | None = None,
) -> Counter[str]:
    word_counts: Counter[str] = Counter()
    for raw_text in iter_c4_texts(corpus_path, max_docs):
        text, _, weight = normalize_doc(
            raw_text, variant, converter, trad_only, simp_only, st_chars_only
        )
        for run in iter_cjk_runs(text):
            tokens = segment_run(run, word_logp, default_char_logp)
            if weight == 1:
                word_counts.update(tokens)
            else:
                for tok in tokens:
                    word_counts[tok] += weight
    return word_counts


def synthesize_key(word: str, char_readings: dict[str, list[str]]) -> str | None:
    parts: list[str] = []
    for ch in word:
        opts = char_readings.get(ch)
        if not opts:
            return None
        parts.append(opts[0])
    key = "".join(parts)
    return key if KEY_ASCII_RE.fullmatch(key) else None


def build_tsv_rows(
    word_counts: Counter[str],
    char_counts: Counter[str],
    common_8105: set[str],
    char_readings: dict[str, list[str]],
    phrase_readings: dict[str, list[str]],
    min_count: int,
    max_words: int,
) -> list[tuple[str, str, int]]:
    rows_map: dict[tuple[str, str], int] = {}

    def put(key: str, spelling: str, count: int) -> None:
        if not key or not spelling or not KEY_ASCII_RE.fullmatch(key):
            return
        if len(spelling.encode("utf-8")) > 255:
            return
        pair = (key, spelling)
        if count > rows_map.get(pair, 0):
            rows_map[pair] = max(1, count)

    # 1. Single characters (all 8,105 standard chars + corpus-seen chars with count >= 2).
    single_chars = set(common_8105)
    for ch, cnt in char_counts.items():
        if cnt >= 2:
            single_chars.add(ch)
    for ch in single_chars:
        readings = char_readings.get(ch)
        if not readings:
            continue
        base_count = max(1, char_counts.get(ch, 0))
        put(readings[0], ch, base_count)
        for alt in readings[1:MAX_POLYPHONES_PER_CHAR]:
            put(alt, ch, max(1, base_count // 4))

    # Reserve room for single chars, then fill remaining budget with top multi-char words.
    remaining = max(0, max_words - len(rows_map))
    multi_rows: dict[tuple[str, str], int] = {}
    for word, cnt in word_counts.most_common():
        if len(multi_rows) >= remaining:
            break
        if len(word) < 2 or cnt < min_count:
            continue
        if word in phrase_readings:
            keys = phrase_readings[word]
            for idx, key in enumerate(keys[:2]):
                weight = cnt if idx == 0 else max(1, cnt // 3)
                pair = (key, word)
                if weight > multi_rows.get(pair, 0):
                    multi_rows[pair] = weight
        else:
            key = synthesize_key(word, char_readings)
            if key:
                pair = (key, word)
                if cnt > multi_rows.get(pair, 0):
                    multi_rows[pair] = cnt

    rows_map.update(multi_rows)
    rows = [(key, spelling, count) for (key, spelling), count in rows_map.items()]
    rows.sort(key=lambda item: (-item[2], item[0], item[1]))
    # CVLX stores per-node entryCount in a UInt8 (max 255 spellings per Pinyin key).
    per_key: Counter[str] = Counter()
    capped: list[tuple[str, str, int]] = []
    for item in rows:
        if per_key[item[0]] >= 255:
            continue
        per_key[item[0]] += 1
        capped.append(item)
        if len(capped) >= max_words:
            break
    return capped


def count_zh_ngrams(
    corpus_path: Path,
    variant: str,
    converter: OpenCCConverter | OpenCCChain,
    trad_only: set[str],
    simp_only: set[str],
    word_logp: dict[str, float],
    default_char_logp: float,
    ids: dict[str, int],
    vocab_size: int,
    start_id: int,
    unk_id: int,
    max_docs: int | None,
    st_chars_only: OpenCCConverter | None = None,
    collect_fourgrams: bool = False,
) -> tuple[list[int], Counter[int], Counter[int], Counter[int], tuple[int, int, int, int] | None]:
    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    id_quad: Counter[int] = Counter()
    pruned_q1 = 0
    docs = 0

    for raw_text in iter_c4_texts(corpus_path, max_docs):
        docs += 1
        text, _, weight = normalize_doc(
            raw_text, variant, converter, trad_only, simp_only, st_chars_only
        )
        for sentence in SENTENCE_SPLIT_RE.split(text):
            prev3 = -1
            prev2 = -1
            prev = start_id
            for run in CJK_RUN_RE.findall(sentence):
                for tok in segment_run(run, word_logp, default_char_logp):
                    wid = ids.get(tok, unk_id)
                    uni[wid] += weight
                    if wid != unk_id and prev != unk_id:
                        id_bi[(prev << ID_BITS) | wid] += weight
                        if prev2 != -1 and prev2 != unk_id:
                            id_tri[(prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += weight
                            if collect_fourgrams and prev3 != -1 and prev3 != unk_id:
                                id_quad[(prev3 << ID_BITS_3) | (prev2 << ID_BITS_2) | (prev << ID_BITS) | wid] += weight
                    prev3 = prev2
                    prev2 = prev
                    prev = wid
        if docs % PRUNE_EVERY_DOCS == 0:
            if len(id_tri) > MAX_TRIGRAM_ENTRIES:
                id_tri = Counter({key: count for key, count in id_tri.items() if count > 1})
            if collect_fourgrams and len(id_quad) > MAX_FOURGRAM_ENTRIES:
                kept_quad: dict[int, int] = {}
                for key, count in id_quad.items():
                    if count > 1:
                        kept_quad[key] = count
                    else:
                        pruned_q1 += 1
                id_quad = Counter(kept_quad)
    quad_coc = None
    if collect_fourgrams:
        n1 = pruned_q1
        n2 = n3 = n4 = 0
        for count in id_quad.values():
            if count == 1:
                n1 += 1
            elif count == 2:
                n2 += 1
            elif count == 3:
                n3 += 1
            else:
                n4 += 1
        quad_coc = (n1, n2, n3, n4)
    return uni, id_bi, id_tri, id_quad, quad_coc


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", default="zh-Hans", choices=("zh-Hans", "zh-Hant"))
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--zh-dir", required=True, type=Path)
    parser.add_argument("--syllables-swift", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--lexicon-compiler", required=True, type=Path)
    parser.add_argument("--max-words", type=int, default=65000)
    parser.add_argument("--min-count", type=int, default=3)
    parser.add_argument("--min-new-phrase", type=int, default=25)
    parser.add_argument("--cng-version", type=int, choices=(4, 5), default=5)
    parser.add_argument("--min-bigram", type=int, default=3)
    parser.add_argument("--min-trigram", type=int, default=4)
    parser.add_argument("--min-fourgram", type=int, default=4)
    parser.add_argument("--prune", type=float, default=120.0)
    parser.add_argument("--fourgram-prune", type=float)
    parser.add_argument("--bits", type=int)
    parser.add_argument("--max-docs", type=int, default=80000)
    parser.add_argument("--package-aar", type=Path)
    args = parser.parse_args()
    bits = args.bits if args.bits is not None else (6 if args.cng_version == 5 else 4)

    variant = args.variant
    args.out_dir.mkdir(parents=True, exist_ok=True)
    valid_syllables = load_valid_syllables(args.syllables_swift)
    trad_only, simp_only = load_trad_detector(args.zh_dir) if variant == "zh-Hant" else (set(), set())
    if variant == "zh-Hans":
        converter: OpenCCConverter | OpenCCChain = OpenCCConverter(
            args.zh_dir / "TSPhrases.txt", args.zh_dir / "TSCharacters.txt"
        )
        phrase_converter: OpenCCConverter | OpenCCChain = converter
        st_chars_only: OpenCCConverter | None = None
    else:
        st_stage = OpenCCConverter(args.zh_dir / "STPhrases.txt", args.zh_dir / "STCharacters.txt")
        tw_variants = OpenCCConverter(args.zh_dir / "TWVariantsPhrases.txt", args.zh_dir / "TWVariants.txt")
        converter = OpenCCChain([
            st_stage,
            OpenCCConverter(args.zh_dir / "TWPhrases.txt", None),
            tw_variants,
        ])
        # Exclude TWPhrases when mapping phrase-pinyin.txt so lexical substitutions
        # (e.g. 网络->網路, 信息->資訊) never inherit the wrong phrase's pronunciation.
        phrase_converter = OpenCCChain([st_stage, tw_variants])
        st_chars_only = OpenCCConverter(None, args.zh_dir / "STCharacters.txt")

    char_readings, common_8105 = load_char_readings(args.zh_dir, valid_syllables)
    base_chars = set(common_8105)
    if variant == "zh-Hant":
        for ch in list(common_8105):
            conv, _ = converter.convert(ch)
            if len(conv) == 1 and "\u4e00" <= conv <= "\u9fff":
                base_chars.add(conv)
        base_chars.update({"台", "臺"})
    phrase_readings = load_phrase_readings(
        args.zh_dir / "phrase-pinyin.txt", phrase_converter, valid_syllables, char_readings,
        keep_original=(variant == "zh-Hant"),
    )
    jieba_vocab = load_jieba_vocab(args.zh_dir / "jieba-dict.txt", converter)
    print(
        f"[{variant}] loaded syllables={len(valid_syllables)} chars={len(char_readings)} "
        f"base_chars={len(base_chars)} phrases={len(phrase_readings)} jieba={len(jieba_vocab)}",
        flush=True,
    )

    seed_vocab = set(jieba_vocab) | set(phrase_readings) | base_chars
    char_counts, promoted, docs, special_docs = discover_phrases(
        args.corpus, variant, converter, trad_only, simp_only, seed_vocab,
        args.max_docs, args.min_new_phrase, st_chars_only,
    )
    label = "opencc_converted_docs" if variant == "zh-Hans" else "native_trad_docs_3x"
    print(
        f"[{variant}] pass1 docs={docs} {label}={special_docs} "
        f"unique_chars={len(char_counts)} promoted_phrases={len(promoted)}",
        flush=True,
    )

    # Build unigram log-probabilities for DP segmentation.
    seg_weights: dict[str, float] = {}
    for word, freq in jieba_vocab.items():
        seg_weights[word] = float(max(freq, 1))
    for word in phrase_readings:
        seg_weights.setdefault(word, 10.0)
    for word, cnt in promoted.items():
        seg_weights[word] = max(seg_weights.get(word, 0.0), float(cnt))
    for ch, cnt in char_counts.items():
        if ch not in seg_weights:
            seg_weights[ch] = float(max(cnt, 1))
    total_w = max(sum(seg_weights.values()), 1.0)
    log_total_w = math.log(total_w)
    word_logp = {w: math.log(v) - log_total_w for w, v in seg_weights.items()}
    default_char_logp = -log_total_w - 2.0

    word_counts = count_segmented_words(
        args.corpus, variant, converter, trad_only, simp_only, word_logp, default_char_logp,
        args.max_docs, st_chars_only,
    )
    rows = build_tsv_rows(
        word_counts, char_counts, base_chars, char_readings, phrase_readings,
        args.min_count, args.max_words,
    )
    out_tsv = args.out_dir / f"{variant}.tsv"
    out_lex = args.out_dir / f"{variant}.lexicon"
    out_ngram = args.out_dir / f"{variant}.ngram"
    out_manifest = args.out_dir / f"{variant}-manifest.json"
    out_tsv.write_text(
        "".join(f"{key}\t{spelling}\t{count}\n" for key, spelling, count in rows),
        encoding="utf-8",
    )
    print(f"[{variant}] pass2 wrote {len(rows)} explicit-key rows to {out_tsv}", flush=True)

    subprocess.run(
        [str(args.lexicon_compiler), str(out_tsv), str(out_lex), str(args.max_words), "--script", "latin"],
        check=True,
    )

    ids, lex_entries, lex_pool = _read_zh_ids(out_lex)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    if vocab_size > (1 << ID_BITS):
        raise SystemExit(f"vocab_size {vocab_size} exceeds {ID_BITS}-bit ID limit ({1 << ID_BITS})")

    uni, id_bi, id_tri, id_quad, quad_coc = count_zh_ngrams(
        args.corpus, variant, converter, trad_only, simp_only, word_logp, default_char_logp,
        ids, vocab_size, start_id, unk_id, args.max_docs, st_chars_only,
        collect_fourgrams=(args.cng_version == 5),
    )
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
    write_ba_manifest(out_manifest, variant, args.out_dir)
    print(
        f"[{variant}] docs={docs} {label}={special_docs} entries={lex_entries} "
        f"{counts_summary} "
        f"lex={out_lex.stat().st_size // 1024}KB ngram={out_ngram.stat().st_size // 1024}KB",
        flush=True,
    )

    if args.package_aar:
        args.package_aar.parent.mkdir(parents=True, exist_ok=True)
        args.package_aar.unlink(missing_ok=True)
        subprocess.run(
            ["xcrun", "ba-package", "package", out_manifest.name, "--output-path", str(args.package_aar.resolve())],
            cwd=str(args.out_dir.resolve()),
            check=True,
        )
        print(f"[{variant}] packaged {args.package_aar} ({args.package_aar.stat().st_size // 1024}KB)", flush=True)


def _read_zh_ids(lexicon_path: Path) -> tuple[dict[str, int], int, int]:
    """Reads CVLX v1 entry spellings -> first global index (matches Lexicon+ReverseIndex.swift)."""
    import struct

    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version != 1:
        raise SystemExit(f"{lexicon_path}: expected CVLX v1 lexicon (got version={version})")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    for index in range(entries):
        offset, length = struct.unpack_from("<IB", data, entries_at + 8 * index)
        word = data[pool_at + offset : pool_at + offset + length].decode("utf-8")
        ids.setdefault(word, index)
    return ids, entries, pool


if __name__ == "__main__":
    main()
