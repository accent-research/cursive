#!/usr/bin/env python3
"""Trains and writes a compact memory-mapped Pair 4-gram (`CPAR` v1) Hinglish transliterator.

Pure Python standard library (zero external dependencies). Designed for `hi.pair` inside
`lang-hi.aar`: ~150-300 KB clean `mmap`, 0 KB dirty heap for n-gram arrays.

Format `CPAR` v1 (little-endian, sections 4-byte padded):
  header (32B): magic "CPAR", u32 version=1, u16 graphoneCount, u8 bosID, u8 eosID,
                u32 biCount, u32 triCount, u32 quadCount, u32 ctx2Count, u32 ctx3Count
  graphones:    graphoneCount entries of (u8 srcLen, u8 dstLen, srcASCII, dstUTF8), pad4
  uniScores:    i16[256] (log P * 200)
  bo1Scores:    i16[256] (log bo1 * 200)
  biKeys/Vals:  u16[biCount] sorted (g1<<8|g2), i16[biCount]
  ctx2/bo2:     u16[ctx2Count] sorted (g1<<8|g2), i16[ctx2Count]
  triKeys/Vals: u32[triCount] sorted (g1<<16|g2<<8|g3), i16[triCount]
  ctx3/bo3:     u32[ctx3Count] sorted (g0<<16|g1<<8|g2), i16[ctx3Count]
  quadKeys/Vals:u32[quadCount] sorted (g0<<24|g1<<16|g2<<8|g3), i16[quadCount]
"""

from __future__ import annotations

from collections import Counter, defaultdict
import math
from pathlib import Path
import re
import struct

MAGIC = 0x5241_5043  # "CPAR"
VERSION = 1
MAX_GRAPHONES = 250
STEP = 0.005

PAIR_RE_1 = re.compile(r"([\u0900-\u097F]{2,20})\s*\(\s*([A-Za-z]{2,20})\s*\)")
PAIR_RE_2 = re.compile(r"\b([A-Za-z]{2,20})\s*\(\s*([\u0900-\u097F]{2,20})\s*\)")

INDEP_VOWEL_ROMAN: dict[str, list[tuple[str, float]]] = {
    "अ": [("a", 1.0)],
    "आ": [("aa", 0.55), ("a", 0.45)],
    "इ": [("i", 0.9), ("e", 0.1)],
    "ई": [("i", 0.5), ("ee", 0.5)],
    "उ": [("u", 0.9), ("o", 0.1)],
    "ऊ": [("u", 0.45), ("oo", 0.55)],
    "ऋ": [("ri", 0.8), ("ru", 0.2)],
    "ए": [("e", 0.85), ("ae", 0.15)],
    "ऐ": [("ai", 0.75), ("ae", 0.25)],
    "ओ": [("o", 0.95), ("au", 0.05)],
    "औ": [("au", 0.65), ("ou", 0.35)],
    "ऑ": [("o", 0.85), ("a", 0.15)],
    "ॲ": [("a", 0.8), ("ae", 0.2)],
}

CONSONANT_ROMAN: dict[str, list[tuple[str, float]]] = {
    "क": [("k", 0.92), ("c", 0.08)],
    "ख": [("kh", 0.95), ("k", 0.05)],
    "ग": [("g", 1.0)],
    "घ": [("gh", 0.95), ("g", 0.05)],
    "ङ": [("ng", 0.7), ("n", 0.3)],
    "च": [("ch", 0.95), ("c", 0.05)],
    "छ": [("chh", 0.65), ("ch", 0.35)],
    "ज": [("j", 0.94), ("z", 0.06)],
    "झ": [("jh", 0.92), ("j", 0.08)],
    "ञ": [("ny", 0.7), ("n", 0.3)],
    "ट": [("t", 1.0)],
    "ठ": [("th", 0.95), ("t", 0.05)],
    "ड": [("d", 1.0)],
    "ढ": [("dh", 0.95), ("d", 0.05)],
    "ण": [("n", 1.0)],
    "त": [("t", 1.0)],
    "थ": [("th", 0.95), ("t", 0.05)],
    "द": [("d", 1.0)],
    "ध": [("dh", 0.95), ("d", 0.05)],
    "न": [("n", 1.0)],
    "ऩ": [("n", 1.0)],
    "प": [("p", 1.0)],
    "फ": [("ph", 0.55), ("f", 0.45)],
    "ब": [("b", 1.0)],
    "भ": [("bh", 0.95), ("b", 0.05)],
    "म": [("m", 1.0)],
    "य": [("y", 1.0)],
    "र": [("r", 1.0)],
    "ऱ": [("r", 1.0)],
    "ल": [("l", 1.0)],
    "ळ": [("l", 1.0)],
    "व": [("v", 0.7), ("w", 0.3)],
    "श": [("sh", 0.92), ("s", 0.08)],
    "ष": [("sh", 0.92), ("s", 0.08)],
    "स": [("s", 0.96), ("c", 0.04)],
    "ह": [("h", 1.0)],
    "\u0958": [("q", 0.75), ("k", 0.25)],
    "\u0959": [("kh", 1.0)],
    "\u095a": [("g", 1.0)],
    "\u095b": [("z", 0.75), ("j", 0.25)],
    "\u095c": [("d", 0.75), ("r", 0.25)],
    "\u095d": [("dh", 0.7), ("rh", 0.3)],
    "\u095e": [("f", 0.78), ("ph", 0.22)],
    "\u095f": [("y", 1.0)],
}

