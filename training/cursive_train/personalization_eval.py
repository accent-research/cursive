"""Context LM personalization benchmark on EnronPersonalizationValidation (2026-11-28).

    uv run python -m cursive_train.personalization_eval runs/lm-256x4/<time>/best.pt [--split dev|test]
        [--authors N] [--seed-words 1520] [--eval-words 1520] [--flat] [--data-dir PATH]

Follows the experimental protocol of Fowler et al. (CHI 2015) and Adhikary & Vertanen (Interspeech 2023)
on `google-research-datasets/EnronPersonalizationValidation` (45 dev authors, 44 test authors; sent emails
in chronological order, evaluation only, never trained on or shipped):
- Each author's stream is truncated to `seed_words + eval_words` words (default 1,520 + 1,520 = 3,040,
  matching Adhikary & Vertanen 2023 so every author contributes equal weight).
- In `primed` mode (default), adaptive models observe the 1,520 seed words first, then are evaluated
  (while continuing to adapt online) over the next 1,520 words. With `--flat`, models start empty on
  the evaluation half (cold start on a new device).

Models compared on top of the shipped `BlendedContextModel` (n-gram + neural at weight 0.7):
- `static_freq`: static 0.7 blend for next-word bar; static unigram frequency for prefix completions
  (as `TypingSuggestions` ranked prefix completions before context + personalization).
- `static_ctx`: static 0.7 blend for both next-word bar and prefix completions.
- `today_default`: Cursive before personalization LM fusion (`Learn my words` on, `Learn word pairs` off):
  OOV words enter the user lexicon after 2 uses (4 if a near miss of a common word) at fixed frequency 120,
  swipe/near-miss boost `0.4 * ln(1+c)`, static context predictions and static-frequency prefix completions.
- `today_pairs`: Cursive before fix with `Learn word pairs` on (`PhraseTable` with `min_uses=3`, filtered
  denominator `sum(c >= 3)`, and `own` prepended ahead of `model.predictions`).
- `lin_uni`: Fowler et al. (2015) linear unigram cache (`(1 - w_u) P_bg + w_u P_uni`, `P_bg = 0` for OOV).
- `marg_uni`: Bayesian prior-ratio marginal unigram adaptation (`Learn my words` only: in-lexicon words
  tilted by `(P_user_smoothed(w) / P_c4(w))^gamma` so common function words like "the" get zero
  unconditional distortion, while learned OOV words receive linear probability mass `w_oov * c(w) / N`),
  plus contextual prefix completions.
- `marg_uni_bi`: `marg_uni` + calibrated `PhraseTable` (`min_uses=3`, true outgoing count denominator,
  reranked candidate union instead of unconditional prepend; zero change to stored data or privacy rules).
- `marg_bi_sess`: `marg_uni_bi` + ephemeral in-memory session cache (cleared at each message boundary).
- `neural_cache`: `marg_uni_bi` + Grave et al. (ICLR 2017) continuous neural cache over the Transformer's
  256-d pre-output hidden states `(h_t, w_{t+1})`.
- `char_ppm`: `marg_uni_bi` + Adhikary & Vertanen (2023) online character PPM-8 word rescoring.
"""
from __future__ import annotations

import argparse
import bisect
import math
import string
import time
from collections import Counter, deque
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from . import conversation_eval as ce
from . import lm_eval as le
from .lm_model import BOS, PAD, UNKNOWN
from .ngrams import SENTENCE, TOKEN
from .paths import DATA_DIR

WEIGHT = 0.7
FLOOR = -14.0
SUGGESTIONS = 3
POOL_LIMIT = 16


def load_author_sentences(path: Path, max_words: int) -> list[tuple[int, list[str]]]:
    """Chronological `(message_id, [word, ...])` sentences up to `max_words` total words."""
    out: list[tuple[int, list[str]]] = []
    total = 0
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if "\t" not in line:
            continue
        msg_str, text = line.split("\t", 1)
        msg_id = int(msg_str)
        text = text.replace("’", "'").replace("‘", "'")
        for sent in SENTENCE.split(text):
            words = [m.group(0) for m in TOKEN.finditer(sent.lower()) if any(c.isalpha() for c in m.group(0))]
            if not words:
                continue
            if total + len(words) > max_words:
                words = words[: max_words - total]
            if words:
                out.append((msg_id, words))
                total += len(words)
            if total >= max_words:
                return out
    return out


