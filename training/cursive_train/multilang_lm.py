"""Per-language CNG3 v5 rebuild, neural ContextLM tokenization, training, evaluation, and packaging (T2.5).

Runs strictly serially (1 language at a time) on macOS for `prepare-all` and `export-all` so local
memory stays bounded, and runs `train-all` sequentially on the GPU host.

Subcommands:
    prepare-all  --packs-dir <ThirdParty/LanguagePacks> --work-dir <dir> [--langs es fr-FR ...]
    train-all    --work-dir <dir> [--out-dir <runs/multilang-lm>] [--langs ...]
    export-all   --work-dir <dir> --runs-dir <runs/multilang-lm> --packs-dir <ThirdParty/LanguagePacks>
                 [--dist-dir <dist>] [--langs ...]
"""

from __future__ import annotations

import argparse
from collections import Counter
import gzip
import importlib.util
import json
import math
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import time
import unicodedata

import numpy as np
import torch
from torch.nn import functional as F

from . import beamsearch as bs
from .lm_export import pack_cvoc
from .lm_model import BOS, PAD, UNKNOWN, ContextLM
from .paths import TRAINING_DIR

REPO_ROOT = TRAINING_DIR.parent
DICT_SCRIPTS = REPO_ROOT / "scripts" / "dictionary"
if str(DICT_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(DICT_SCRIPTS))

import build_chinese_pack as bzh  # noqa: E402
import build_hindi_pack as bhi  # noqa: E402
import build_japanese_pack as bja  # noqa: E402
import build_multilang_pack as bml  # noqa: E402
import build_thai_pack as bth  # noqa: E402
import hindi_pair_model as hpm  # noqa: E402

SPECIALS_3 = ["<pad>", "<s>", "<unk>"]
N_SPECIALS = 3
FLOOR = -14.0
BLEND_WEIGHT = 0.7

# Pack ID -> C4 shard code (when different from pack ID).
C4_CODE_MAP = {
    "en-GB": "en", "en-CA": "en", "en-AU": "en",
    "fr-FR": "fr", "fr-CA": "fr",
    "zh-Hans": "zh", "zh-Hant": "zh",
    "he": "iw",
}

ENGLISH_VARIANTS = {"en-GB", "en-CA", "en-AU"}
# Share trained neural LM weights across byte-identical regional lexicons.
SHARED_LM_PARENT = {"fr-CA": "fr-FR"}

ALL_PACKS = sorted(set(bml.LANG_SCRIPT.keys()) | {"zh-Hans", "zh-Hant", "ja", "hi", "th"})


def c4_path_for(lang: str, cache_dir: Path) -> Path:
    code = C4_CODE_MAP.get(lang, lang)
    return cache_dir / f"c4-{code}-00000.json.gz"