NUKTA_ROMAN: dict[str, list[tuple[str, float]]] = {
    "क": [("q", 0.75), ("k", 0.25)],
    "ख": [("kh", 1.0)],
    "ग": [("g", 1.0)],
    "ज": [("z", 0.75), ("j", 0.25)],
    "ड": [("d", 0.7), ("r", 0.3)],
    "ढ": [("dh", 0.7), ("rh", 0.3)],
    "फ": [("f", 0.78), ("ph", 0.22)],
    "य": [("y", 1.0)],
}

MATRA_ROMAN: dict[str, list[tuple[str, float]]] = {
    "\u093e": [("a", 0.72), ("aa", 0.28)],
    "\u093f": [("i", 0.94), ("e", 0.06)],
    "\u0940": [("i", 0.56), ("ee", 0.44)],
    "\u0941": [("u", 0.92), ("o", 0.08)],
    "\u0942": [("u", 0.48), ("oo", 0.52)],
    "\u0943": [("ri", 0.8), ("ru", 0.2)],
    "\u0947": [("e", 0.92), ("ei", 0.08)],
    "\u0948": [("ai", 0.75), ("ae", 0.25)],
    "\u094b": [("o", 0.95), ("au", 0.05)],
    "\u094c": [("au", 0.65), ("ou", 0.35)],
    "\u0949": [("o", 0.8), ("a", 0.2)],
    "\u0945": [("a", 0.8), ("e", 0.2)],
}

LABIALS = frozenset("पफबभम")
HALANT = "\u094d"
NUKTA = "\u093c"
ANUSVARA = "\u0902"
CHANDRABINDU = "\u0901"
VISARGA = "\u0903"


def pad4(data: bytes) -> bytes:
    rem = len(data) % 4
    return data if rem == 0 else data + b"\x00" * (4 - rem)


def _quantize_i16(log_p: float) -> int:
    val = int(round(log_p / STEP))
    return max(-32767, min(32767, val))


def _dev_consonant_skeleton(word: str) -> str:
    skel: list[str] = []
    idx = 0
    chars = list(word)
    while idx < len(chars):
        ch = chars[idx]
        if ch in CONSONANT_ROMAN:
            has_nukta = idx + 1 < len(chars) and chars[idx + 1] == NUKTA
            base = (NUKTA_ROMAN.get(ch) if has_nukta else None) or CONSONANT_ROMAN[ch]
            rom = base[0][0]
            # Collapse digraphs to canonical first sound for skeleton matching.
            norm = rom[0]
            if norm in ("v", "w"):
                norm = "v"
            elif norm in ("j", "z"):
                norm = "j"
            elif norm in ("f", "p"):
                norm = "p"
            elif norm in ("c", "k", "q"):
                norm = "k"
            if not skel or skel[-1] != norm:
                skel.append(norm)
            idx += 2 if has_nukta else 1
            continue
        idx += 1
    return "".join(skel)


