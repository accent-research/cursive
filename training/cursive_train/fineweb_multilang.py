"""Well-fed 256x4 per-language & regional non-US ContextLM pipeline (FineWeb + FineWeb-2, ODC-By 1.0).

Covers all 63 optional language packs (including TLD-filtered regional corpora for en-GB, en-CA,
en-AU, and fr-CA), counting CNG3 v5 MKN 4-grams, building 32K vocabularies (9 specials with
morphological/casing <unk-*> buckets for English variants; 3 specials otherwise), extracting
conversational training subsets for WiSE-FT, training 256x4 ContextLM checkpoints with end_token,
evaluating on disjoint held-out test splits, and exporting fp16 Core ML CMLC v1 archives.

Streams raw token IDs to disk (`_raw_*.u32`) and encodes morphological `<unk-*>` buckets on the
fly so peak RSS stays under ~500 MB even when building three regional English packs at once.
`pyarrow` is imported lazily inside download/scan functions so air-gapped GPU hosts running
`train-all` only require `torch` and `numpy`.

Subcommands:
    prepare-all --packs-dir <dir> --work-dir <dir> [--push-remote <ssh:path>] [--workers 2]
    train-all   --work-dir <dir> --out-dir <dir> [--langs ...] [--device cuda]
    export-all  --work-dir <dir> --runs-dir <dir> --packs-dir <dir> --dist-dir <dir> [--precision fp16]
"""

from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
import math
from multiprocessing import Pool
from pathlib import Path
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request

import numpy as np
import torch
from torch.nn import functional as F

from . import beamsearch as bs
from . import multilang_lm as mlm
from .lm_data import classify_unk
from .lm_export import pack_cvoc
from .lm_model import BOS, MORPH_SPECIALS, PAD, UNKNOWN, ContextLM
from .morph_unk import compile_morph_classifier, specials_for_lang
from .paths import TRAINING_DIR

REPO_ROOT = TRAINING_DIR.parent
DICT_SCRIPTS = REPO_ROOT / "scripts" / "dictionary"
if str(DICT_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(DICT_SCRIPTS))

import build_japanese_pack as bja  # noqa: E402
import build_multilang_pack as bml  # noqa: E402
import hindi_pair_model as hpm  # noqa: E402

FINEWEB_REV = "9bb295ddab0e05d785b879661af7260fed5140fc"
FINEWEB2_REV = "af9c13333eb981300149d5ca60a8e9d659b276b9"
FINEWEB_BASE = f"https://huggingface.co/datasets/HuggingFaceFW/fineweb/resolve/{FINEWEB_REV}"
FINEWEB2_BASE = f"https://huggingface.co/datasets/HuggingFaceFW/fineweb-2/resolve/{FINEWEB2_REV}"
FINEWEB2_TREE = f"https://huggingface.co/api/datasets/HuggingFaceFW/fineweb-2/tree/{FINEWEB2_REV}/data"

PRIORITY_PACKS: list[str] = [
    # Regional English & Canadian French first
    "en-GB", "en-CA", "en-AU", "fr-CA",
    # Flagship website & high-traffic packs
    "es", "fr-FR", "de", "pt", "it", "nl", "ru", "zh-Hans", "zh-Hant",
    "ja", "ko", "hi", "th", "ar", "tr", "pl", "uk", "vi", "id",
    # Remaining European, RTL, Cyrillic, Nordic, Asian & regional packs (40)
    "fa", "cs", "ro", "sv", "no", "da", "fi", "el", "hu", "he", "sk", "bg",
    "ca", "ms", "sr", "sl", "lt", "lv", "et", "sq", "az", "ur", "kk", "ka",
    "uz", "hy", "mk", "is", "be", "af", "fil", "gl", "mn", "eu", "ky",
    "sw", "tg", "cy", "ga", "mt",
]
assert len(PRIORITY_PACKS) == 63, f"expected 63 packs, got {len(PRIORITY_PACKS)}"

ENGLISH_REGIONAL_TLDS: dict[str, str] = {"en-GB": "uk", "en-CA": "ca", "en-AU": "au"}
FINEWEB2_SUBSETS: dict[str, list[str]] = {
    "af": ["afr_Latn"], "ar": ["arb_Arab"], "az": ["azj_Latn"], "be": ["bel_Cyrl"],
    "bg": ["bul_Cyrl"], "ca": ["cat_Latn"], "cs": ["ces_Latn"], "cy": ["cym_Latn"],
    "da": ["dan_Latn"], "de": ["deu_Latn"], "el": ["ell_Grek"], "es": ["spa_Latn"],
    "et": ["ekk_Latn"], "eu": ["eus_Latn"], "fa": ["fas_Arab"], "fi": ["fin_Latn"],
    "fil": ["fil_Latn"], "fr-FR": ["fra_Latn"], "fr-CA": ["fra_Latn"], "ga": ["gle_Latn"],
    "gl": ["glg_Latn"], "he": ["heb_Hebr"], "hi": ["hin_Deva"], "hu": ["hun_Latn"],
    "hy": ["hye_Armn"], "id": ["ind_Latn"], "is": ["isl_Latn"], "it": ["ita_Latn"],
    "ja": ["jpn_Jpan"], "ka": ["kat_Geor"], "kk": ["kaz_Cyrl"], "ko": ["kor_Hang"],
    "ky": ["kir_Cyrl"], "lt": ["lit_Latn"], "lv": ["lvs_Latn"], "mk": ["mkd_Cyrl"],
    "mn": ["khk_Cyrl"], "ms": ["zsm_Latn"], "mt": ["mlt_Latn"], "nl": ["nld_Latn"],
    "no": ["nob_Latn", "nno_Latn"], "pl": ["pol_Latn"], "pt": ["por_Latn"], "ro": ["ron_Latn"],
    "ru": ["rus_Cyrl"], "sk": ["slk_Latn"], "sl": ["slv_Latn"], "sq": ["als_Latn"],
    "sr": ["srp_Cyrl"], "sv": ["swe_Latn"], "sw": ["swh_Latn"], "tg": ["tgk_Cyrl"],
    "th": ["tha_Thai"], "tr": ["tur_Latn"], "uk": ["ukr_Cyrl"], "ur": ["urd_Arab"],
    "uz": ["uzn_Latn"], "vi": ["vie_Latn"], "zh-Hans": ["cmn_Hani"], "zh-Hant": ["cmn_Hani"],
}
DP_SEGMENTED_LANGS = {"zh-Hans", "zh-Hant", "ja", "th"}
WISEFT_TAUS = (0.0, 0.25, 0.35)
DEFAULT_TEST_TOKENS = 3_000_000
DEFAULT_CHAT_TOKENS = 25_000_000
BATCH_ROWS = 8192
RAW_FLUSH_TOKENS = 250_000
REMAP_CHUNK_TOKENS = 4_000_000
MAX_BIGRAM_ENTRIES = 4_000_000
MAX_TRIGRAM_ENTRIES = 1_800_000
MAX_FOURGRAM_ENTRIES = 2_200_000
REPO_SLUG = "accent-research/cursive"
NIGHTLY_PAUSE_START_MIN = 6 * 60 + 45
NIGHTLY_PAUSE_END_MIN = 7 * 60 + 20

_CI_CACHE: tuple[float, list[str]] = (0.0, [])


def log(msg: str) -> None:
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    print(f"[{stamp}] {msg}", flush=True)


def _in_nightly_window() -> bool:
    now = datetime.now(timezone.utc)
    mins = now.hour * 60 + now.minute
    return NIGHTLY_PAUSE_START_MIN <= mins <= NIGHTLY_PAUSE_END_MIN