def count_docs_in_gz(path: Path) -> int:
    count = 0
    with gzip.open(path, "rt", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if line.strip():
                count += 1
    return count


def compute_split(total_docs: int) -> tuple[int, int]:
    """Disjoint tail split: final 5% clamped to [500, 3000] docs held out for test."""
    if total_docs <= 100:
        test_docs = max(1, total_docs // 5)
    else:
        test_docs = min(3000, max(500, int(0.05 * total_docs)))
        if test_docs >= total_docs // 2:
            test_docs = max(1, total_docs // 5)
    return total_docs - test_docs, test_docs


def round_vocab_size(raw_count: int) -> int:
    return min(32768, max(1024, ((raw_count + 63) // 64) * 64))


def adaptive_hparams(train_tokens: int) -> dict:
    if train_tokens >= 25_000_000:
        return {"steps": 12000, "dropout": 0.05, "weight_decay": 0.01, "lr": 2.5e-3}
    if train_tokens >= 5_000_000:
        return {"steps": 8000, "dropout": 0.10, "weight_decay": 0.015, "lr": 2.5e-3}
    steps = max(2500, min(6000, int(6 * train_tokens / 8192)))
    return {"steps": steps, "dropout": 0.15, "weight_decay": 0.02, "lr": 2.0e-3}


def read_cvlx_vocab_info(lexicon_path: Path, lang: str) -> tuple[dict[str, int], list[str], list[int], int, int]:
    """Returns `(folded_ids, spellings, freqs, lex_entries, lex_pool)` for CVLX v1/v2."""
    data = lexicon_path.read_bytes()
    magic, version, nodes, entries, pool = struct.unpack_from("<5I", data, 0)
    if magic != 0x584C5643 or version not in (1, 2):
        raise SystemExit(f"{lexicon_path}: invalid CVLX version {version}")
    entries_at = 32 + 12 * nodes
    pool_at = entries_at + 8 * entries
    ids: dict[str, int] = {}
    spellings: list[str] = []
    freqs: list[int] = []
    is_alpha = lang in bml.LANG_SCRIPT
    for index in range(entries):
        offset, length, freq = struct.unpack_from("<IBB", data, entries_at + 8 * index)
        raw = data[pool_at + offset : pool_at + offset + length].decode("utf-8").replace("’", "'")
        spellings.append(raw)
        freqs.append(freq)
        key = bml.lowercase_token(raw, lang) if is_alpha else raw
        ids.setdefault(key, index)
    return ids, spellings, freqs, entries, pool


def _build_zh_ctx(lang: str, cache_dir: Path, spellings: list[str], freqs: list[int]):
    zh_dir = cache_dir / "zh"
    trad_only, simp_only = bzh.load_trad_detector(zh_dir) if lang == "zh-Hant" else (set(), set())
    if lang == "zh-Hans":
        converter = bzh.OpenCCConverter(zh_dir / "TSPhrases.txt", zh_dir / "TSCharacters.txt")
        st_chars_only = None
    else:
        st_stage = bzh.OpenCCConverter(zh_dir / "STPhrases.txt", zh_dir / "STCharacters.txt")
        tw_variants = bzh.OpenCCConverter(zh_dir / "TWVariantsPhrases.txt", zh_dir / "TWVariants.txt")
        converter = bzh.OpenCCChain([st_stage, bzh.OpenCCConverter(zh_dir / "TWPhrases.txt", None), tw_variants])
        st_chars_only = bzh.OpenCCConverter(None, zh_dir / "STCharacters.txt")
    weights: dict[str, float] = {}
    for sp, fr in zip(spellings, freqs):
        weights[sp] = max(weights.get(sp, 0.0), math.exp(fr / 22.0))
    total = max(sum(weights.values()), 1.0)
    log_total = math.log(total)
    word_logp = {w: math.log(v) - log_total for w, v in weights.items()}
    return converter, trad_only, simp_only, st_chars_only, word_logp, -log_total - 2.0


def _build_ja_ctx(cache_dir: Path):
    mozc_dir = cache_dir / "ja"
    _, best_surface_cost, pair_pos, default_kata_pos = bja.load_mozc_dictionaries(mozc_dir)
    return bja.build_seg_scores(best_surface_cost), mozc_dir, pair_pos, default_kata_pos


def _build_th_ctx(spellings: list[str], freqs: list[int]):
    vocab = set(spellings)
    costs = {sp: max(0.5, (256.0 - float(fr)) / 25.0) for sp, fr in zip(spellings, freqs)}
    return vocab, costs


def iter_doc_sentences(text: str, lang: str, ctx) -> tuple[list[list[str]], int]:
    """Yields `(list_of_word_sentences, doc_weight)` for any supported language."""
    if lang in bml.LANG_SCRIPT:
        return bml.tokenize_sentences(text, lang), 1
    if lang in ("zh-Hans", "zh-Hant"):
        converter, trad_only, simp_only, st_chars_only, word_logp, def_lp = ctx
        norm_text, _, weight = bzh.normalize_doc(text, lang, converter, trad_only, simp_only, st_chars_only)
        sents = []
        for raw_sent in bzh.SENTENCE_SPLIT_RE.split(norm_text):
            words = []
            for run in bzh.CJK_RUN_RE.findall(raw_sent):
                words.extend(bzh.segment_run(run, word_logp, def_lp))
            if words:
                sents.append(words)
        return sents, weight
    if lang == "ja":
        seg_scores = ctx[0]
        sents = []
        for raw_sent in bja.SENTENCE_SPLIT_RE.split(text):
            words = []
            for run in bja.JA_RUN_RE.findall(raw_sent):
                words.extend(bja.segment_run(run, seg_scores))
            if words:
                sents.append(words)
        return sents, 1
    if lang == "hi":
        sents = []
        for raw_sent in bhi.SENTENCE_SPLIT_RE.split(unicodedata.normalize("NFC", text)):
            words = bhi.extract_tokens(raw_sent)
            if words:
                sents.append(words)
        return sents, 1
    if lang == "th":
        vocab, costs = ctx
        sents = []
        for raw_sent in bth.SENTENCE_SPLIT_RE.split(unicodedata.normalize("NFC", text)):
            words = []
            for run in bth.THAI_RUN_RE.findall(raw_sent):
                words.extend(bth.segment_run(run, vocab, costs))
            if words:
                sents.append(words)
        return sents, 1
    raise ValueError(f"unsupported language: {lang}")


def build_lm_vocab_from_unigrams(
    uni: list[int], spellings: list[str], lang: str, max_words: int = 32768 - N_SPECIALS
) -> tuple[list[str], dict[str, int]]:
    """Selects top `max_words` unique folded spellings observed in the lexicon & training split."""
    is_alpha = lang in bml.LANG_SCRIPT
    folded_counts: Counter[str] = Counter()
    for wid, cnt in enumerate(uni):
        if wid >= len(spellings) or cnt <= 0:
            continue
        tok = bml.lowercase_token(spellings[wid], lang) if is_alpha else spellings[wid]
        if tok:
            folded_counts[tok] += cnt
    chosen = [word for word, _ in folded_counts.most_common(max_words)]
    target_size = round_vocab_size(N_SPECIALS + len(chosen))
    words = SPECIALS_3 + chosen
    if len(words) < target_size:
        words.extend([""] * (target_size - len(words)))
    else:
        words = words[:target_size]
    mapping = {w: i for i, w in enumerate(words) if i >= N_SPECIALS and w}
    return words, mapping


def prepare_language(
    lang: str,
    packs_dir: Path,
    work_dir: Path,
    rebuild_ngram: bool = True,
    max_train_docs: int = 80000,
) -> dict:
    started = time.time()
    cache_dir = packs_dir / "cache"
    corpus_path = c4_path_for(lang, cache_dir)
    pack_dir = packs_dir / lang
    lex_path = pack_dir / f"{lang}.lexicon"
    ngram_path = pack_dir / f"{lang}.ngram"
    if not corpus_path.is_file():
        raise SystemExit(f"[{lang}] missing corpus: {corpus_path}")
    if not lex_path.is_file():
        raise SystemExit(f"[{lang}] missing lexicon: {lex_path}")

    ids, spellings, freqs, lex_entries, lex_pool = read_cvlx_vocab_info(lex_path, lang)
    vocab_size = lex_entries + 2
    start_id, unk_id = lex_entries, lex_entries + 1
    is_alpha = lang in bml.LANG_SCRIPT

    ctx = None
    if lang in ("zh-Hans", "zh-Hant"):
        ctx = _build_zh_ctx(lang, cache_dir, spellings, freqs)
    elif lang == "ja":
        ctx = _build_ja_ctx(cache_dir)
    elif lang == "th":
        ctx = _build_th_ctx(spellings, freqs)

    total_docs_all = count_docs_in_gz(corpus_path)
    raw_train_docs, test_docs = compute_split(total_docs_all)
    train_docs_cap = min(raw_train_docs, max_train_docs)
    test_start_doc = total_docs_all - test_docs

    uni = [0] * vocab_size
    id_bi: Counter[int] = Counter()
    id_tri: Counter[int] = Counter()
    id_quad: Counter[int] = Counter()
    pruned_q1 = 0
    mined_hi: Counter[tuple[str, str]] = Counter() if lang == "hi" else Counter()

    # Pass 1: count CNG3 v5 n-grams on [0, train_docs_cap) and optionally build ja.conn / hi.pair.
    need_lm = (lang not in ENGLISH_VARIANTS) and (lang not in SHARED_LM_PARENT)
    lang_work = work_dir / lang
    if need_lm:
        lang_work.mkdir(parents=True, exist_ok=True)
    # Keep token streams compact in uint16 lex IDs during single pass so we only decompress C4 once.
    # For vocabulary > 65532, fall back to a second pass or int32 buffer; max pack vocab is ~70k -> use uint32 temp.
    train_lex_ids: list[np.ndarray] = [] if need_lm else []
    test_lex_ids: list[np.ndarray] = [] if need_lm else []

    with gzip.open(corpus_path, "rt", encoding="utf-8", errors="replace") as handle:
        for doc_idx, line in enumerate(handle):
            if not line.strip():
                continue
            in_train = doc_idx < train_docs_cap
            in_test = doc_idx >= test_start_doc
            if not in_train and not in_test:
                continue
            obj = json.loads(line)
            text = obj.get("text")
            if not isinstance(text, str) or not text:
                continue
            if lang == "hi" and in_train and doc_idx < 15000:
                mined_hi.update(hpm.extract_mined_pairs([unicodedata.normalize("NFC", text)]))
            sents, weight = iter_doc_sentences(text, lang, ctx)
            if weight <= 0 or not sents:
                continue
            doc_buf: list[int] = []
            for sent in sents:
                if need_lm:
                    doc_buf.append(start_id)
                prev3 = -1
                prev2 = -1
                prev = start_id
                for tok in sent:
                    norm_tok = bml.lowercase_token(tok, lang) if is_alpha else tok
                    wid = ids.get(norm_tok, unk_id)
                    if need_lm:
                        doc_buf.append(wid)
                    if in_train:
                        uni[wid] += weight
                        if wid != unk_id and prev != unk_id:
                            id_bi[(prev << bml.ID_BITS) | wid] += weight
                            if prev2 != -1 and prev2 != unk_id:
                                id_tri[(prev2 << bml.ID_BITS_2) | (prev << bml.ID_BITS) | wid] += weight
                                if prev3 != -1 and prev3 != unk_id:
                                    qkey = (prev3 << bml.ID_BITS_3) | (prev2 << bml.ID_BITS_2) | (prev << bml.ID_BITS) | wid
                                    id_quad[qkey] += weight
                        prev3 = prev2
                        prev2 = prev
                        prev = wid
            if need_lm and doc_buf:
                arr = np.array(doc_buf, dtype=np.uint32)
                if in_train:
                    train_lex_ids.append(arr)
                elif in_test:
                    test_lex_ids.append(arr)
            if in_train and (doc_idx + 1) % bml.PRUNE_EVERY_DOCS == 0:
                if len(id_tri) > bml.MAX_TRIGRAM_ENTRIES:
                    id_tri = Counter({k: v for k, v in id_tri.items() if v > 1})
                if len(id_quad) > bml.MAX_FOURGRAM_ENTRIES:
                    kept_quad: dict[int, int] = {}
                    for k, v in id_quad.items():
                        if v > 1:
                            kept_quad[k] = v
                        else:
                            pruned_q1 += 1
                    id_quad = Counter(kept_quad)

    n1 = pruned_q1
    n2 = n3 = n4 = 0
    for c in id_quad.values():
        if c == 1:
            n1 += 1
        elif c == 2:
            n2 += 1
        elif c == 3:
            n3 += 1
        else:
            n4 += 1

    if rebuild_ngram:
        bml.write_cng3_v5(
            ngram_path, lex_entries, lex_pool, uni, id_bi, id_tri, id_quad,
            min_bigram=3, min_trigram=4, min_fourgram=4, prune=120.0, bits=6,
            quad_coc=(n1, n2, n3, n4),
        )
    if lang == "ja" and ctx is not None:
        _, mozc_dir, pair_pos, default_kata_pos = ctx
        conn_file = mozc_dir / "connection_single_column.txt"
        if conn_file.is_file() and not (pack_dir / "ja.conn").is_file():
            bja.build_ccon_v1(conn_file, lex_path, pair_pos, default_kata_pos, pack_dir / "ja.conn")
    if lang == "hi" and not (pack_dir / "hi.pair").is_file():
        hi_uni = {spellings[i]: uni[i] for i in range(lex_entries) if uni[i] > 0}
        hpm.build_hindi_pair_model(
            pack_dir / "hi.pair",
            Counter(hi_uni),
            mined_pairs=Counter(dict(mined_hi.most_common(800))),
            max_words=18000,
        )
    bml.write_ba_manifest(pack_dir / f"{lang}-manifest.json", lang, pack_dir)

    meta: dict = {
        "lang": lang,
        "total_docs": total_docs_all,
        "train_docs": train_docs_cap,
        "test_docs": test_docs,
        "ngram_bytes": ngram_path.stat().st_size,
        "need_lm": need_lm,
    }

    if need_lm:
        lm_words, lm_map = build_lm_vocab_from_unigrams(uni, spellings, lang)
        remap = np.full(vocab_size, UNKNOWN, dtype=np.uint16)
        remap[start_id] = BOS
        remap[unk_id] = UNKNOWN
        for wid in range(lex_entries):
            tok = bml.lowercase_token(spellings[wid], lang) if is_alpha else spellings[wid]
            mapped = lm_map.get(tok)
            if mapped is not None:
                remap[wid] = mapped

        train_arr = remap[np.concatenate(train_lex_ids)] if train_lex_ids else np.array([BOS], dtype=np.uint16)
        test_arr = remap[np.concatenate(test_lex_ids)] if test_lex_ids else np.array([BOS], dtype=np.uint16)
        del train_lex_ids, test_lex_ids

        vocab_txt = lang_work / "vocab.txt"
        vocab_txt.write_text("\n".join(lm_words) + "\n", encoding="utf-8")
        pack_cvoc(vocab_txt, lang_work / f"{lang}.cvoc", n_specials=N_SPECIALS)
        np.save(lang_work / "train.npy", train_arr)
        np.save(lang_work / "test.npy", test_arr)
        shutil.copyfile(ngram_path, lang_work / f"{lang}.ngram")
        shutil.copyfile(lex_path, lang_work / f"{lang}.lexicon")

        hp = adaptive_hparams(len(train_arr))
        cfg = {
            "lang": lang,
            "vocab": len(lm_words),
            "dim": 128,
            "layers": 4,
            "heads": 4,
            "mlp": 512,
            "context": 16,
            "dropout": hp["dropout"],
            "weight_decay": hp["weight_decay"],
            "window": 32,
            "batch": 256,
            "steps": hp["steps"],
            "lr": hp["lr"],
            "warmup": min(400, hp["steps"] // 10),
            "end_token": True,
            "morph_unk": False,
            "n_specials": N_SPECIALS,
            "seed": 1,
        }
        (lang_work / "config.json").write_text(json.dumps(cfg, indent=1) + "\n", encoding="utf-8")
        meta |= {
            "vocab": len(lm_words),
            "train_tokens": int(len(train_arr)),
            "test_tokens": int(len(test_arr)),
            "oov_rate": round(float((test_arr == UNKNOWN).mean()), 4),
            "steps": hp["steps"],
            "dropout": hp["dropout"],
        }

    meta["seconds"] = round(time.time() - started, 1)
    print(f"[{lang}] prepared: {json.dumps(meta)}", flush=True)
    return meta


def _eval_language_test(
    lang: str,
    model: ContextLM,
    lang_work: Path,
    device: torch.device,
    max_words: int = 8000,
) -> dict:
    """Evaluates CNG3 v5 vs Neural 128x4 vs Blend(0.7) on disjoint held-out `test.npy`."""
    test_arr = np.load(lang_work / "test.npy")
    lm_words = (lang_work / "vocab.txt").read_text(encoding="utf-8").split("\n")
    vocab_size = model.embed.num_embeddings
    ng = bs.NGram(lang_work / f"{lang}.ngram", lang_work / f"{lang}.lexicon")
    is_alpha = lang in bml.LANG_SCRIPT
    if is_alpha:
        ng_ids, _, _, _, _ = read_cvlx_vocab_info(lang_work / f"{lang}.lexicon", lang)
        ng.ids = ng_ids

    # Shared vocabulary C between ContextLM and CNG3 lexicon.
    c_lm_ids = []
    c_ng_ids = []
    for wid in range(N_SPECIALS, min(len(lm_words), vocab_size)):
        w = lm_words[wid]
        if not w:
            continue
        ng_id = ng.ids.get(w)
        if ng_id is None and is_alpha:
            ng_id = ng.ids.get(bml.lowercase_token(w, lang))
        if ng_id is not None:
            c_lm_ids.append(wid)
            c_ng_ids.append(ng_id)
    c_lm_arr = np.array(c_lm_ids, dtype=np.int64)
    c_ng_arr = np.array(c_ng_ids, dtype=np.int64)
    lm_to_c = {int(wid): idx for idx, wid in enumerate(c_lm_ids)}
    c_len = len(c_lm_ids)

    # Collect held-out (context, target_c_idx) jobs from test.npy.
    jobs: list[tuple[list[int], list[str], int]] = []
    ctx_ids: list[int] = [BOS]
    ctx_words: list[str] = []
    for tok in test_arr.tolist():
        if tok == BOS:
            ctx_ids = [BOS]
            ctx_words = []
            continue
        target_c = lm_to_c.get(tok)
        if target_c is not None and len(ctx_words) >= 0:
            jobs.append((ctx_ids[-16:], ctx_words[-3:], target_c))
            if len(jobs) >= max_words:
                break
        ctx_ids.append(tok)
        ctx_words.append(lm_words[tok] if tok >= N_SPECIALS else "<unk>")

    if not jobs:
        return {"lang": lang, "words": 0, "pass": False}

    def ng_vec(words_ctx: list[str]) -> np.ndarray:
        if ng.version == 5:
            z, f_id, s_id = ng.context(words_ctx)
            vec = ng.kn_uni.copy()
            b_lo, b_hi = ng.bi_start[s_id], ng.bi_start[s_id + 1]
            if b_lo < b_hi:
                bo1 = ng.bo1_book[ng.uni_bo[s_id]]
                vec += bo1
                vec[ng.bi_word[b_lo:b_hi]] = ng.bi_book[ng.bi_code[b_lo:b_hi]]
            if f_id is not None:
                c2 = ng._find(ng.ctx_word, ng.ctx_start[f_id], ng.ctx_start[f_id + 1], s_id)
                if c2 is not None:
                    t_lo, t_hi = ng.tri_start[c2], ng.tri_start[c2 + 1]
                    if t_lo < t_hi:
                        vec += ng.bo2_book[ng.bo2_code[c2]]
                        vec[ng.tri_word[t_lo:t_hi]] = ng.tri_book[ng.tri_code[t_lo:t_hi]]
                    if z is not None:
                        c3 = ng._find(ng.ctx3_word, ng.ctx3_start[c2], ng.ctx3_start[c2 + 1], z)
                        if c3 is not None:
                            q_lo, q_hi = ng.quad_start[c3], ng.quad_start[c3 + 1]
                            if q_lo < q_hi:
                                vec += ng.bo3_book[ng.bo3_code[c3]]
                                vec[ng.quad_word[q_lo:q_hi]] = ng.quad_book[ng.quad_code[q_lo:q_hi]]
            return vec[c_ng_arr]
        return ng.kn_uni[c_ng_arr]

    tallies = {name: [0.0, 0, 0] for name in ("cng3", "neural", "blend")}
    model.eval()
    with torch.no_grad():
        for b0 in range(0, len(jobs), 256):
            chunk = jobs[b0 : b0 + 256]
            tokens = torch.full((len(chunk), model.context), PAD, dtype=torch.long)
            for row, (cid, _, _) in enumerate(chunk):
                seq = cid[-model.context :]
                tokens[row, model.context - len(seq) :] = torch.tensor(seq, dtype=torch.long)
            logits = model(tokens.to(device))[:, -1].float()
            logits[:, :N_SPECIALS] = -1e9
            nn_lp = torch.log_softmax(logits, dim=-1).cpu().numpy()
            for row, (_, cwords, tgt) in enumerate(chunk):
                ours = nn_lp[row][c_lm_arr]
                ngv = ng_vec(cwords)
                blend = (1.0 - BLEND_WEIGHT) * ngv + BLEND_WEIGHT * np.maximum(ours, FLOOR)
                for name, vec in (("cng3", ngv), ("neural", ours), ("blend", blend)):
                    m = float(vec.max())
                    lse = m + math.log(float(np.exp(vec - m).sum()))
                    tallies[name][0] += float(vec[tgt]) - lse
                    rank = int((vec > vec[tgt]).sum())
                    tallies[name][1] += int(rank == 0)
                    tallies[name][2] += int(rank < 3)

    n = len(jobs)
    res = {"lang": lang, "words": n, "shared_vocab": c_len}
    for name, (lp_sum, t1, t3) in tallies.items():
        res[f"{name}_ppl"] = round(math.exp(-lp_sum / n), 1)
        res[f"{name}_top1"] = round(100.0 * t1 / n, 2)
        res[f"{name}_top3"] = round(100.0 * t3 / n, 2)
    res["pass"] = (res["blend_ppl"] < res["cng3_ppl"]) and (res["blend_top3"] >= res["cng3_top3"])
    return res


def train_one_language(lang: str, work_dir: Path, out_dir: Path, device: torch.device) -> dict:
    lang_work = work_dir / lang
    cfg = json.loads((lang_work / "config.json").read_text(encoding="utf-8"))
    run_dir = out_dir / lang
    run_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = run_dir / "best.pt"
    eval_path = run_dir / "eval.json"
    if eval_path.is_file() and ckpt_path.is_file():
        print(f"[{lang}] cached training + eval, skipping", flush=True)
        return json.loads(eval_path.read_text(encoding="utf-8"))

    arr = np.load(lang_work / "train.npy")
    cut = max(cfg["window"] + 2, int(len(arr) * 0.99))
    tr_arr, va_arr = arr[:cut], arr[cut:]
    if len(va_arr) <= cfg["window"] + 1:
        va_arr = tr_arr[-min(len(tr_arr), 16384) :]

    rng = np.random.default_rng(cfg["seed"])

    def sample_batch(src: np.ndarray, bsz: int) -> torch.Tensor:
        hi = max(1, len(src) - cfg["window"] - 1)
        starts = rng.integers(0, hi, size=bsz)
        out = np.empty((bsz, cfg["window"] + 1), dtype=np.int64)
        for i, st in enumerate(starts):
            out[i] = src[st : st + cfg["window"] + 1]
        return torch.from_numpy(out).to(device, non_blocking=True)

    torch.manual_seed(cfg["seed"])
    model = ContextLM(
        vocab=cfg["vocab"], dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"],
        mlp=cfg["mlp"], context=cfg["context"], dropout=cfg["dropout"], n_specials=N_SPECIALS,
    ).to(device)
    decay = [p for _, p in model.named_parameters() if p.dim() >= 2]
    no_decay = [p for _, p in model.named_parameters() if p.dim() < 2]
    opt = torch.optim.AdamW(
        [{"params": decay, "weight_decay": cfg["weight_decay"]}, {"params": no_decay, "weight_decay": 0.0}],
        lr=cfg["lr"], betas=(0.9, 0.98),
    )
    amp = device.type == "cuda"
    val_batches = [sample_batch(va_arr, cfg["batch"]) for _ in range(25)]
    best_val = float("inf")
    started = time.time()
    eval_every = max(500, cfg["steps"] // 6)

    for step in range(cfg["steps"]):
        if step < cfg["warmup"]:
            lr = cfg["lr"] * (step + 1) / max(1, cfg["warmup"])
        else:
            prog = (step - cfg["warmup"]) / max(1, cfg["steps"] - cfg["warmup"])
            lr = cfg["lr"] * (0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * min(prog, 1.0))))
        for group in opt.param_groups:
            group["lr"] = lr
        batch = sample_batch(tr_arr, cfg["batch"])
        inputs, targets = batch[:, :-1], batch[:, 1:]
        keep = (targets >= N_SPECIALS) | (targets == BOS)
        with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
            hidden = model.hidden(inputs)[keep]
            logits = model.logits(hidden).float()
            loss = F.cross_entropy(logits, targets[keep])
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        opt.step()

        if (step + 1) % eval_every == 0 or (step + 1) == cfg["steps"]:
            model.eval()
            w_tot, w_n = 0.0, 0
            with torch.no_grad(), torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
                for vb in val_batches:
                    vi, vt = vb[:, :-1], vb[:, 1:]
                    keep_w = vt >= N_SPECIALS
                    if not keep_w.any():
                        continue
                    wl = model.logits(model.hidden(vi)[keep_w]).float()
                    wl[:, :N_SPECIALS] = -1e9
                    w_tot += float(F.cross_entropy(wl, vt[keep_w], reduction="sum"))
                    w_n += int(keep_w.sum())
            val_loss = w_tot / max(w_n, 1)
            model.train()
            if val_loss < best_val:
                best_val = val_loss
                torch.save({"model": model.state_dict(), "config": cfg}, ckpt_path)

    best_state = torch.load(ckpt_path, map_location=device, weights_only=False)
    model.load_state_dict(best_state["model"])
    shutil.copyfile(lang_work / "vocab.txt", run_dir / "vocab.txt")
    eval_res = _eval_language_test(lang, model, lang_work, device)
    eval_res["train_seconds"] = round(time.time() - started, 1)
    eval_res["best_val_ppl"] = round(math.exp(best_val), 1)
    eval_res["vocab"] = cfg["vocab"]
    eval_res["steps"] = cfg["steps"]
    eval_path.write_text(json.dumps(eval_res, indent=1) + "\n", encoding="utf-8")
    print(f"[{lang}] done ({eval_res['train_seconds']}s): {json.dumps(eval_res)}", flush=True)
    return eval_res


def export_and_package_language(
    lang: str,
    work_dir: Path,
    runs_dir: Path,
    packs_dir: Path,
    dist_dir: Path,
    precision: str = "int8",
) -> dict:
    from .lm_export import convert, package_size

    pack_dir = packs_dir / lang
    src_lm_lang = SHARED_LM_PARENT.get(lang, lang)
    has_neural = False
    pack_note = {}

    if src_lm_lang not in ENGLISH_VARIANTS:
        eval_file = runs_dir / src_lm_lang / "eval.json"
        ckpt_file = runs_dir / src_lm_lang / "best.pt"
        cvoc_src = work_dir / src_lm_lang / f"{src_lm_lang}.cvoc"
        if eval_file.is_file() and ckpt_file.is_file() and cvoc_src.is_file():
            eval_res = json.loads(eval_file.read_text(encoding="utf-8"))
            if eval_res.get("pass"):
                state = torch.load(ckpt_file, map_location="cpu", weights_only=False)
                cfg = state["config"]
                model = ContextLM(
                    vocab=cfg["vocab"], dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"],
                    mlp=cfg["mlp"], context=cfg["context"], n_specials=N_SPECIALS,
                )
                model.load_state_dict(state["model"])
                model.eval()
                tmp_dir = work_dir / "_export_tmp" / lang
                shutil.rmtree(tmp_dir, ignore_errors=True)
                tmp_dir.mkdir(parents=True, exist_ok=True)
                mlmodel = convert(model, precision, end_token=True)
                pkg_path = tmp_dir / f"{lang}.mlpackage"
                mlmodel.save(str(pkg_path))
                subprocess.run(
                    ["xcrun", "coremlcompiler", "compile", str(pkg_path), str(tmp_dir)],
                    check=True, stdout=subprocess.DEVNULL,
                )
                compiled = tmp_dir / f"{lang}.mlmodelc"
                out_archive = pack_dir / f"{lang}.mlmodelc.pack"
                bml.pack_cmlc_archive(compiled, out_archive)
                shutil.copyfile(cvoc_src, pack_dir / f"{lang}.cvoc")
                pack_note["mlmodelc_pack_kb"] = out_archive.stat().st_size // 1024
                pack_note["cvoc_kb"] = (pack_dir / f"{lang}.cvoc").stat().st_size // 1024
                pack_note["mlpackage_mb"] = round(package_size(pkg_path) / 1e6, 2)
                shutil.rmtree(tmp_dir, ignore_errors=True)
                has_neural = True

    if not has_neural:
        for ext in (".mlmodelc.pack", ".cvoc"):
            (pack_dir / f"{lang}{ext}").unlink(missing_ok=True)

    bml.write_ba_manifest(pack_dir / f"{lang}-manifest.json", lang, pack_dir)
    dist_dir.mkdir(parents=True, exist_ok=True)
    aar_path = dist_dir / f"lang-{lang.lower()}.aar"
    aar_path.unlink(missing_ok=True)
    subprocess.run(
        ["xcrun", "ba-package", "package", f"{lang}-manifest.json", "--output-path", str(aar_path.resolve())],
        cwd=str(pack_dir.resolve()),
        check=True,
    )
    info = {"lang": lang, "neural": has_neural, "aar_kb": aar_path.stat().st_size // 1024} | pack_note
    print(f"[{lang}] packaged {aar_path.name}: {json.dumps(info)}", flush=True)
    return info


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare-all")
    p.add_argument("--packs-dir", required=True, type=Path)
    p.add_argument("--work-dir", required=True, type=Path)
    p.add_argument("--langs", nargs="*", default=ALL_PACKS)
    p.add_argument("--no-rebuild-ngram", action="store_true")
    p.add_argument("--max-train-docs", type=int, default=80000)

    t = sub.add_parser("train-all")
    t.add_argument("--work-dir", required=True, type=Path)
    t.add_argument("--out-dir", required=True, type=Path)
    t.add_argument("--langs", nargs="*")
    t.add_argument("--device")

    e = sub.add_parser("export-all")
    e.add_argument("--work-dir", required=True, type=Path)
    e.add_argument("--runs-dir", required=True, type=Path)
    e.add_argument("--packs-dir", required=True, type=Path)
    e.add_argument("--dist-dir", required=True, type=Path)
    e.add_argument("--langs", nargs="*", default=ALL_PACKS)
    e.add_argument("--precision", choices=("int8", "fp16"), default="int8")

    args = parser.parse_args()
    if args.cmd == "prepare-all":
        args.work_dir.mkdir(parents=True, exist_ok=True)
        summary = [
            prepare_language(lang, args.packs_dir, args.work_dir,
                             rebuild_ngram=not args.no_rebuild_ngram,
                             max_train_docs=args.max_train_docs)
            for lang in args.langs
        ]
        (args.work_dir / "prepare_summary.json").write_text(json.dumps(summary, indent=1) + "\n", encoding="utf-8")
    elif args.cmd == "train-all":
        if (args.work_dir / "REDIRECT_TO_256X4").is_file():
            from . import fineweb_multilang as fwml

            fwml.run_train_all(
                work_dir=args.work_dir.parent / "multilang-lm-256x4",
                out_dir=args.out_dir.parent / "multilang-lm-256x4",
                langs=args.langs,
                device_name=args.device,
            )
            return
        device = torch.device(args.device or ("cuda" if torch.cuda.is_available() else "cpu"))
        langs = args.langs or sorted(
            d.name for d in args.work_dir.iterdir() if d.is_dir() and (d / "config.json").is_file()
        )
        results = [train_one_language(lang, args.work_dir, args.out_dir, device) for lang in langs]
        (args.out_dir / "multilang_eval_summary.json").write_text(
            json.dumps(results, indent=1) + "\n", encoding="utf-8"
        )
    else:
        packaged = [
            export_and_package_language(lang, args.work_dir, args.runs_dir, args.packs_dir, args.dist_dir, args.precision)
            for lang in args.langs
        ]
        (args.work_dir / "package_summary.json").write_text(json.dumps(packaged, indent=1) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