def _roman_consonant_skeleton(word: str) -> str:
    skel: list[str] = []
    for ch in word.lower():
        if ch in "aeiouyhw":
            if ch == "w":
                norm = "v"
            else:
                continue
        elif ch in ("j", "z"):
            norm = "j"
        elif ch in ("f", "p"):
            norm = "p"
        elif ch in ("c", "k", "q"):
            norm = "k"
        elif ch == "x":
            norm = "k"
        else:
            norm = ch
        if not skel or skel[-1] != norm:
            skel.append(norm)
    return "".join(skel)


def _edit_distance_le1(a: str, b: str) -> bool:
    if a == b:
        return True
    la, lb = len(a), len(b)
    if abs(la - lb) > 1 or min(la, lb) < 2:
        return False
    i = j = 0
    edits = 0
    while i < la and j < lb:
        if a[i] == b[j]:
            i += 1
            j += 1
        else:
            edits += 1
            if edits > 1:
                return False
            if la > lb:
                i += 1
            elif lb > la:
                j += 1
            else:
                i += 1
                j += 1
    return True


def is_phonetic_pair(roman: str, devanagari: str) -> bool:
    """True when (roman, devanagari) is a likely loanword transliteration rather than a translation."""
    rom = roman.lower()
    if not (2 <= len(rom) <= 20 and rom.isascii() and rom.isalpha()):
        return False
    ds = _dev_consonant_skeleton(devanagari)
    rs = _roman_consonant_skeleton(rom)
    return len(ds) >= 2 and len(rs) >= 2 and _edit_distance_le1(ds, rs)


def extract_mined_pairs(texts, max_pairs: int = 800) -> Counter[tuple[str, str]]:
    counts: Counter[tuple[str, str]] = Counter()
    for text in texts:
        for dev, rom in PAIR_RE_1.findall(text):
            if is_phonetic_pair(rom, dev):
                counts[(rom.lower(), dev)] += 1
        for rom, dev in PAIR_RE_2.findall(text):
            if is_phonetic_pair(rom, dev):
                counts[(rom.lower(), dev)] += 1
    return Counter(dict(counts.most_common(max_pairs)))


def segment_devanagari_units(word: str) -> list[tuple[str, str]]:
    """Returns phonological units as `(kind, text)` where kind in {'V', 'C', 'CH', 'N', 'H', 'M'}."""
    chars = list(word)
    length = len(chars)
    units: list[tuple[str, str]] = []
    idx = 0
    while idx < length:
        ch = chars[idx]
        if ch in INDEP_VOWEL_ROMAN:
            units.append(("V", ch))
            idx += 1
        elif ch in CONSONANT_ROMAN:
            if idx + 1 < length and chars[idx + 1] == NUKTA:
                unit_txt = ch + NUKTA
                idx += 2
            else:
                unit_txt = ch
                idx += 1
            if idx < length and chars[idx] == HALANT:
                units.append(("CH", unit_txt + HALANT))
                idx += 1
            else:
                units.append(("C", unit_txt))
        elif ch in MATRA_ROMAN:
            units.append(("M", ch))
            idx += 1
        elif ch in (ANUSVARA, CHANDRABINDU):
            units.append(("N", ch))
            idx += 1
        elif ch == VISARGA:
            units.append(("H", ch))
            idx += 1
        else:
            idx += 1
    return units


def _consonant_options(unit_txt: str) -> list[tuple[str, float]]:
    base = unit_txt[0]
    if len(unit_txt) >= 2 and unit_txt[1] == NUKTA:
        return NUKTA_ROMAN.get(base, CONSONANT_ROMAN[base])
    return CONSONANT_ROMAN[base]