class CharPPM:
    """Order-`order` character PPM with Witten-Bell escape over `a-z'` + space."""

    def __init__(self, order: int = 8):
        self.order = order
        self.counts: dict[str, Counter[str]] = {}
        self.totals: Counter[str] = Counter()
        self.history = " "

    def observe_word(self, word: str, reset_sentence: bool = False):
        if reset_sentence:
            self.history = " "
        for ch in word + " ":
            h = self.history[-self.order :]
            for k in range(len(h) + 1):
                ctx = h[len(h) - k :] if k > 0 else ""
                if ctx not in self.counts:
                    self.counts[ctx] = Counter()
                self.counts[ctx][ch] += 1
                self.totals[ctx] += 1
            self.history = (self.history + ch)[-self.order :]

    def word_log_prob(self, context_words: list[str], word: str) -> float:
        prefix = (" " + " ".join(context_words[-3:]) + " ") if context_words else " "
        h = prefix[-self.order :]
        logp = 0.0
        for ch in word + " ":
            p = 1.0 / 28.0
            for k in range(len(h) + 1):
                ctx = h[len(h) - k :] if k > 0 else ""
                tot = self.totals.get(ctx, 0)
                if tot == 0:
                    continue
                cnts = self.counts[ctx]
                distinct = len(cnts)
                c = cnts.get(ch, 0)
                p = (c + distinct * p) / (tot + distinct)
            logp += math.log(max(p, 1e-12))
            h = (h + ch)[-self.order :]
        return logp


@dataclass
class UserState:
    lexicon_words: set[str]
    common_words: set[str]
    near_miss_cache: dict[str, bool]
    counts: Counter[str] = field(default_factory=Counter)
    trials: Counter[str] = field(default_factory=Counter)
    total_uses: int = 0
    pairs: dict[str, Counter[str]] = field(default_factory=dict)
    pair_totals: Counter[str] = field(default_factory=Counter)
    session_words: deque[str] = field(default_factory=lambda: deque(maxlen=128))
    session_pairs: deque[tuple[str, str]] = field(default_factory=lambda: deque(maxlen=128))
    h_keys: list[np.ndarray] = field(default_factory=list)
    h_words: list[str] = field(default_factory=list)
    ppm: CharPPM = field(default_factory=lambda: CharPPM(order=8))
    last_msg_id: int | None = None

    def is_near_miss_of_common(self, word: str) -> bool:
        if word in self.near_miss_cache:
            return self.near_miss_cache[word]
        res = False
        if len(word) <= 14 and word.isalpha():
            for i in range(len(word)):
                if (word[:i] + word[i + 1 :]) in self.common_words:
                    res = True
                    break
                for ch in string.ascii_lowercase:
                    if ch != word[i] and (word[:i] + ch + word[i + 1 :]) in self.common_words:
                        res = True
                        break
                if res:
                    break
        self.near_miss_cache[word] = res
        return res

    def is_active_word(self, word: str) -> bool:
        return word in self.lexicon_words or self.counts.get(word, 0) >= 2

    def observe(self, word: str, prev_word: str | None, h_vec: np.ndarray, msg_id: int, new_sentence: bool):
        if self.last_msg_id is not None and msg_id != self.last_msg_id:
            self.session_words.clear()
            self.session_pairs.clear()
        self.last_msg_id = msg_id

        if word not in self.lexicon_words and self.counts[word] < 2 and self.is_near_miss_of_common(word):
            self.trials[word] += 1
            if self.trials[word] >= 4:
                self.counts[word] += self.trials.pop(word)
                self.total_uses += 4
        else:
            self.counts[word] += 1
            self.total_uses += 1
            if len(self.counts) > 5500:
                for w, _ in sorted(self.counts.items(), key=lambda kv: (kv[1], kv[0]))[: len(self.counts) - 5000]:
                    if w != word:
                        self.total_uses -= self.counts.pop(w)

        if prev_word is not None:
            if prev_word not in self.pairs:
                self.pairs[prev_word] = Counter()
            self.pairs[prev_word][word] += 1
            self.pair_totals[prev_word] += 1
            self.session_pairs.append((prev_word, word))

        self.session_words.append(word)
        norm = float(np.linalg.norm(h_vec))
        self.h_keys.append(h_vec / max(norm, 1e-8))
        self.h_words.append(word)
        if len(self.h_keys) > 2000:
            self.h_keys.pop(0)
            self.h_words.pop(0)
        self.ppm.observe_word(word, reset_sentence=new_sentence)