def _active_gh_runs(max_age: float = 90.0) -> list[str]:
    global _CI_CACHE
    now = time.monotonic()
    if now - _CI_CACHE[0] < max_age:
        return _CI_CACHE[1]
    try:
        proc = subprocess.run(
            ["gh", "run", "list", "--repo", REPO_SLUG, "--limit", "6", "--json", "status,workflowName"],
            capture_output=True, text=True, timeout=20, check=False,
        )
        if proc.returncode != 0:
            _CI_CACHE = (now, [])
            return []
        active = [
            f"{r.get('workflowName') or 'workflow'} ({r.get('status')})"
            for r in json.loads(proc.stdout or "[]")
            if r.get("status") != "completed"
        ]
        _CI_CACHE = (now, active)
        return active
    except (subprocess.SubprocessError, json.JSONDecodeError, OSError):
        _CI_CACHE = (now, [])
        return []


def wait_if_ci_or_nightly(work_dir: Path) -> None:
    last_reason = None
    while True:
        reason = None
        if (work_dir / "PAUSE").exists():
            reason = "PAUSE sentinel present"
        elif _in_nightly_window():
            reason = "within nightly CI window (06:45-07:20 UTC)"
        else:
            runs = _active_gh_runs()
            if runs:
                reason = "GitHub Actions active: " + ", ".join(runs)
        if reason is None:
            if last_reason is not None:
                log("host idle; resuming FineWeb prepare-all")
            return
        if reason != last_reason:
            log(f"[pause] {reason}")
            last_reason = reason
        time.sleep(30 if "PAUSE" in reason else 60)


def url_tld(url: str | None) -> str:
    if not url:
        return ""
    try:
        host = (urllib.parse.urlsplit(url).hostname or "").lower().rstrip(".")
    except ValueError:
        return ""
    if not host or "." not in host:
        return host
    return host.rsplit(".", 1)[-1]


def match_english_region(url: str | None) -> str | None:
    tld = url_tld(url)
    if tld == "uk":
        return "en-GB"
    if tld == "ca":
        return "en-CA"
    if tld == "au":
        return "en-AU"
    return None


def stable_is_test(key: str, mod: int = 20) -> bool:
    digest = hashlib.blake2b(key.encode("utf-8", errors="replace"), digest_size=4).digest()
    return int.from_bytes(digest, "little") % mod == 0


def adaptive_256x4_hparams(train_tokens: int) -> dict:
    if train_tokens >= 240_000_000:
        return {"base_steps": 90_000, "chat_steps": 6_000, "dropout": 0.05, "weight_decay": 0.01, "lr": 2.0e-3}
    if train_tokens >= 150_000_000:
        return {"base_steps": 65_000, "chat_steps": 5_000, "dropout": 0.06, "weight_decay": 0.012, "lr": 2.0e-3}
    steps = max(30_000, min(60_000, int(3.0 * train_tokens / 8192)))
    return {"base_steps": steps, "chat_steps": 4_000, "dropout": 0.08, "weight_decay": 0.015, "lr": 1.8e-3}


def token_target_for(lang: str) -> int:
    if lang == "en-GB":
        return 220_000_000
    if lang == "en-CA":
        return 180_000_000
    if lang == "en-AU":
        return 160_000_000
    if lang == "fr-CA":
        return 180_000_000
    if lang in DP_SEGMENTED_LANGS or lang == "hi":
        return 160_000_000
    return 250_000_000