def _seed_pair_sequences(
    unigrams: Counter[str], max_words: int = 22_000
) -> list[tuple[list[tuple[str, str]], float]]:
    """Builds weighted `(src, dst)` graphone sequences from Devanagari unigrams + Hinglish variants."""
    seqs: list[tuple[list[tuple[str, str]], float]] = []
    for word, count in unigrams.most_common(max_words):
        if count < 2 or not (1 <= len(word) <= 18):
            continue
        units = segment_devanagari_units(word)
        if not units:
            continue
        base_w = math.log1p(count)
        n_units = len(units)
        cons_indices = [idx for idx, (kind, _) in enumerate(units) if kind in ("C", "CH")]
        last_cons = cons_indices[-1] if cons_indices else -1
        has_vowel = any(kind in ("V", "M") for kind, _ in units)

        canon: list[tuple[str, str]] = []
        alt_colloq: list[tuple[str, str]] = []
        alt_syncope: list[tuple[str, str]] = []
        changed_colloq = False
        changed_syncope = False

        for idx, (kind, txt) in enumerate(units):
            next_is_matra = idx + 1 < n_units and units[idx + 1][0] == "M"
            if kind == "V":
                opts = INDEP_VOWEL_ROMAN[txt]
                canon.append((opts[0][0], txt))
                alt_colloq.append((opts[min(1, len(opts) - 1)][0], txt))
                alt_syncope.append((opts[0][0], txt))
                changed_colloq |= len(opts) > 1
            elif kind == "M":
                opts = MATRA_ROMAN[txt]
                canon.append((opts[0][0], txt))
                alt_colloq.append((opts[min(1, len(opts) - 1)][0], txt))
                alt_syncope.append((opts[0][0], txt))
                changed_colloq |= len(opts) > 1
            elif kind == "CH":
                opts = _consonant_options(txt[0] + (NUKTA if len(txt) > 2 else ""))
                canon.append((opts[0][0], txt))
                alt_colloq.append((opts[min(1, len(opts) - 1)][0], txt))
                alt_syncope.append((opts[0][0], txt))
                changed_colloq |= len(opts) > 1
            elif kind == "C":
                opts = _consonant_options(txt)
                c_rom = opts[0][0]
                c_alt = opts[min(1, len(opts) - 1)][0]
                changed_colloq |= c_alt != c_rom
                if next_is_matra:
                    canon.append((c_rom, txt))
                    alt_colloq.append((c_alt, txt))
                    alt_syncope.append((c_rom, txt))
                else:
                    need_a = (idx != last_cons) or (len(cons_indices) == 1 and not has_vowel)
                    canon.append((c_rom, txt))
                    alt_colloq.append((c_alt, txt))
                    alt_syncope.append((c_rom, txt))
                    if need_a:
                        canon.append(("a", ""))
                        alt_colloq.append(("a", ""))
                        # Ohala (1983) medial schwa deletion when preceded by vowel/matra and followed by CV.
                        prev_vocalic = idx > 0 and units[idx - 1][0] in ("V", "M", "C")
                        next_cv = idx + 1 < n_units and units[idx + 1][0] == "C" and (
                            idx + 2 < n_units and units[idx + 2][0] == "M"
                        )
                        if prev_vocalic and next_cv:
                            changed_syncope = True
                        else:
                            alt_syncope.append(("a", ""))
            elif kind == "N":
                nxt_labial = idx + 1 < n_units and units[idx + 1][1][:1] in LABIALS
                nasal = "m" if nxt_labial else "n"
                canon.append((nasal, txt))
                if idx == n_units - 1:
                    changed_colloq = True
                else:
                    alt_colloq.append((nasal, txt))
                alt_syncope.append((nasal, txt))
            elif kind == "H":
                canon.append(("h", txt))
                alt_colloq.append(("h", txt))
                alt_syncope.append(("h", txt))

        seqs.append((canon, base_w * 0.7))
        if changed_colloq and alt_colloq:
            seqs.append((alt_colloq, base_w * 0.2))
        if changed_syncope and alt_syncope:
            seqs.append((alt_syncope, base_w * 0.35))
    return seqs


def _align_mined_pair(
    roman: str, dev: str, by_first: list[list[tuple[int, str, str]]], uni_logp: list[float]
) -> list[tuple[str, str]] | None:
    """Monotone Viterbi alignment of a mined `(roman, devanagari)` loanword pair over graphones."""
    units = segment_devanagari_units(dev)
    if not units or not roman:
        return None
    dev_str = "".join(txt for _, txt in units)
    rl, dl = len(roman), len(dev_str)
    neg_inf = -1e9
    dp: dict[tuple[int, int], float] = {(0, 0): 0.0}
    back: dict[tuple[int, int], tuple[tuple[int, int], tuple[str, str]]] = {}
    for ri in range(rl):
        ch_idx = ord(roman[ri]) - 97
        if not (0 <= ch_idx < 26):
            return None
        states = [(di, sc) for (r, di), sc in dp.items() if r == ri]
        if not states:
            continue
        states.sort(key=lambda item: -item[1])
        for di, sc in states[:16]:
            for gid, src, dst in by_first[ch_idx]:
                nr = ri + len(src)
                nd = di + len(dst)
                if nr > rl or nd > dl:
                    continue
                if roman[ri:nr] != src or (dst and dev_str[di:nd] != dst):
                    continue
                cand = sc + uni_logp[gid]
                key = (nr, nd)
                if cand > dp.get(key, neg_inf):
                    dp[key] = cand
                    back[key] = ((ri, di), (src, dst))
    if (rl, dl) not in back:
        return None
    out: list[tuple[str, str]] = []
    cur = (rl, dl)
    while cur != (0, 0):
        prev, pair = back[cur]
        out.append(pair)
        cur = prev
    out.reverse()
    return out