@torch.no_grad()
def forward_sentence_batch(scorer: le.Scorer, contexts: list[list[str]]) -> tuple[np.ndarray, np.ndarray]:
    n = scorer.context
    tokens = torch.full((len(contexts), n), PAD, dtype=torch.long)
    for row, context in enumerate(contexts):
        ids = ([BOS] + [scorer.word_id(w) or UNKNOWN for w in context])[-n:]
        tokens[row, n - len(ids) :] = torch.tensor(ids)
    h = scorer.model.hidden(tokens)[:, -1]
    logits = scorer.model.logits(h)
    logits[:, [PAD, BOS, UNKNOWN]] = -1e9
    lp = torch.log_softmax(logits, dim=-1)
    return lp.numpy(), h.numpy()


@dataclass
class Metrics:
    non_init: int = 0
    top1: int = 0
    top3: int = 0
    total_chars: int = 0
    ks_cost: int = 0
    oov_total: int = 0
    oov_saved: int = 0
    nm_total: int = 0
    nm_wins: int = 0


def keystroke_cost_for_word(word: str, context: list[str], top3_zero: list[str], prefix_lookup, score_fn) -> int:
    if context and word in top3_zero:
        return 1
    for k in range(1, len(word)):
        cands = prefix_lookup(word[:k])
        if not cands:
            continue
        if len(cands) <= SUGGESTIONS:
            if word in cands:
                return k + 1
            continue
        scored = score_fn(cands)
        order = np.argsort(-scored)[:SUGGESTIONS]
        if any(cands[idx] == word for idx in order):
            return k + 1
    return len(word) + 1


def _ngram_top_and_vec(ng: bs.NGram, context: list[str], id_to_word: list[str | None], limit: int):
    vec = ce.ngram_distribution(ng, context)
    if not context:
        return [], vec
    first, second = ng.context(context)
    parts = [ng.bi_word[ng.bi_start[second] : ng.bi_start[second + 1]]]
    if first is not None:
        c = ng._find(ng.ctx_word, ng.ctx_start[first], ng.ctx_start[first + 1], second)
        if c is not None:
            parts.append(ng.tri_word[ng.tri_start[c] : ng.tri_start[c + 1]])
    ids = np.unique(np.concatenate(parts))
    order = np.argsort(-vec[ids])
    out = []
    for idx in order:
        wid = int(ids[idx])
        if wid == ng.start or wid == ng.unk:
            continue
        w = id_to_word[wid]
        if w is not None:
            out.append(w)
            if len(out) == limit:
                break
    return out, vec