def is_conversational_sentence(sent_ids: list[int], unk_id: int, n_specials: int, vocab_limit: int) -> bool:
    length = len(sent_ids)
    if length < 4 or length > 22:
        return False
    unks = 0
    core = 0
    core_cutoff = min(vocab_limit, n_specials + 5000)
    for tid in sent_ids:
        if tid == unk_id or (n_specials > 3 and 2 <= tid < n_specials):
            unks += 1
        elif n_specials <= tid < core_cutoff:
            core += 1
    return (unks <= max(1, length // 8)) and (core / length >= 0.72)


def build_lm_vocab(
    uni: list[int], spellings: list[str], lang: str, morph_unk: list[str] | bool
) -> tuple[list[str], dict[str, int]]:
    specials = morph_unk if isinstance(morph_unk, list) else (MORPH_SPECIALS if morph_unk else mlm.SPECIALS_3)
    n_spec = len(specials)
    max_words = 32768 - n_spec
    is_alpha = lang in bml.LANG_SCRIPT
    folded: Counter[str] = Counter()
    for wid, cnt in enumerate(uni):
        if wid >= len(spellings) or cnt <= 0:
            continue
        tok = bml.lowercase_token(spellings[wid], lang) if is_alpha else spellings[wid]
        if tok:
            folded[tok] += cnt
    chosen = [w for w, _ in folded.most_common(max_words)]
    target = mlm.round_vocab_size(n_spec + len(chosen))
    words = specials + chosen
    if len(words) < target:
        words.extend([""] * (target - len(words)))
    else:
        words = words[:target]
    mapping = {w: i for i, w in enumerate(words) if i >= n_spec and w}
    return words, mapping


def list_fineweb2_shards(subset: str) -> list[str]:
    url = f"{FINEWEB2_TREE}/{subset}/train?limit=200"
    req = urllib.request.Request(url, headers={"User-Agent": "cursive-train/1.3"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        items = json.loads(resp.read().decode("utf-8"))
    return sorted(x["path"] for x in items if x.get("type") == "file" and x["path"].endswith(".parquet"))


def _has_valid_parquet_magic(path: Path) -> bool:
    if not path.is_file() or path.stat().st_size < 12:
        return False
    with path.open("rb") as fh:
        head = fh.read(4)
        fh.seek(-4, 2)
        tail = fh.read(4)
    return head == b"PAR1" and tail == b"PAR1"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download_parquet_with_sha(url: str, dest: Path) -> str:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_file() and dest.stat().st_size > 0:
        dest.unlink()
    tmp = dest.with_suffix(".part")
    for attempt in range(1, 6):
        tmp.unlink(missing_ok=True)
        try:
            subprocess.run(
                ["curl", "--http1.1", "-fSL", "--retry", "3", "--retry-delay", "5", "-o", str(tmp), url],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            if not _has_valid_parquet_magic(tmp):
                raise ValueError(f"truncated or invalid parquet stream (missing PAR1 header/footer): {url}")
            break
        except (subprocess.CalledProcessError, ValueError, OSError):
            tmp.unlink(missing_ok=True)
            if attempt == 5:
                raise
            time.sleep(10 * attempt)
    digest_sha = sha256_file(tmp)
    tmp.replace(dest)
    return digest_sha


def push_language_to_remote(lang_work: Path, remote_root: str, keep_arrays: bool) -> None:
    lang = lang_work.name
    remote_dir = f"{remote_root.rstrip('/')}/{lang}"
    # Sync payload first without READY, then push READY atomically last so GPU never reads partial data.
    subprocess.run(
        ["rsync", "-rlptz", "--exclude=READY", "--exclude=_raw_*", f"{lang_work}/", f"{remote_dir}/"],
        check=True,
    )
    ready = lang_work / "READY"
    if ready.is_file():
        subprocess.run(["rsync", "-rlptz", str(ready), f"{remote_dir}/READY"], check=True)
    if not keep_arrays:
        for name in ("train.npy", "conversational.npy", "test.npy"):
            (lang_work / name).unlink(missing_ok=True)
    log(f"[{lang}] pushed to remote (keep_arrays={keep_arrays})")


def push_failure_marker(lang_work: Path, remote_root: str | None) -> None:
    marker = lang_work / "PREPARE_FAILED"
    if not remote_root or not marker.is_file():
        return
    remote_dir = f"{remote_root.rstrip('/')}/{lang_work.name}"
    subprocess.run(
        ["rsync", "-rlptz", "--include=PREPARE_FAILED", "--exclude=*", f"{lang_work}/", f"{remote_dir}/"],
        check=False,
    )


def sync_cached_to_remote(
    work_dir: Path, remote_root: str, langs: list[str] | None = None, keep_arrays: bool = False,
) -> list[str]:
    targets = langs or PRIORITY_PACKS
    pushed: list[str] = []
    for lang in targets:
        lang_work = work_dir / lang
        if not (lang_work / "READY").is_file() or not (lang_work / "train.npy").is_file():
            continue
        (lang_work / "PREPARE_FAILED").unlink(missing_ok=True)
        push_language_to_remote(lang_work, remote_root, keep_arrays=keep_arrays)
        pushed.append(lang)
    log(f"sync-remote completed: pushed {len(pushed)} locally cached packs")
    return pushed


class PackAccumulator:
    """Disk-backed accumulator for CNG3 v5 n-grams and raw uint32 token streams (< 500 MB RSS)."""

    def __init__(
        self,
        lang: str,
        packs_dir: Path,
        work_dir: Path,
        target_train: int,
        reuse_ngram_path: Path | None = None,
    ):
        self.lang = lang
        self.pack_dir = packs_dir / lang
        self.work_dir = work_dir / lang
        self.work_dir.mkdir(parents=True, exist_ok=True)
        self.lex_path = self.pack_dir / f"{lang}.lexicon"
        self.target_train = target_train
        self.specials = specials_for_lang(lang)
        self.n_specials = len(self.specials)
        self.morph_unk = self.n_specials > 3
        self._classify_unk = compile_morph_classifier(self.specials)
        self.reuse_ngram_path = (
            reuse_ngram_path if (reuse_ngram_path is not None and reuse_ngram_path.is_file()) else None
        )
        self.is_alpha = lang in bml.LANG_SCRIPT
        self.ids, self.spellings, self.freqs, self.lex_entries, self.lex_pool = mlm.read_cvlx_vocab_info(
            self.lex_path, lang
        )
        self.vocab_size = self.lex_entries + 2
        self.start_id = self.lex_entries
        self.unk_id = self.lex_entries + 1
        self.uni = [0] * self.vocab_size
        self.id_bi: Counter[int] = Counter()
        self.id_tri: Counter[int] = Counter()
        self.id_quad: Counter[int] = Counter()
        self.pruned_q1 = 0
        self.train_tokens = 0
        self.test_tokens = 0
        self.train_docs = 0
        self.test_docs = 0
        self.docs_seen = 0
        self.mined_hi: Counter[tuple[str, str]] = Counter()
        self.sources: list[dict] = []
        self._chunk_train: list[int] = []
        self._chunk_test: list[int] = []
        self._raw_train_path = self.work_dir / "_raw_train.u32"
        self._raw_test_path = self.work_dir / "_raw_test.u32"
        self._raw_train_path.unlink(missing_ok=True)
        self._raw_test_path.unlink(missing_ok=True)
        self._raw_train_fh = self._raw_train_path.open("wb")
        self._raw_test_fh = self._raw_test_path.open("wb")

    def close_raw(self) -> None:
        if not self._raw_train_fh.closed:
            if self._chunk_train:
                np.asarray(self._chunk_train, dtype=np.uint32).tofile(self._raw_train_fh)
                self._chunk_train.clear()
            self._raw_train_fh.close()
        if not self._raw_test_fh.closed:
            if self._chunk_test:
                np.asarray(self._chunk_test, dtype=np.uint32).tofile(self._raw_test_fh)
                self._chunk_test.clear()
            self._raw_test_fh.close()

    def is_full(self) -> bool:
        return self.train_tokens >= self.target_train and self.test_tokens >= DEFAULT_TEST_TOKENS

    def needs_train(self) -> bool:
        return self.train_tokens < self.target_train

    def needs_test(self) -> bool:
        return self.test_tokens < DEFAULT_TEST_TOKENS

    def add_sentences(self, sents: list[list[str]], weight: int, is_test: bool, raw_text: str | None = None) -> None:
        if weight <= 0 or not sents:
            return
        if is_test and not self.needs_test():
            return
        if not is_test and not self.needs_train():
            return
        if self.lang == "hi" and not is_test and self.train_docs < 20_000 and raw_text:
            self.mined_hi.update(hpm.extract_mined_pairs([raw_text]))
        if is_test:
            self.test_docs += 1
        else:
            self.train_docs += 1
        self.docs_seen += 1
        buf = self._chunk_test if is_test else self._chunk_train
        added = 0
        for sent in sents:
            buf.append(self.start_id)
            added += 1
            prev3 = prev2 = -1
            prev = self.start_id
            for tok_idx, tok in enumerate(sent):
                norm_tok = bml.lowercase_token(tok, self.lang) if self.is_alpha else tok
                wid = self.ids.get(norm_tok, self.unk_id)
                if self.morph_unk and wid == self.unk_id:
                    bucket = self._classify_unk(tok, tok_idx == 0)
                    buf.append(self.lex_entries + 1 + (bucket - 2))
                else:
                    buf.append(wid)
                added += 1
                if not is_test:
                    self.uni[wid] += weight
                    if self.reuse_ngram_path is None and wid != self.unk_id and prev != self.unk_id:
                        self.id_bi[(prev << bml.ID_BITS) | wid] += weight
                        if prev2 != -1 and prev2 != self.unk_id:
                            self.id_tri[(prev2 << bml.ID_BITS_2) | (prev << bml.ID_BITS) | wid] += weight
                            if prev3 != -1 and prev3 != self.unk_id:
                                qkey = (
                                    (prev3 << bml.ID_BITS_3)
                                    | (prev2 << bml.ID_BITS_2)
                                    | (prev << bml.ID_BITS)
                                    | wid
                                )
                                self.id_quad[qkey] += weight
                    prev3, prev2, prev = prev2, prev, wid
        if is_test:
            self.test_tokens += added
            if len(self._chunk_test) >= RAW_FLUSH_TOKENS:
                np.asarray(self._chunk_test, dtype=np.uint32).tofile(self._raw_test_fh)
                self._chunk_test.clear()
        else:
            self.train_tokens += added
            if len(self._chunk_train) >= RAW_FLUSH_TOKENS:
                np.asarray(self._chunk_train, dtype=np.uint32).tofile(self._raw_train_fh)
                self._chunk_train.clear()
            if self.reuse_ngram_path is None and self.train_docs % bml.PRUNE_EVERY_DOCS == 0:
                if len(self.id_bi) > MAX_BIGRAM_ENTRIES:
                    self.id_bi = Counter({k: v for k, v in self.id_bi.items() if v > 1})
                if len(self.id_tri) > MAX_TRIGRAM_ENTRIES:
                    self.id_tri = Counter({k: v for k, v in self.id_tri.items() if v > 1})
                if len(self.id_quad) > MAX_FOURGRAM_ENTRIES:
                    kept: dict[int, int] = {}
                    for k, v in self.id_quad.items():
                        if v > 1:
                            kept[k] = v
                        else:
                            self.pruned_q1 += 1
                    self.id_quad = Counter(kept)

    def _remap_raw_file(self, path: Path, count: int, remap: np.ndarray) -> np.ndarray:
        if count <= 0 or not path.is_file() or path.stat().st_size == 0:
            path.unlink(missing_ok=True)
            return np.array([BOS], dtype=np.uint16)
        raw_mm = np.memmap(path, dtype=np.uint32, mode="r", shape=(count,))
        out = np.empty(count, dtype=np.uint16)
        for st in range(0, count, REMAP_CHUNK_TOKENS):
            en = min(count, st + REMAP_CHUNK_TOKENS)
            out[st:en] = remap[raw_mm[st:en]]
        del raw_mm
        path.unlink(missing_ok=True)
        return out

    def finalize(self, packs_dir: Path, push_remote: str | None = None, keep_arrays: bool = False) -> dict:
        started = time.time()
        self.close_raw()
        ngram_out = self.work_dir / f"{self.lang}.ngram"
        if self.reuse_ngram_path is not None:
            shutil.copyfile(self.reuse_ngram_path, ngram_out)
        else:
            n1 = self.pruned_q1
            n2 = n3 = n4 = 0
            for c in self.id_quad.values():
                if c == 1:
                    n1 += 1
                elif c == 2:
                    n2 += 1
                elif c == 3:
                    n3 += 1
                else:
                    n4 += 1

            large = self.train_tokens >= 100_000_000
            bml.write_cng3_v5(
                ngram_out, self.lex_entries, self.lex_pool,
                self.uni, self.id_bi, self.id_tri, self.id_quad,
                min_bigram=5 if large else 3,
                min_trigram=6 if large else 4,
                min_fourgram=6 if large else 4,
                prune=150.0 if large else 120.0,
                bits=6,
                quad_coc=(n1, n2, n3, n4),
            )
            self.id_bi.clear()
            self.id_tri.clear()
            self.id_quad.clear()

        if self.lang == "ja":
            conn_file = packs_dir / "cache" / "ja" / "connection_single_column.txt"
            if conn_file.is_file() and not (self.work_dir / "ja.conn").is_file():
                _, _, pair_pos, default_kata_pos = bja.load_mozc_dictionaries(packs_dir / "cache" / "ja")
                bja.build_ccon_v1(conn_file, self.lex_path, pair_pos, default_kata_pos, self.work_dir / "ja.conn")
        if self.lang == "hi" and self.mined_hi:
            hi_uni = {self.spellings[i]: self.uni[i] for i in range(self.lex_entries) if self.uni[i] > 0}
            hpm.build_hindi_pair_model(
                self.work_dir / "hi.pair", Counter(hi_uni),
                mined_pairs=Counter(dict(self.mined_hi.most_common(800))), max_words=18000,
            )

        lm_words, lm_map = build_lm_vocab(self.uni, self.spellings, self.lang, self.specials)
        n_specials = self.n_specials
        remap = np.full(self.lex_entries + n_specials, UNKNOWN, dtype=np.uint16)
        remap[self.start_id] = BOS
        remap[self.unk_id] = UNKNOWN
        if self.morph_unk:
            for bucket in range(3, n_specials):
                remap[self.lex_entries + 1 + (bucket - 2)] = bucket
        for wid in range(self.lex_entries):
            raw_word = self.spellings[wid]
            tok = bml.lowercase_token(raw_word, self.lang) if self.is_alpha else raw_word
            mapped = lm_map.get(tok)
            if mapped is not None:
                remap[wid] = mapped
            elif self.morph_unk:
                remap[wid] = self._classify_unk(raw_word, False)

        train_arr = self._remap_raw_file(self._raw_train_path, self.train_tokens, remap)
        test_arr = self._remap_raw_file(self._raw_test_path, self.test_tokens, remap)

        val_cut = max(34, int(len(train_arr) * 0.99))
        chat_parts: list[np.ndarray] = []
        chat_count = 0
        bos_idx = np.flatnonzero(train_arr[:val_cut] == BOS)
        for i in range(len(bos_idx)):
            st = int(bos_idx[i])
            en = int(bos_idx[i + 1]) if i + 1 < len(bos_idx) else val_cut
            sent = train_arr[st + 1 : en]
            if is_conversational_sentence(sent.tolist(), UNKNOWN, n_specials, len(lm_words)):
                chat_parts.append(train_arr[st:en])
                chat_count += en - st
                if chat_count >= DEFAULT_CHAT_TOKENS:
                    break
        chat_arr = np.concatenate(chat_parts) if chat_parts else np.array([BOS], dtype=np.uint16)

        vocab_txt = self.work_dir / "vocab.txt"
        vocab_txt.write_text("\n".join(lm_words) + "\n", encoding="utf-8")
        pack_cvoc(vocab_txt, self.work_dir / f"{self.lang}.cvoc", n_specials=n_specials)
        np.save(self.work_dir / "train.npy", train_arr)
        np.save(self.work_dir / "conversational.npy", chat_arr)
        np.save(self.work_dir / "test.npy", test_arr)
        shutil.copyfile(self.lex_path, self.work_dir / f"{self.lang}.lexicon")

        hp = adaptive_256x4_hparams(int(len(train_arr)))
        cfg = {
            "lang": self.lang,
            "vocab": len(lm_words),
            "dim": 256,
            "layers": 4,
            "heads": 8,
            "mlp": 1024,
            "context": 16,
            "dropout": hp["dropout"],
            "weight_decay": hp["weight_decay"],
            "window": 32,
            "batch": 256,
            "steps": hp["base_steps"],
            "chat_steps": hp["chat_steps"],
            "lr": hp["lr"],
            "chat_lr": 4.0e-4,
            "warmup": min(1000, hp["base_steps"] // 15),
            "end_token": True,
            "morph_unk": self.morph_unk,
            "n_specials": n_specials,
            "seed": 1,
        }
        (self.work_dir / "config.json").write_text(json.dumps(cfg, indent=1) + "\n", encoding="utf-8")
        oov = round(float(((test_arr == UNKNOWN) | ((n_specials > 3) & (test_arr >= 2) & (test_arr < n_specials))).mean()), 4)
        meta = {
            "lang": self.lang,
            "train_docs": self.train_docs,
            "test_docs": self.test_docs,
            "train_tokens": int(len(train_arr)),
            "chat_tokens": int(len(chat_arr)),
            "test_tokens": int(len(test_arr)),
            "vocab": len(lm_words),
            "n_specials": n_specials,
            "specials": self.specials,
            "oov_rate": oov,
            "base_steps": hp["base_steps"],
            "chat_steps": hp["chat_steps"],
            "ngram_bytes": ngram_out.stat().st_size,
            "sources": self.sources,
            "finalize_seconds": round(time.time() - started, 1),
        }
        (self.work_dir / "prepare_meta.json").write_text(json.dumps(meta, indent=1) + "\n", encoding="utf-8")
        (self.work_dir / "READY").write_text("ok\n", encoding="utf-8")
        log(f"[{self.lang}] READY: train={len(train_arr):,} chat={len(chat_arr):,} test={len(test_arr):,} oov={oov:.1%} steps={hp['base_steps']}+{hp['chat_steps']}")
        del train_arr, test_arr, chat_arr
        if push_remote:
            push_language_to_remote(self.work_dir, push_remote, keep_arrays=keep_arrays)
        return meta


_WORKER_STATE: dict = {}


def _init_seg_worker(lang: str, cache_dir: str, spellings: list[str], freqs: list[int]) -> None:
    cache = Path(cache_dir)
    if lang in ("zh-Hans", "zh-Hant"):
        ctx = mlm._build_zh_ctx(lang, cache, spellings, freqs)
    elif lang == "ja":
        ctx = mlm._build_ja_ctx(cache)
    elif lang == "th":
        ctx = mlm._build_th_ctx(spellings, freqs)
    else:
        ctx = None
    _WORKER_STATE["lang"] = lang
    _WORKER_STATE["ctx"] = ctx


def _seg_worker(text: str) -> tuple[list[list[str]], int]:
    return mlm.iter_doc_sentences(text, _WORKER_STATE["lang"], _WORKER_STATE["ctx"])


def fineweb_100bt_shard_relpath(shard_idx: int) -> str:
    return f"sample/100BT/{shard_idx // 10:03d}_{shard_idx % 10:05d}.parquet"


def prepare_english_regional(
    packs_dir: Path, work_dir: Path, tmp_dir: Path, targets: list[str],
    push_remote: str | None = None, keep_arrays: bool = False, max_shards: int = 22,
    reuse_ngrams_dir: Path | None = None,
) -> None:
    import pyarrow.parquet as pq

    accs = {
        lang: PackAccumulator(
            lang, packs_dir, work_dir, token_target_for(lang),
            reuse_ngram_path=(reuse_ngrams_dir / lang / f"{lang}.ngram") if reuse_ngrams_dir else None,
        )
        for lang in targets
    }
    finalized: set[str] = set()
    try:
        for shard_idx in range(max_shards):
            if all(acc.is_full() for acc in accs.values()):
                break
            wait_if_ci_or_nightly(work_dir)
            rel = fineweb_100bt_shard_relpath(shard_idx)
            url = f"{FINEWEB_BASE}/{rel}"
            local = (tmp_dir / "en_regional") / f"fw_en_{shard_idx:05d}.parquet"
            try:
                log(f"[en-regional] downloading {rel}")
                sha = download_parquet_with_sha(url, local)
                for acc in accs.values():
                    if not acc.is_full():
                        acc.sources.append({"dataset": "HuggingFaceFW/fineweb", "rev": FINEWEB_REV, "path": rel, "sha256": sha})
                pf = pq.ParquetFile(local)
                for b_idx, batch in enumerate(pf.iter_batches(batch_size=BATCH_ROWS, columns=["text", "url", "language_score"])):
                    if b_idx and b_idx % 30 == 0:
                        wait_if_ci_or_nightly(work_dir)
                    for text, doc_url, score in zip(
                        batch.column(0).to_pylist(), batch.column(1).to_pylist(), batch.column(2).to_pylist()
                    ):
                        if not text or (score is not None and score < 0.85):
                            continue
                        region = match_english_region(doc_url)
                        if region is None or region not in accs:
                            continue
                        acc = accs[region]
                        if acc.is_full():
                            continue
                        is_test = stable_is_test(doc_url or text[:120])
                        if (is_test and not acc.needs_test()) or (not is_test and not acc.needs_train()):
                            continue
                        acc.add_sentences(bml.tokenize_sentences(text, region), 1, is_test=is_test)
                log(
                    "[en-regional] after " + rel + ": "
                    + ", ".join(f"{k}={a.train_tokens/1e6:.1f}M/{a.test_tokens/1e6:.1f}M" for k, a in accs.items())
                )
            finally:
                local.unlink(missing_ok=True)
            for lang, acc in accs.items():
                if acc.is_full() and lang not in finalized:
                    acc.finalize(packs_dir, push_remote=push_remote, keep_arrays=keep_arrays)
                    finalized.add(lang)
    finally:
        for acc in accs.values():
            acc.close_raw()
    for lang, acc in accs.items():
        if lang in finalized:
            continue
        if acc.train_tokens > 0:
            acc.finalize(packs_dir, push_remote=push_remote, keep_arrays=keep_arrays)
        else:
            (acc.work_dir / "PREPARE_FAILED").write_text("no documents matched\n", encoding="utf-8")
            push_failure_marker(acc.work_dir, push_remote)


def prepare_french_split(
    packs_dir: Path, work_dir: Path, tmp_dir: Path, targets: list[str],
    push_remote: str | None = None, keep_arrays: bool = False, max_shards: int = 6,
    reuse_ngrams_dir: Path | None = None,
) -> None:
    import pyarrow.parquet as pq

    accs = {
        lang: PackAccumulator(
            lang, packs_dir, work_dir, token_target_for(lang),
            reuse_ngram_path=(reuse_ngrams_dir / lang / f"{lang}.ngram") if reuse_ngrams_dir else None,
        )
        for lang in targets
    }
    finalized: set[str] = set()
    try:
        shards = list_fineweb2_shards("fra_Latn")[:max_shards]
        for shard_path in shards:
            if all(acc.is_full() for acc in accs.values()):
                break
            wait_if_ci_or_nightly(work_dir)
            url = f"{FINEWEB2_BASE}/{shard_path}"
            local = tmp_dir / Path(shard_path).name
            try:
                log(f"[fr-split] downloading {shard_path}")
                sha = download_parquet_with_sha(url, local)
                for acc in accs.values():
                    if not acc.is_full():
                        acc.sources.append({"dataset": "HuggingFaceFW/fineweb-2", "rev": FINEWEB2_REV, "path": shard_path, "sha256": sha})
                pf = pq.ParquetFile(local)
                for b_idx, batch in enumerate(pf.iter_batches(batch_size=BATCH_ROWS, columns=["text", "url", "language_score"])):
                    if b_idx and b_idx % 30 == 0:
                        wait_if_ci_or_nightly(work_dir)
                    for text, doc_url, score in zip(
                        batch.column(0).to_pylist(), batch.column(1).to_pylist(), batch.column(2).to_pylist()
                    ):
                        if not text or (score is not None and score < 0.80):
                            continue
                        lang = "fr-CA" if url_tld(doc_url) == "ca" else "fr-FR"
                        acc = accs.get(lang)
                        if acc is None or acc.is_full():
                            continue
                        is_test = stable_is_test(doc_url or text[:120])
                        if (is_test and not acc.needs_test()) or (not is_test and not acc.needs_train()):
                            continue
                        acc.add_sentences(bml.tokenize_sentences(text, lang), 1, is_test=is_test)
                log(
                    "[fr-split] after " + Path(shard_path).name + ": "
                    + ", ".join(f"{k}={a.train_tokens/1e6:.1f}M/{a.test_tokens/1e6:.1f}M" for k, a in accs.items())
                )
            finally:
                local.unlink(missing_ok=True)
            for lang, acc in accs.items():
                if acc.is_full() and lang not in finalized:
                    acc.finalize(packs_dir, push_remote=push_remote, keep_arrays=keep_arrays)
                    finalized.add(lang)
    finally:
        for acc in accs.values():
            acc.close_raw()
    for lang, acc in accs.items():
        if lang not in finalized:
            if acc.train_tokens > 0:
                acc.finalize(packs_dir, push_remote=push_remote, keep_arrays=keep_arrays)
            else:
                (acc.work_dir / "PREPARE_FAILED").write_text("no documents matched\n", encoding="utf-8")
                push_failure_marker(acc.work_dir, push_remote)


def prepare_single_fineweb2(
    lang: str, packs_dir: Path, work_dir: Path, tmp_dir: Path, workers: int,
    push_remote: str | None = None, keep_arrays: bool = False,
    reuse_ngrams_dir: Path | None = None,
) -> None:
    import pyarrow.parquet as pq

    if (work_dir / lang / "READY").is_file():
        log(f"[{lang}] already READY, skipping")
        return
    reuse_ngram_path = (reuse_ngrams_dir / lang / f"{lang}.ngram") if reuse_ngrams_dir else None
    acc = PackAccumulator(lang, packs_dir, work_dir, token_target_for(lang), reuse_ngram_path=reuse_ngram_path)
    subsets = FINEWEB2_SUBSETS[lang]
    use_pool = lang in DP_SEGMENTED_LANGS and workers > 1
    ctx = None
    pool = None
    try:
        if lang in DP_SEGMENTED_LANGS:
            if use_pool:
                pool = Pool(
                    processes=workers,
                    initializer=_init_seg_worker,
                    initargs=(lang, str(packs_dir / "cache"), acc.spellings, acc.freqs),
                )
            else:
                _init_seg_worker(lang, str(packs_dir / "cache"), acc.spellings, acc.freqs)
                ctx = _WORKER_STATE["ctx"]

        for subset in subsets:
            if acc.is_full():
                break
            for shard_path in list_fineweb2_shards(subset):
                if acc.is_full():
                    break
                wait_if_ci_or_nightly(work_dir)
                url = f"{FINEWEB2_BASE}/{shard_path}"
                local = tmp_dir / f"{subset}_{Path(shard_path).name}"
                try:
                    log(f"[{lang}] downloading {shard_path}")
                    sha = download_parquet_with_sha(url, local)
                    acc.sources.append({"dataset": "HuggingFaceFW/fineweb-2", "rev": FINEWEB2_REV, "path": shard_path, "sha256": sha})
                    pf = pq.ParquetFile(local)
                    for b_idx, batch in enumerate(pf.iter_batches(batch_size=BATCH_ROWS, columns=["text", "url", "language_score"])):
                        if b_idx and b_idx % 30 == 0:
                            wait_if_ci_or_nightly(work_dir)
                        pending_texts: list[str] = []
                        pending_flags: list[bool] = []
                        for text, doc_url, score in zip(
                            batch.column(0).to_pylist(), batch.column(1).to_pylist(), batch.column(2).to_pylist()
                        ):
                            if not text or (score is not None and score < 0.75):
                                continue
                            is_test = stable_is_test(doc_url or text[:120])
                            if (is_test and not acc.needs_test()) or (not is_test and not acc.needs_train()):
                                continue
                            pending_texts.append(text)
                            pending_flags.append(is_test)
                        if not pending_texts:
                            continue
                        if lang in DP_SEGMENTED_LANGS:
                            results = pool.map(_seg_worker, pending_texts, chunksize=64) if pool else [
                                mlm.iter_doc_sentences(t, lang, ctx) for t in pending_texts
                            ]
                            for (sents, weight), is_test in zip(results, pending_flags):
                                acc.add_sentences(sents, weight, is_test=is_test)
                        else:
                            for text, is_test in zip(pending_texts, pending_flags):
                                sents, _ = mlm.iter_doc_sentences(text, lang, None)
                                acc.add_sentences(sents, 1, is_test=is_test, raw_text=text if lang == "hi" else None)
                        if acc.is_full():
                            break
                    log(f"[{lang}] after {Path(shard_path).name}: train={acc.train_tokens/1e6:.1f}M test={acc.test_tokens/1e6:.1f}M")
                finally:
                    local.unlink(missing_ok=True)
    finally:
        acc.close_raw()
        if pool is not None:
            pool.close()
            pool.join()
    if acc.train_tokens > 0:
        acc.finalize(packs_dir, push_remote=push_remote, keep_arrays=keep_arrays)
    else:
        (acc.work_dir / "PREPARE_FAILED").write_text("no documents extracted\n", encoding="utf-8")
        push_failure_marker(acc.work_dir, push_remote)


def run_prepare_all(
    packs_dir: Path, work_dir: Path, langs: list[str], workers: int = 2,
    push_remote: str | None = None, keep_arrays: bool = False, tmp_dir: Path | None = None,
    reuse_ngrams_dir: Path | None = None,
) -> None:
    tmp_dir = tmp_dir or (work_dir / "_tmp_dl")
    work_dir.mkdir(parents=True, exist_ok=True)
    en_targets = [lang for lang in langs if lang in ENGLISH_REGIONAL_TLDS and not (work_dir / lang / "READY").is_file()]
    if en_targets:
        try:
            prepare_english_regional(
                packs_dir, work_dir, tmp_dir, en_targets,
                push_remote=push_remote, keep_arrays=keep_arrays, reuse_ngrams_dir=reuse_ngrams_dir,
            )
        except Exception as exc:
            log(f"[en-regional] FAILED: {exc}")
            for lang in en_targets:
                if not (work_dir / lang / "READY").is_file():
                    (work_dir / lang).mkdir(parents=True, exist_ok=True)
                    (work_dir / lang / "PREPARE_FAILED").write_text(f"{exc}\n", encoding="utf-8")
                    push_failure_marker(work_dir / lang, push_remote)

    fr_targets = [lang for lang in langs if lang in ("fr-CA", "fr-FR") and not (work_dir / lang / "READY").is_file()]
    if fr_targets:
        try:
            prepare_french_split(
                packs_dir, work_dir, tmp_dir, fr_targets,
                push_remote=push_remote, keep_arrays=keep_arrays, reuse_ngrams_dir=reuse_ngrams_dir,
            )
        except Exception as exc:
            log(f"[fr-split] FAILED: {exc}")
            for lang in fr_targets:
                if not (work_dir / lang / "READY").is_file():
                    (work_dir / lang).mkdir(parents=True, exist_ok=True)
                    (work_dir / lang / "PREPARE_FAILED").write_text(f"{exc}\n", encoding="utf-8")
                    push_failure_marker(work_dir / lang, push_remote)

    for lang in langs:
        if lang in ENGLISH_REGIONAL_TLDS or lang in ("fr-CA", "fr-FR"):
            continue
        if (work_dir / lang / "READY").is_file():
            continue
        try:
            prepare_single_fineweb2(
                lang, packs_dir, work_dir, tmp_dir, workers,
                push_remote=push_remote, keep_arrays=keep_arrays, reuse_ngrams_dir=reuse_ngrams_dir,
            )
        except Exception as exc:
            if not (work_dir / lang / "READY").is_file():
                log(f"[{lang}] PREPARE FAILED: {exc}")
                (work_dir / lang).mkdir(parents=True, exist_ok=True)
                (work_dir / lang / "PREPARE_FAILED").write_text(f"{exc}\n", encoding="utf-8")
                push_failure_marker(work_dir / lang, push_remote)
            else:
                log(f"[{lang}] READY locally; remote push deferred: {exc}")
    shutil.rmtree(tmp_dir, ignore_errors=True)
    log("prepare-all completed")


def _sample_batch(src: np.ndarray, window: int, bsz: int, rng: np.random.Generator, device: torch.device) -> torch.Tensor:
    hi = max(1, len(src) - window - 1)
    starts = rng.integers(0, hi, size=bsz)
    out = np.empty((bsz, window + 1), dtype=np.int64)
    for i, st in enumerate(starts):
        out[i] = src[st : st + window + 1]
    return torch.from_numpy(out).to(device, non_blocking=True)


def _eval_val_loss(model: ContextLM, batches: list[torch.Tensor], n_specials: int, amp: bool) -> float:
    model.eval()
    tot_loss = 0.0
    tot_n = 0
    with torch.no_grad(), torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
        for batch in batches:
            vi, vt = batch[:, :-1], batch[:, 1:]
            hidden = model.hidden(vi)
            words = vt >= n_specials
            if words.any():
                wl = model.logits(hidden[words]).float()
                wl[:, :n_specials] = -1e9
                tot_loss += float(F.cross_entropy(wl, vt[words], reduction="sum"))
                tot_n += int(words.sum())
            ends = vt == BOS
            if ends.any():
                el = model.logits(hidden[ends]).float()
                if n_specials > 3:
                    el[:, PAD] = -1e9
                    el[:, 2:n_specials] = -1e9
                tot_loss += float(F.cross_entropy(el, vt[ends], reduction="sum"))
                tot_n += int(ends.sum())
    model.train()
    return tot_loss / max(tot_n, 1)


def _eval_test_256x4(lang: str, model: ContextLM, lang_work: Path, n_specials: int, device: torch.device, max_words: int = 8000) -> dict:
    test_arr = np.load(lang_work / "test.npy")
    lm_words = (lang_work / "vocab.txt").read_text(encoding="utf-8").split("\n")
    vocab_size = model.embed.num_embeddings
    ng = bs.NGram(lang_work / f"{lang}.ngram", lang_work / f"{lang}.lexicon")
    is_alpha = lang in bml.LANG_SCRIPT
    if is_alpha:
        ng_ids, _, _, _, _ = mlm.read_cvlx_vocab_info(lang_work / f"{lang}.lexicon", lang)
        ng.ids = ng_ids

    c_lm_ids, c_ng_ids = [], []
    for wid in range(n_specials, min(len(lm_words), vocab_size)):
        w = lm_words[wid]
        if not w:
            continue
        ng_id = ng.ids.get(w)
        if ng_id is None and is_alpha:
            ng_id = ng.ids.get(bml.lowercase_token(w, lang))
        if ng_id is not None:
            c_lm_ids.append(wid)
            c_ng_ids.append(ng_id)
    if not c_lm_ids:
        return {"lang": lang, "words": 0, "pass": False}
    c_lm_arr = np.array(c_lm_ids, dtype=np.int64)
    c_ng_arr = np.array(c_ng_ids, dtype=np.int64)
    lm_to_c = {int(wid): idx for idx, wid in enumerate(c_lm_ids)}

    jobs: list[tuple[list[int], list[str], int]] = []
    ctx_ids: list[int] = [BOS]
    ctx_words: list[str] = []
    for tok in test_arr.tolist():
        if tok == BOS:
            ctx_ids, ctx_words = [BOS], []
            continue
        target_c = lm_to_c.get(tok)
        if target_c is not None:
            jobs.append((ctx_ids[-16:], ctx_words[-3:], target_c))
            if len(jobs) >= max_words:
                break
        ctx_ids.append(tok)
        ctx_words.append(lm_words[tok] if tok >= n_specials else "<unk>")
    if not jobs:
        return {"lang": lang, "words": 0, "pass": False}

    def ng_vec(words_ctx: list[str]) -> np.ndarray:
        z, f_id, s_id = ng.context(words_ctx)
        vec = ng.kn_uni.copy()
        b_lo, b_hi = ng.bi_start[s_id], ng.bi_start[s_id + 1]
        if b_lo < b_hi:
            vec += ng.bo1_book[ng.uni_bo[s_id]]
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
            logits[:, :n_specials] = -1e9
            nn_lp = torch.log_softmax(logits, dim=-1).cpu().numpy()
            for row, (_, cwords, tgt) in enumerate(chunk):
                ours = nn_lp[row][c_lm_arr]
                ngv = ng_vec(cwords)
                blend = (1.0 - mlm.BLEND_WEIGHT) * ngv + mlm.BLEND_WEIGHT * np.maximum(ours, mlm.FLOOR)
                for name, vec in (("cng3", ngv), ("neural", ours), ("blend", blend)):
                    m = float(vec.max())
                    lse = m + math.log(float(np.exp(vec - m).sum()))
                    tallies[name][0] += float(vec[tgt]) - lse
                    rank = int((vec > vec[tgt]).sum())
                    tallies[name][1] += int(rank == 0)
                    tallies[name][2] += int(rank < 3)
    n = len(jobs)
    res = {"lang": lang, "words": n, "shared_vocab": len(c_lm_ids)}
    for name, (lp_sum, t1, t3) in tallies.items():
        res[f"{name}_ppl"] = round(math.exp(-lp_sum / n), 1)
        res[f"{name}_top1"] = round(100.0 * t1 / n, 2)
        res[f"{name}_top3"] = round(100.0 * t3 / n, 2)
    res["pass"] = (res["blend_ppl"] < res["cng3_ppl"]) and (res["blend_top3"] >= res["cng3_top3"])
    return res


def train_one_256x4(lang: str, work_dir: Path, out_dir: Path, device: torch.device) -> dict:
    lang_work = work_dir / lang
    cfg = json.loads((lang_work / "config.json").read_text(encoding="utf-8"))
    run_dir = out_dir / lang
    run_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = run_dir / "best.pt"
    eval_path = run_dir / "eval.json"
    if eval_path.is_file() and ckpt_path.is_file():
        log(f"[{lang}] cached 256x4 training + eval, skipping")
        return json.loads(eval_path.read_text(encoding="utf-8"))

    n_spec = int(cfg["n_specials"])
    arr = np.load(lang_work / "train.npy")
    chat_arr = np.load(lang_work / "conversational.npy")
    cut = max(cfg["window"] + 2, int(len(arr) * 0.99))
    tr_arr, va_arr = arr[:cut], arr[cut:]
    if len(va_arr) <= cfg["window"] + 1:
        va_arr = tr_arr[-min(len(tr_arr), 16384) :]
    chat_cut = max(cfg["window"] + 2, int(len(chat_arr) * 0.98)) if len(chat_arr) > 256 else len(chat_arr)
    tr_chat, va_chat = chat_arr[:chat_cut], chat_arr[chat_cut:]
    has_chat = len(tr_chat) > cfg["window"] + 16 and len(va_chat) > cfg["window"] + 16

    rng = np.random.default_rng(cfg["seed"])
    torch.manual_seed(cfg["seed"])
    model = ContextLM(
        vocab=cfg["vocab"], dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"],
        mlp=cfg["mlp"], context=cfg["context"], dropout=cfg["dropout"], n_specials=n_spec,
    ).to(device)
    amp = device.type == "cuda"
    val_gen = [_sample_batch(va_arr, cfg["window"], cfg["batch"], rng, device) for _ in range(30)]
    val_chat = [_sample_batch(va_chat, cfg["window"], cfg["batch"], rng, device) for _ in range(20)] if has_chat else []

    decay = [p for _, p in model.named_parameters() if p.dim() >= 2]
    no_decay = [p for _, p in model.named_parameters() if p.dim() < 2]
    opt = torch.optim.AdamW(
        [{"params": decay, "weight_decay": cfg["weight_decay"]}, {"params": no_decay, "weight_decay": 0.0}],
        lr=cfg["lr"], betas=(0.9, 0.98),
    )
    started = time.time()
    best_base_val = float("inf")
    base_state = None
    eval_every = max(1000, cfg["steps"] // 10)
    log(f"[{lang}] training 256x4 base ({cfg['steps']} steps, vocab={cfg['vocab']}, specials={n_spec}, chat={has_chat})")

    for step in range(cfg["steps"]):
        if step < cfg["warmup"]:
            lr = cfg["lr"] * (step + 1) / max(1, cfg["warmup"])
        else:
            prog = (step - cfg["warmup"]) / max(1, cfg["steps"] - cfg["warmup"])
            lr = cfg["lr"] * (0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * min(prog, 1.0))))
        for grp in opt.param_groups:
            grp["lr"] = lr
        batch = _sample_batch(tr_arr, cfg["window"], cfg["batch"], rng, device)
        vi, vt = batch[:, :-1], batch[:, 1:]
        keep = (vt >= n_spec) | (vt == BOS)
        with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
            loss = F.cross_entropy(model.logits(model.hidden(vi)[keep]).float(), vt[keep])
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        opt.step()
        if (step + 1) % eval_every == 0 or (step + 1) == cfg["steps"]:
            vloss = _eval_val_loss(model, val_gen, n_spec, amp)
            if vloss < best_base_val:
                best_base_val = vloss
                base_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}

    assert base_state is not None
    best_tau = 0.0
    best_state = base_state
    if has_chat and cfg.get("chat_steps", 0) > 0:
        model.load_state_dict({k: v.to(device) for k, v in base_state.items()})
        chat_opt = torch.optim.AdamW(
            [{"params": decay, "weight_decay": cfg["weight_decay"]}, {"params": no_decay, "weight_decay": 0.0}],
            lr=cfg.get("chat_lr", 4.0e-4), betas=(0.9, 0.98),
        )
        n_chat = int(cfg["batch"] * 0.7)
        n_gen = cfg["batch"] - n_chat
        for _ in range(cfg["chat_steps"]):
            bc = _sample_batch(tr_chat, cfg["window"], n_chat, rng, device)
            bg = _sample_batch(tr_arr, cfg["window"], n_gen, rng, device)
            batch = torch.cat([bc, bg], dim=0)
            vi, vt = batch[:, :-1], batch[:, 1:]
            keep = (vt >= n_spec) | (vt == BOS)
            with torch.autocast(device_type="cuda", dtype=torch.bfloat16, enabled=amp):
                loss = F.cross_entropy(model.logits(model.hidden(vi)[keep]).float(), vt[keep])
            chat_opt.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            chat_opt.step()
        chat_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}
        best_mix = float("inf")
        for tau in WISEFT_TAUS:
            blended = {k: (1.0 - tau) * base_state[k] + tau * chat_state[k] for k in base_state}
            model.load_state_dict({k: v.to(device) for k, v in blended.items()})
            mix = 0.5 * _eval_val_loss(model, val_gen, n_spec, amp) + 0.5 * _eval_val_loss(model, val_chat, n_spec, amp)
            if mix < best_mix:
                best_mix = mix
                best_tau = tau
                best_state = blended

    torch.save({"model": best_state, "config": cfg, "wiseft_tau": best_tau}, ckpt_path)
    model.load_state_dict({k: v.to(device) for k, v in best_state.items()})
    shutil.copyfile(lang_work / "vocab.txt", run_dir / "vocab.txt")
    eval_res = _eval_test_256x4(lang, model, lang_work, n_spec, device)
    eval_res["train_seconds"] = round(time.time() - started, 1)
    eval_res["best_base_val_ppl"] = round(math.exp(best_base_val), 1)
    eval_res["wiseft_tau"] = best_tau
    eval_res["dim"] = cfg["dim"]
    eval_res["layers"] = cfg["layers"]
    eval_res["steps"] = cfg["steps"]
    eval_res["chat_steps"] = cfg.get("chat_steps", 0)
    eval_path.write_text(json.dumps(eval_res, indent=1) + "\n", encoding="utf-8")
    log(f"[{lang}] done ({eval_res['train_seconds']}s, tau={best_tau}): {json.dumps(eval_res)}")
    return eval_res


def run_train_all(work_dir: Path, out_dir: Path, langs: list[str] | None = None, device_name: str | None = None) -> None:
    device = torch.device(device_name or ("cuda" if torch.cuda.is_available() else "cpu"))
    targets = langs or PRIORITY_PACKS
    out_dir.mkdir(parents=True, exist_ok=True)
    results: list[dict] = []
    for lang in targets:
        lang_work = work_dir / lang
        ready = lang_work / "READY"
        failed = lang_work / "PREPARE_FAILED"
        waited = 0
        while not ready.is_file() and not failed.is_file():
            if waited == 0:
                log(f"[{lang}] waiting for prepare-all READY sentinel...")
            time.sleep(15)
            waited += 15
        if failed.is_file():
            log(f"[{lang}] skipping (PREPARE_FAILED present)")
            continue
        results.append(train_one_256x4(lang, work_dir, out_dir, device))
        (out_dir / "multilang_256x4_eval_summary.json").write_text(
            json.dumps(results, indent=1) + "\n", encoding="utf-8"
        )
    log(f"256x4 train-all completed: {len(results)} languages evaluated")


def export_one_256x4(lang: str, work_dir: Path, runs_dir: Path, packs_dir: Path, dist_dir: Path, precision: str) -> dict:
    from .lm_export import convert, package_size

    pack_dir = packs_dir / lang
    lang_work = work_dir / lang
    eval_file = runs_dir / lang / "eval.json"
    ckpt_file = runs_dir / lang / "best.pt"
    cvoc_src = lang_work / f"{lang}.cvoc"
    if not (eval_file.is_file() and ckpt_file.is_file() and cvoc_src.is_file()):
        raise FileNotFoundError(f"[{lang}] missing trained artifacts in {runs_dir / lang}")
    for ext in (".ngram", ".conn", ".pair"):
        cand = lang_work / f"{lang}{ext}"
        if cand.is_file():
            shutil.copyfile(cand, pack_dir / f"{lang}{ext}")

    eval_res = json.loads(eval_file.read_text(encoding="utf-8"))
    has_neural = False
    note: dict = {}
    if eval_res.get("pass"):
        state = torch.load(ckpt_file, map_location="cpu", weights_only=False)
        cfg = state["config"]
        n_spec = int(cfg["n_specials"])
        model = ContextLM(
            vocab=cfg["vocab"], dim=cfg["dim"], layers=cfg["layers"], heads=cfg["heads"],
            mlp=cfg["mlp"], context=cfg["context"], n_specials=n_spec,
        )
        model.load_state_dict(state["model"])
        model.eval()
        tmp_dir = work_dir / "_export_tmp" / lang
        shutil.rmtree(tmp_dir, ignore_errors=True)
        tmp_dir.mkdir(parents=True, exist_ok=True)
        mlmodel = convert(model, precision, end_token=True)
        pkg_path = tmp_dir / f"{lang}.mlpackage"
        mlmodel.save(str(pkg_path))
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg_path), str(tmp_dir)], check=True, stdout=subprocess.DEVNULL)
        out_archive = pack_dir / f"{lang}.mlmodelc.pack"
        bml.pack_cmlc_archive(tmp_dir / f"{lang}.mlmodelc", out_archive)
        shutil.copyfile(cvoc_src, pack_dir / f"{lang}.cvoc")
        note["mlmodelc_pack_kb"] = out_archive.stat().st_size // 1024
        note["mlmodelc_pack_sha256"] = sha256_file(out_archive)
        note["cvoc_kb"] = (pack_dir / f"{lang}.cvoc").stat().st_size // 1024
        note["cvoc_sha256"] = sha256_file(pack_dir / f"{lang}.cvoc")
        note["mlpackage_mb"] = round(package_size(pkg_path) / 1e6, 2)
        shutil.rmtree(tmp_dir, ignore_errors=True)
        has_neural = True
    else:
        for ext in (".mlmodelc.pack", ".cvoc"):
            (pack_dir / f"{lang}{ext}").unlink(missing_ok=True)

    bml.write_ba_manifest(pack_dir / f"{lang}-manifest.json", lang, pack_dir)
    dist_dir.mkdir(parents=True, exist_ok=True)
    aar_path = dist_dir / f"lang-{lang.lower()}.aar"
    aar_path.unlink(missing_ok=True)
    subprocess.run(
        ["xcrun", "ba-package", "package", f"{lang}-manifest.json", "--output-path", str(aar_path.resolve())],
        cwd=str(pack_dir.resolve()), check=True,
    )
    info = {
        "lang": lang,
        "precision": precision,
        "neural": has_neural,
        "aar_kb": aar_path.stat().st_size // 1024,
        "aar_sha256": sha256_file(aar_path),
        "checkpoint_sha256": sha256_file(ckpt_file),
    }
    lex_path = pack_dir / f"{lang}.lexicon"
    if lex_path.is_file():
        info["lexicon_sha256"] = sha256_file(lex_path)
    ngram_path = pack_dir / f"{lang}.ngram"
    if ngram_path.is_file():
        info["ngram_sha256"] = sha256_file(ngram_path)
    info |= note
    log(f"[{lang}] packaged {aar_path.name}: {json.dumps(info)}")
    return info


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare-all")
    p.add_argument("--packs-dir", required=True, type=Path)
    p.add_argument("--work-dir", required=True, type=Path)
    p.add_argument("--langs", nargs="*", default=PRIORITY_PACKS)
    p.add_argument("--workers", type=int, default=2)
    p.add_argument("--push-remote")
    p.add_argument("--keep-local-arrays", action="store_true")
    p.add_argument("--tmp-dir", type=Path)
    p.add_argument("--reuse-ngrams-dir", type=Path, default=None)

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
    e.add_argument("--langs", nargs="*", default=PRIORITY_PACKS)
    e.add_argument("--precision", choices=("fp16", "int8"), default="fp16")

    s = sub.add_parser("sync-remote")
    s.add_argument("--work-dir", required=True, type=Path)
    s.add_argument("--remote", required=True, type=str)
    s.add_argument("--langs", nargs="*", default=None)
    s.add_argument("--keep-local-arrays", action="store_true")
    return parser


def main() -> None:
    args = build_parser().parse_args()
    if args.cmd == "prepare-all":
        run_prepare_all(
            args.packs_dir, args.work_dir, args.langs, args.workers,
            push_remote=args.push_remote, keep_arrays=args.keep_local_arrays,
            tmp_dir=args.tmp_dir, reuse_ngrams_dir=args.reuse_ngrams_dir,
        )
    elif args.cmd == "train-all":
        run_train_all(args.work_dir, args.out_dir, args.langs, args.device)
    elif args.cmd == "sync-remote":
        sync_cached_to_remote(args.work_dir, args.remote, args.langs, keep_arrays=args.keep_local_arrays)
    else:
        packaged = [
            export_one_256x4(lang, args.work_dir, args.runs_dir, args.packs_dir, args.dist_dir, args.precision)
            for lang in args.langs
        ]
        (args.work_dir / "package_256x4_summary.json").write_text(json.dumps(packaged, indent=1) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