def _estimate_smoothed_tables(
    id_seqs: list[tuple[list[int], float]],
    vocab_size: int,
    bos_id: int,
    eos_id: int,
    prune_tri: float,
    prune_quad: float,
):
    uni = [0.0] * vocab_size
    bi: dict[int, float] = defaultdict(float)
    tri: dict[int, float] = defaultdict(float)
    quad: dict[int, float] = defaultdict(float)
    bi_ctx: dict[int, float] = defaultdict(float)
    tri_ctx: dict[int, float] = defaultdict(float)
    quad_ctx: dict[int, float] = defaultdict(float)
    bi_types: dict[int, int] = defaultdict(int)
    tri_types: dict[int, int] = defaultdict(int)
    quad_types: dict[int, int] = defaultdict(int)

    for seq, weight in id_seqs:
        g0 = g1 = g2 = bos_id
        for tok in (*seq, eos_id):
            uni[tok] += weight
            bk = (g2 << 8) | tok
            if bk not in bi:
                bi_types[g2] += 1
            bi[bk] += weight
            bi_ctx[g2] += weight
            tk = (g1 << 16) | (g2 << 8) | tok
            tck = (g1 << 8) | g2
            if tk not in tri:
                tri_types[tck] += 1
            tri[tk] += weight
            tri_ctx[tck] += weight
            qk = (g0 << 24) | (g1 << 16) | (g2 << 8) | tok
            qck = (g0 << 16) | (g1 << 8) | g2
            if qk not in quad:
                quad_types[qck] += 1
            quad[qk] += weight
            quad_ctx[qck] += weight
            g0, g1, g2 = g1, g2, tok

    # Witten-Bell smoothed unigrams (exclude BOS from mass).
    total_uni = max(1e-6, sum(uni[idx] for idx in range(vocab_size) if idx != bos_id))
    uni_p = [
        1e-9 if idx == bos_id else max(1e-7, (uni[idx] + 0.25) / (total_uni + 0.25 * (vocab_size - 1)))
        for idx in range(vocab_size)
    ]
    uni_sum = sum(uni_p)
    uni_p = [val / uni_sum for val in uni_p]
    uni_lp = [math.log(val) for val in uni_p]

    # Order 2 (bigrams): Witten-Bell interpolation.
    bi_p: dict[int, float] = {}
    bo1_p = [1.0] * vocab_size
    bi_by_u: dict[int, list[tuple[int, float]]] = defaultdict(list)
    for bk, cnt in bi.items():
        bi_by_u[bk >> 8].append((bk & 0xFF, cnt))
    for u_id, items in bi_by_u.items():
        denom = bi_ctx[u_id] + bi_types[u_id]
        lam_bo = bi_types[u_id] / max(denom, 1e-6)
        kept_sum = lower_sum = 0.0
        for w_id, cnt in items:
            prob = cnt / denom + lam_bo * uni_p[w_id]
            bi_p[(u_id << 8) | w_id] = prob
            kept_sum += prob
            lower_sum += uni_p[w_id]
        bo1_p[u_id] = min(10.0, max(1e-4, max(1.0 - kept_sum, 1e-6) / max(1.0 - lower_sum, 1e-6)))

    def p2(u_id: int, w_id: int) -> float:
        val = bi_p.get((u_id << 8) | w_id)
        return val if val is not None else bo1_p[u_id] * uni_p[w_id]

    # Order 3 (trigrams): prune by weight * |log P - log fallback|.
    tri_p: dict[int, float] = {}
    bo2_p: dict[int, float] = {}
    tri_by_uv: dict[int, list[tuple[int, float]]] = defaultdict(list)
    for tk, cnt in tri.items():
        tri_by_uv[tk >> 8].append((tk & 0xFF, cnt))
    for uv_key, items in tri_by_uv.items():
        v_id = uv_key & 0xFF
        denom = tri_ctx[uv_key] + tri_types[uv_key]
        lam_bo = tri_types[uv_key] / max(denom, 1e-6)
        kept_sum = lower_sum = 0.0
        kept_any = False
        for w_id, cnt in items:
            lp_lower = p2(v_id, w_id)
            prob = cnt / denom + lam_bo * lp_lower
            fb = max(lam_bo * lp_lower, 1e-9)
            if cnt * abs(math.log(max(prob, 1e-9)) - math.log(fb)) >= prune_tri:
                tri_p[(uv_key << 8) | w_id] = prob
                kept_sum += prob
                lower_sum += lp_lower
                kept_any = True
        if kept_any:
            bo2_p[uv_key] = min(10.0, max(1e-4, max(1.0 - kept_sum, 1e-6) / max(1.0 - lower_sum, 1e-6)))

    def p3(uv_key: int, w_id: int) -> float:
        val = tri_p.get((uv_key << 8) | w_id)
        if val is not None:
            return val
        return bo2_p.get(uv_key, 1.0) * p2(uv_key & 0xFF, w_id)

    # Order 4 (fourgrams): prune by weight * |log P - log fallback|.
    quad_p: dict[int, float] = {}
    bo3_p: dict[int, float] = {}
    quad_by_tuv: dict[int, list[tuple[int, float]]] = defaultdict(list)
    for qk, cnt in quad.items():
        quad_by_tuv[qk >> 8].append((qk & 0xFF, cnt))
    for tuv_key, items in quad_by_tuv.items():
        uv_key = tuv_key & 0xFFFF
        denom = quad_ctx[tuv_key] + quad_types[tuv_key]
        lam_bo = quad_types[tuv_key] / max(denom, 1e-6)
        kept_sum = lower_sum = 0.0
        kept_any = False
        for w_id, cnt in items:
            lp_lower = p3(uv_key, w_id)
            prob = cnt / denom + lam_bo * lp_lower
            fb = max(lam_bo * lp_lower, 1e-9)
            if cnt * abs(math.log(max(prob, 1e-9)) - math.log(fb)) >= prune_quad:
                quad_p[(tuv_key << 8) | w_id] = prob
                kept_sum += prob
                lower_sum += lp_lower
                kept_any = True
        if kept_any:
            bo3_p[tuv_key] = min(10.0, max(1e-4, max(1.0 - kept_sum, 1e-6) / max(1.0 - lower_sum, 1e-6)))

    return uni_lp, [math.log(x) for x in bo1_p], bi_p, bo2_p, tri_p, bo3_p, quad_p