def run_benchmark(
    ckpt: Path,
    split: str,
    max_authors: int | None,
    seed_words: int,
    eval_words: int,
    flat: bool,
    data_dir: Path = DATA_DIR,
):
    from . import lm_data as ld

    t0 = time.time()
    src_root = Path(__file__).resolve().parents[2]
    lex_path = src_root / "CursiveKeyboard" / "Lexicon" / "en-US.lexicon"
    ng_path = src_root / "CursiveKeyboard" / "Lexicon" / "en-US.ngram"
    vocab_fallback = src_root / "CursiveKeyboard" / "SwipeModels" / "CursiveContext-vocab.txt"
    if not ld.VOCAB.exists():
        cand_vocab = data_dir / "lm" / "vocab.txt"
        ld.VOCAB = cand_vocab if cand_vocab.exists() else vocab_fallback
    personal_dir = data_dir / "personalization" / "text"

    scorer = le.Scorer(ckpt, int8=False)
    torch.set_num_threads(8)
    ng = bs.NGram(ng_path, lex_path)
    trie = bs.Trie.load(lex_path)

    lex_freq: dict[str, int] = {}
    for entries in trie.entries:
        for spelling, freq in entries:
            lw = spelling.replace("’", "'").lower()
            if freq > lex_freq.get(lw, -1):
                lex_freq[lw] = freq
    lexicon_words = set(lex_freq.keys())
    common_words = {w for w, f in lex_freq.items() if f >= 150}
    sorted_lex = sorted(lexicon_words)

    # Static C4 unigram probability directly from `en-US.ngram`'s unigram byte table
    raw_uni = np.exp(ng.uni[: ng.start])
    raw_uni /= raw_uni.sum()

    id_to_word: list[str | None] = [None] * len(ng.uni)
    for w, i in ng.ids.items():
        if id_to_word[i] is None:
            id_to_word[i] = w
    nn_vocab = [""] * (max(scorer.ids.values()) + 1)
    for w, i in scorer.ids.items():
        nn_vocab[i] = w

    prefix_cache: dict[str, list[str]] = {}

    def prefix_static(pref: str) -> list[str]:
        res = prefix_cache.get(pref)
        if res is None:
            lo = bisect.bisect_left(sorted_lex, pref)
            hi = bisect.bisect_left(sorted_lex, pref + "\U0010ffff")
            sub = [w for w in sorted_lex[lo:hi] if len(w) > len(pref)]
            if len(sub) > 64:
                sub = sorted(sub, key=lambda w: -lex_freq[w])[:64]
            prefix_cache[pref] = sub
            res = sub
        return res

    nbr_cache: dict[str, list[str]] = {}

    def one_edit_neighbours(w: str) -> list[str]:
        if w in nbr_cache:
            return nbr_cache[w]
        out = set()
        for i in range(len(w) + 1):
            for ch in string.ascii_lowercase:
                c = w[:i] + ch + w[i:]
                if c in lexicon_words:
                    out.add(c)
            if i < len(w):
                c = w[:i] + w[i + 1 :]
                if c in lexicon_words:
                    out.add(c)
                for ch in string.ascii_lowercase:
                    c = w[:i] + ch + w[i + 1 :]
                    if c in lexicon_words:
                        out.add(c)
                if i + 1 < len(w):
                    c = w[:i] + w[i + 1] + w[i] + w[i + 2 :]
                    if c in lexicon_words:
                        out.add(c)
        out.discard(w)
        res = sorted(out)
        nbr_cache[w] = res
        return res

    files = sorted((personal_dir / split).glob("*.tsv"))
    if max_authors:
        files = files[:max_authors]

    models = [
        "static_freq",
        "static_ctx",
        "today_default",
        "today_pairs",
        "lin_uni",
        "marg_uni",
        "marg_uni_bi",
        "marg_bi_sess",
        "neural_cache",
        "char_ppm",
    ]
    per_author: dict[str, list[Metrics]] = {m: [] for m in models}
    near_miss_cache: dict[str, bool] = {}

    for author_idx, fpath in enumerate(files):
        sents = load_author_sentences(fpath, seed_words + eval_words)
        steps = []
        for msg_id, ws in sents:
            for i, w in enumerate(ws):
                steps.append((msg_id, ws[:i][-16:], w, i == 0))

        all_lps, all_hs = [], []
        for b in range(0, len(steps), 512):
            lp_b, h_b = forward_sentence_batch(scorer, [s[1] for s in steps[b : b + 512]])
            all_lps.append(lp_b)
            all_hs.append(h_b)
        lps = np.concatenate(all_lps, axis=0)
        hs = np.concatenate(all_hs, axis=0)

        state = UserState(lexicon_words=lexicon_words, common_words=common_words, near_miss_cache=near_miss_cache)
        m_auth = {m: Metrics() for m in models}

        for idx, (msg_id, ctx, word, is_new_sent) in enumerate(steps):
            prev_w = ctx[-1] if ctx else None
            if idx < seed_words:
                if not flat:
                    state.observe(word, prev_w, hs[idx], msg_id, is_new_sent)
                continue
            if state.last_msg_id is not None and msg_id != state.last_msg_id:
                state.session_words.clear()
                state.session_pairs.clear()

            lp = lps[idx]
            h_vec = hs[idx]
            ng_top16, ng_vec = _ngram_top_and_vec(ng, ctx, id_to_word, POOL_LIMIT)
            top_nn_idx = np.argpartition(-lp[3:], POOL_LIMIT)[:POOL_LIMIT] + 3
            top_nn_idx = top_nn_idx[np.argsort(-lp[top_nn_idx])]
            nn_top16 = [nn_vocab[i] for i in top_nn_idx]

            learned_oov = [w for w, c in state.counts.items() if c >= 2 and w not in lexicon_words]
            N = state.total_uses
            pair_tot = state.pair_totals.get(prev_w, 0) if prev_w else 0
            pair_cnts = state.pairs.get(prev_w) if prev_w else None
            sess_len = len(state.session_words)
            sess_cnts = Counter(state.session_words) if sess_len else None
            sess_pair_cnts = Counter(b for a, b in state.session_pairs if a == prev_w) if (prev_w and state.session_pairs) else None
            sess_pair_tot = sum(sess_pair_cnts.values()) if sess_pair_cnts else 0

            nc_probs: dict[str, float] = {}
            if state.h_keys:
                qn = h_vec / max(float(np.linalg.norm(h_vec)), 1e-8)
                sims = 4.0 * (np.asarray(state.h_keys) @ qn)
                sims -= sims.max()
                exps = np.exp(sims)
                z = float(exps.sum())
                for cw, ev in zip(state.h_words, exps):
                    nc_probs[cw] = nc_probs.get(cw, 0.0) + float(ev) / z

            def bg_raw(cands: list[str]) -> np.ndarray:
                out = np.empty(len(cands), dtype=np.float64)
                for i, w in enumerate(cands):
                    wid = ng.ids.get(w, ng.unk)
                    n_s = float(ng_vec[wid])
                    nid = scorer.ids.get(w)
                    out[i] = n_s if nid is None else (1 - WEIGHT) * n_s + WEIGHT * max(float(lp[nid]), FLOOR)
                return out

            def bg_clean_log(cands: list[str]) -> np.ndarray:
                out = np.full(len(cands), -30.0, dtype=np.float64)
                for i, w in enumerate(cands):
                    wid = ng.ids.get(w)
                    if wid is not None:
                        n_s = float(ng_vec[wid])
                        nid = scorer.ids.get(w)
                        out[i] = n_s if nid is None else (1 - WEIGHT) * n_s + WEIGHT * max(float(lp[nid]), FLOOR)
                return out

            def score_today_pairs(cands: list[str]) -> np.ndarray:
                raw = bg_raw(cands)
                if not pair_cnts:
                    return raw
                used = {w: c for w, c in pair_cnts.items() if c >= 3}
                if not used:
                    return raw
                tot_f = sum(used.values())
                wt = 0.5 * tot_f / (tot_f + 5.0)
                return np.array([math.log(max((1.0 - wt) * math.exp(min(r, 0.0)) + wt * (used.get(w, 0) / tot_f), 1e-12)) for r, w in zip(raw, cands)])

            def score_lin_uni(cands: list[str]) -> np.ndarray:
                base = bg_clean_log(cands)
                p_bg = np.where(base > -29.0, np.exp(np.minimum(base, 0.0)), 0.0)
                wu = 0.08 * N / (N + 500.0) if N > 0 else 0.0
                inv_n = 1.0 / max(N, 1)
                p_u = np.array([state.counts.get(w, 0) * inv_n if state.is_active_word(w) else 0.0 for w in cands])
                return np.log(np.maximum((1.0 - wu) * p_bg + wu * p_u, 1e-12))

            def score_marg(cands: list[str], use_bi: bool = False, use_sess: bool = False) -> np.ndarray:
                tau = 1000.0
                gamma = 0.5
                base = bg_clean_log(cands)
                probs = np.zeros(len(cands), dtype=np.float64)
                w_oov = 0.15 * N / (N + 500.0) if N > 0 else 0.0
                for i, w in enumerate(cands):
                    wid = ng.ids.get(w)
                    c = state.counts.get(w, 0)
                    if wid is not None:
                        p0 = max(float(raw_uni[wid]), 1e-8)
                        p_usr = (c + tau * p0) / (N + tau)
                        tilt = gamma * max(min(math.log(p_usr / p0), 4.5), -0.4)
                        probs[i] = (1.0 - w_oov) * math.exp(min(base[i] + tilt, 0.0))
                    elif state.is_active_word(w) and N > 0:
                        probs[i] = w_oov * (c / N)
                    elif use_sess and sess_cnts and sess_cnts.get(w, 0) >= 1:
                        probs[i] = 1e-5
                if use_bi and pair_cnts and pair_tot > 0:
                    wb = 0.50 * pair_tot / (pair_tot + 5.0)
                    inv_pt = 1.0 / pair_tot
                    pb = np.array([(pair_cnts.get(w, 0) * inv_pt) if (pair_cnts.get(w, 0) >= 3 and state.is_active_word(w)) else 0.0 for w in cands])
                    probs = (1.0 - wb) * probs + wb * pb
                if use_sess:
                    if sess_cnts and sess_len > 0:
                        ws = 0.06 * sess_len / (sess_len + 10.0)
                        inv_s = 1.0 / sess_len
                        ps = np.array(
                            [(sess_cnts.get(w, 0) * inv_s) if (ng.ids.get(w) is None or float(raw_uni[ng.ids[w]]) < 0.002) else 0.0 for w in cands]
                        )
                        probs = (1.0 - ws) * probs + ws * ps
                    if sess_pair_cnts and sess_pair_tot > 0:
                        wsp = 0.25 * sess_pair_tot / (sess_pair_tot + 3.0)
                        inv_sp = 1.0 / sess_pair_tot
                        psp = np.array([sess_pair_cnts.get(w, 0) * inv_sp for w in cands])
                        probs = (1.0 - wsp) * probs + wsp * psp
                return np.log(np.maximum(probs, 1e-12))

            def score_nc(cands: list[str]) -> np.ndarray:
                p = np.exp(score_marg(cands, use_bi=True, use_sess=False))
                if nc_probs:
                    wnc = 0.10 * len(state.h_keys) / (len(state.h_keys) + 64.0)
                    p = (1.0 - wnc) * p + wnc * np.array([nc_probs.get(w, 0.0) for w in cands])
                return np.log(np.maximum(p, 1e-12))

            def score_ppm(cands: list[str]) -> np.ndarray:
                base_lp = score_marg(cands, use_bi=True, use_sess=False)
                if N == 0:
                    return base_lp
                wp = 0.12 * N / (N + 300.0)
                ppm_lp = np.array([state.ppm.word_log_prob(ctx, w) for w in cands])
                return (1.0 - wp) * base_lp + wp * ppm_lp

            base_pool = list(dict.fromkeys(ng_top16 + nn_top16))
            top_pers_uni = sorted(
                [w for w, c in state.counts.items() if c >= 2 and (w not in lexicon_words or float(raw_uni[ng.ids[w]]) < 0.002)],
                key=lambda w: -state.counts[w],
            )[:12]
            top_bi3 = [w for w, c in (pair_cnts.most_common(8) if pair_cnts else []) if c >= 3 and state.is_active_word(w)]
            top_sess = [w for w, _ in (sess_cnts.most_common(8) if sess_cnts else []) if (w not in lexicon_words or float(raw_uni[ng.ids[w]]) < 0.002)]
            top_nc = [w for w, _ in sorted(nc_probs.items(), key=lambda kv: -kv[1])[:8]] if nc_probs else []

            def top3(pool, fn):
                if not ctx or not pool:
                    return []
                sc = fn(pool)
                return [pool[i] for i in np.argsort(-sc)[:SUGGESTIONS]]

            p_uni = list(dict.fromkeys(base_pool + top_pers_uni))
            p_bi = list(dict.fromkeys(p_uni + top_bi3))
            p_sess = list(dict.fromkeys(p_bi + top_sess))
            p_nc = list(dict.fromkeys(p_bi + top_nc))

            bar_static = top3(base_pool, bg_raw)
            own_today = [w for w, c in (pair_cnts.most_common(3) if pair_cnts else []) if c >= 3] if ctx else []
            bar_today_pairs = list(dict.fromkeys(own_today + bar_static))[:SUGGESTIONS]

            def pref_learned(pref: str) -> list[str]:
                b = prefix_static(pref)
                e = [w for w in learned_oov if w.startswith(pref) and len(w) > len(pref)]
                return list(dict.fromkeys(b + e))

            def pref_sess(pref: str) -> list[str]:
                b = pref_learned(pref)
                e = [w for w in (sess_cnts or ()) if w not in lexicon_words and w.startswith(pref) and len(w) > len(pref)]
                return list(dict.fromkeys(b + e))

            def freq_only(cands: list[str]) -> np.ndarray:
                return np.array([float(lex_freq.get(w, 120)) for w in cands])

            fn_m_uni = lambda cs: score_marg(cs, use_bi=False, use_sess=False)
            fn_m_bi = lambda cs: score_marg(cs, use_bi=True, use_sess=False)
            fn_m_sess = lambda cs: score_marg(cs, use_bi=True, use_sess=True)

            nbrs = one_edit_neighbours(word) if len(word) >= 3 else []
            nm_cands = ([word] + nbrs) if (ctx and nbrs) else None

            configs = [
                ("static_freq", bar_static, prefix_static, freq_only, bg_raw, False),
                ("static_ctx", bar_static, prefix_static, bg_raw, bg_raw, False),
                ("today_default", bar_static, pref_learned, freq_only, bg_raw, True),
                ("today_pairs", bar_today_pairs, pref_learned, freq_only, score_today_pairs, True),
                ("lin_uni", top3(p_uni, score_lin_uni), pref_learned, score_lin_uni, score_lin_uni, False),
                ("marg_uni", top3(p_uni, fn_m_uni), pref_learned, fn_m_uni, fn_m_uni, False),
                ("marg_uni_bi", top3(p_bi, fn_m_bi), pref_learned, fn_m_bi, fn_m_bi, False),
                ("marg_bi_sess", top3(p_sess, fn_m_sess), pref_sess, fn_m_sess, fn_m_sess, False),
                ("neural_cache", top3(p_nc, score_nc), pref_learned, score_nc, score_nc, False),
                ("char_ppm", top3(p_bi, score_ppm), pref_learned, score_ppm, score_ppm, False),
            ]

            is_oov = word not in lexicon_words
            full_price = len(word) + 1
            for mname, bar3, p_fn, ps_fn, nm_fn, add_swipe_boost in configs:
                mt = m_auth[mname]
                if ctx:
                    mt.non_init += 1
                    mt.top1 += int(bool(bar3) and bar3[0] == word)
                    mt.top3 += int(word in bar3)
                mt.total_chars += full_price
                cost = keystroke_cost_for_word(word, ctx, bar3, p_fn, ps_fn)
                mt.ks_cost += cost
                if is_oov:
                    mt.oov_total += 1
                    mt.oov_saved += int(cost < full_price)
                if nm_cands is not None:
                    knows_target = (not is_oov) or (
                        mname not in ("static_freq", "static_ctx")
                        and (state.is_active_word(word) or (mname == "marg_bi_sess" and sess_cnts and sess_cnts.get(word, 0) >= 1))
                    )
                    mt.nm_total += 1
                    if knows_target:
                        sc = nm_fn(nm_cands)
                        if add_swipe_boost:
                            sc = np.array([0.4 * max(float(s), FLOOR) + 0.4 * math.log1p(state.counts.get(w, 0)) for s, w in zip(sc, nm_cands)])
                        if all(sc[0] > x for x in sc[1:]):
                            mt.nm_wins += 1

            state.observe(word, prev_w, h_vec, msg_id, is_new_sent)

        for m in models:
            per_author[m].append(m_auth[m])
        if (author_idx + 1) % 15 == 0 or (author_idx + 1) == len(files):
            print(f"  processed {author_idx + 1}/{len(files)} {split} authors ({time.time() - t0:.1f}s)", flush=True)

    mode_str = "flat-start" if flat else f"primed ({seed_words} seed + {eval_words} eval words/author)"
    print(f"\n=== EnronPersonalizationValidation ({split}: {len(files)} authors, {mode_str}) ===", flush=True)
    print(
        f"  {'model':15s}  {'top-1':>7s}  {'top-3':>7s}  {'KS (bar+pref)':>13s}  {'OOV saved':>10s}  {'near-miss':>10s}",
        flush=True,
    )
    for m in models:
        ms = per_author[m]
        t1 = np.mean([100.0 * x.top1 / max(x.non_init, 1) for x in ms])
        t3 = np.mean([100.0 * x.top3 / max(x.non_init, 1) for x in ms])
        ks = np.mean([100.0 * (1.0 - x.ks_cost / max(x.total_chars, 1)) for x in ms])
        oov_s = np.mean([100.0 * x.oov_saved / max(x.oov_total, 1) for x in ms])
        nm = np.mean([100.0 * x.nm_wins / max(x.nm_total, 1) for x in ms])
        print(f"  {m:15s}  {t1:6.2f}%  {t3:6.2f}%  {ks:12.2f}%  {oov_s:9.2f}%  {nm:9.2f}%", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--split", choices=["dev", "test"], default="dev")
    parser.add_argument("--authors", type=int, help="limit to first N authors")
    parser.add_argument("--seed-words", type=int, default=1520)
    parser.add_argument("--eval-words", type=int, default=1520)
    parser.add_argument("--flat", action="store_true", help="cold start without priming on seed words")
    parser.add_argument("--data-dir", type=Path, default=DATA_DIR)
    args = parser.parse_args()
    run_benchmark(
        args.checkpoint.resolve(), args.split, args.authors, args.seed_words, args.eval_words, args.flat, args.data_dir
    )


if __name__ == "__main__":
    main()