def _pack_cpar_v1(
    graphones: list[tuple[str, str]],
    bos_id: int,
    eos_id: int,
    tables,
) -> bytes:
    uni_lp, bo1_lp, bi_p, bo2_p, tri_p, bo3_p, quad_p = tables
    g_bytes = bytearray()
    for src, dst in graphones:
        src_b = src.encode("ascii")
        dst_b = dst.encode("utf-8")
        g_bytes += struct.pack("<BB", len(src_b), len(dst_b)) + src_b + dst_b
    uni_padded = (uni_lp + [-20.0] * 256)[:256]
    bo1_padded = (bo1_lp + [0.0] * 256)[:256]

    bi_items = sorted(bi_p.items())
    ctx2_items = sorted(bo2_p.items())
    tri_items = sorted(tri_p.items())
    ctx3_items = sorted(bo3_p.items())
    quad_items = sorted(quad_p.items())

    header = struct.pack(
        "<IIHBBIIIII",
        MAGIC,
        VERSION,
        len(graphones),
        bos_id,
        eos_id,
        len(bi_items),
        len(tri_items),
        len(quad_items),
        len(ctx2_items),
        len(ctx3_items),
    )
    parts = [
        header,
        pad4(bytes(g_bytes)),
        struct.pack("<256h", *(_quantize_i16(v) for v in uni_padded)),
        struct.pack("<256h", *(_quantize_i16(v) for v in bo1_padded)),
        pad4(struct.pack(f"<{len(bi_items)}H", *(k for k, _ in bi_items))),
        pad4(struct.pack(f"<{len(bi_items)}h", *(_quantize_i16(math.log(max(v, 1e-9))) for _, v in bi_items))),
        pad4(struct.pack(f"<{len(ctx2_items)}H", *(k for k, _ in ctx2_items))),
        pad4(struct.pack(f"<{len(ctx2_items)}h", *(_quantize_i16(math.log(max(v, 1e-9))) for _, v in ctx2_items))),
        pad4(struct.pack(f"<{len(tri_items)}I", *(k for k, _ in tri_items))),
        pad4(struct.pack(f"<{len(tri_items)}h", *(_quantize_i16(math.log(max(v, 1e-9))) for _, v in tri_items))),
        pad4(struct.pack(f"<{len(ctx3_items)}I", *(k for k, _ in ctx3_items))),
        pad4(struct.pack(f"<{len(ctx3_items)}h", *(_quantize_i16(math.log(max(v, 1e-9))) for _, v in ctx3_items))),
        pad4(struct.pack(f"<{len(quad_items)}I", *(k for k, _ in quad_items))),
        pad4(struct.pack(f"<{len(quad_items)}h", *(_quantize_i16(math.log(max(v, 1e-9))) for _, v in quad_items))),
    ]
    return b"".join(parts)


def build_hindi_pair_model(
    out_path: Path,
    unigrams: Counter[str],
    mined_pairs: Counter[tuple[str, str]] | None = None,
    max_words: int = 22_000,
    prune_tri: float = 12.0,
    prune_quad: float = 20.0,
) -> dict[str, int]:
    """Trains `hi.pair` (`CPAR` v1) from Devanagari unigrams and optional mined loanword pairs."""
    seeded = _seed_pair_sequences(unigrams, max_words=max_words)
    g_counts: Counter[tuple[str, str]] = Counter()
    for seq, weight in seeded:
        for src, dst in seq:
            if 1 <= len(src) <= 3 and src.isascii() and src.isalpha() and len(dst.encode("utf-8")) <= 16:
                g_counts[(src, dst)] += weight

    graphones = [pair for pair, _ in g_counts.most_common(MAX_GRAPHONES)]
    g_to_id = {pair: idx for idx, pair in enumerate(graphones)}
    bos_id = len(graphones)
    eos_id = len(graphones) + 1
    vocab_size = eos_id + 1

    id_seqs: list[tuple[list[int], float]] = []
    for seq, weight in seeded:
        ids = [g_to_id[p] for p in seq if p in g_to_id]
        if len(ids) == len(seq) and ids:
            id_seqs.append((ids, weight))

    # Align mined parenthetical loanwords using 2-round Viterbi EM over graphones.
    if mined_pairs:
        by_first: list[list[tuple[int, str, str]]] = [[] for _ in range(26)]
        for gid, (src, dst) in enumerate(graphones):
            by_first[ord(src[0]) - 97].append((gid, src, dst))
        uni_raw = [1.0] * vocab_size
        for ids, weight in id_seqs:
            for gid in ids:
                uni_raw[gid] += weight
        total_u = sum(uni_raw)
        uni_lp = [math.log(val / total_u) for val in uni_raw]
        for (rom, dev), cnt in mined_pairs.items():
            aligned = _align_mined_pair(rom, dev, by_first, uni_lp)
            if aligned:
                ids = [g_to_id[p] for p in aligned if p in g_to_id]
                if len(ids) == len(aligned) and ids:
                    id_seqs.append((ids, 2.5 * math.log1p(cnt)))

    tables = _estimate_smoothed_tables(
        id_seqs, vocab_size=vocab_size, bos_id=bos_id, eos_id=eos_id,
        prune_tri=prune_tri, prune_quad=prune_quad,
    )
    payload = _pack_cpar_v1(graphones, bos_id, eos_id, tables)
    out_path.write_bytes(payload)
    return {
        "bytes": len(payload),
        "graphones": len(graphones),
        "bigrams": len(tables[2]),
        "trigrams": len(tables[4]),
        "fourgrams": len(tables[6]),
        "mined": len(mined_pairs) if mined_pairs else 0,
    }
