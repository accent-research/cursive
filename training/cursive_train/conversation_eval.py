"""Context models on conversational text: perplexity, next-word top-k and keystroke savings
(2026-11-26; user: "perplexity is a good metric for us to consider", as a proxy for how well a model
extrapolates to text it never saw).

    uv run python -m cursive_train.conversation_eval runs/lm-256x4/<time>/best.pt [--sets enron taskmaster tatoeba]
        [--arpa data/conversational/<model>.arpa.gz] [--gpt2 gpt2] [--limit N]

Test text (`fetch-conversational-eval.sh`; never trained on, never shipped):
- **enron**: the Enron Mobile Email Dataset (Vertanen & Kristensson, MobileHCI 2011), 2,239 sentences
  written on BlackBerrys (`mobile_orig.txt`). No license stated; used for evaluation only (user,
  2026-11-26).
- **taskmaster**: Taskmaster-1 self-dialogs (Google, CC BY 4.0), typed by crowd workers playing both
  sides, typos included; every 30th dialog by id.
- **tatoeba**: Tatoeba's English sentences (CC BY 2.0 FR) whose id is a multiple of 400, held out
  from any future Tatoeba training.

Text is split into sentences and words as the n-gram table's counts do (`ngrams.tokens`); each word is
predicted from the words before it in its sentence, as the keyboard does. Models:
- **ngram**: the shipped table (stupid back-off scores, so only meaningful once renormalised);
- **ours**: the neural checkpoint; **blend**: the shipped mix, (1 − 0.7)·ngram + 0.7·ours;
- **arpa** (optional): any ARPA back-off model, e.g. Vertanen's CC BY 4.0 mobile-text 3-grams;
- **gpt2** (optional; `uv run --with transformers`): a reference far too big to ship.

Vocabularies differ (ours 32K, the table 176K, ARPA 64K, GPT-2 open), so every model is scored on
the same closed vocabulary C, the words all the loaded models know: each model's scores over C are
renormalised to a distribution, and only words in C count. GPT-2 can't be renormalised cheaply (it
would need every word of C scored at every position), so its number is its open-vocabulary
perplexity on the same words: an upper bound on what it would score over C. It also predicts case,
which the others don't.

Metrics over the words in C: perplexity exp(−mean log P_C); top-1 / top-3 next word over C before any
letter is typed. Keystroke savings over all words (out-of-C words cost full price for every model):
a perfect typist types letters until the word is in the top 3 of the C words with that prefix, then
taps it (one press for the word and its space), against typing every letter and a space.
"""

import argparse
import bisect
import gzip
import json
import math
import time
from pathlib import Path

import numpy as np
import torch

from . import beamsearch as bs
from . import lm_eval as le
from .lm_model import BOS, PAD, UNKNOWN
from .ngrams import SENTENCE, TOKEN
from .paths import DATA_DIR

FOLDER = DATA_DIR / "conversational"
TATOEBA = DATA_DIR / "tatoeba" / "eng_sentences.tsv.bz2"
WEIGHT = 0.7
SUGGESTIONS = 3


def load_set(name: str) -> list[str]:
    if name == "enron":
        lines = (FOLDER / "enronmobile" / "mobile_orig.txt").read_text(encoding="latin-1").splitlines()
        return [line.split("\t", 1)[1] for line in lines if "\t" in line]
    if name == "taskmaster":
        dialogs = sorted(json.loads((FOLDER / "taskmaster1-self-dialogs.json").read_text()),
                         key=lambda d: d["conversation_id"])
        return [u["text"] for d in dialogs[::30] for u in d["utterances"]]
    if name == "tatoeba":
        import bz2
        out = []
        with bz2.open(TATOEBA, "rt") as f:
            for line in f:
                sid, _, text = line.rstrip("\n").split("\t", 2)
                if int(sid) % 400 == 0:
                    out.append(text)
        return out
    raise SystemExit(f"unknown set {name}")


def sentences(texts: list[str]):
    """(sentence text, [(word, start, end)]) with words lowercased like the n-gram counts."""
    for text in texts:
        text = text.replace("’", "'").replace("‘", "'")
        for s in SENTENCE.split(text):
            words = [(m.group(0), m.start(), m.end()) for m in TOKEN.finditer(s.lower())]
            if words:
                yield s, words


class Arpa:
    """A back-off n-gram model in ARPA format (log10 probabilities), up to trigrams, scored as full
    distributions over its vocabulary."""

    def __init__(self, path: Path):
        opener = gzip.open if path.suffix == ".gz" else open
        words, uni, uni_bo = [], [], []
        bi: dict[int, list] = {}
        bi_bo: dict[tuple, float] = {}
        tri: dict[tuple, list] = {}
        order = 0
        ln10 = math.log(10)
        with opener(path, "rt", encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.rstrip("\n")
                if not line or line.startswith("\\data\\") or line.startswith("ngram "):
                    continue
                if line.startswith("\\") and line.endswith("-grams:"):
                    order = int(line[1])
                    if order == 2:
                        self.index = {w: i for i, w in enumerate(words)}
                    continue
                if line == "\\end\\":
                    break
                parts = line.split("\t")
                lp = float(parts[0]) * ln10
                gram = parts[1].split(" ")
                bo = float(parts[2]) * ln10 if len(parts) > 2 else 0.0
                if order == 1:
                    words.append(gram[0])
                    uni.append(lp if lp > -98 * ln10 else -99.0)
                    uni_bo.append(bo)
                elif order == 2:
                    a, b = self.index[gram[0]], self.index[gram[1]]
                    bi.setdefault(a, [[], []])
                    bi[a][0].append(b)
                    bi[a][1].append(lp)
                    if bo:
                        bi_bo[(a, b)] = bo
                elif order == 3:
                    key = (self.index[gram[0]], self.index[gram[1]])
                    tri.setdefault(key, [[], []])
                    tri[key][0].append(self.index[gram[2]])
                    tri[key][1].append(lp)
        self.words = words
        self.uni = np.array(uni)
        self.uni_bo = np.array(uni_bo)
        self.bi = {k: (np.array(v[0]), np.array(v[1])) for k, v in bi.items()}
        self.bi_bo = bi_bo
        self.tri = {k: (np.array(v[0]), np.array(v[1])) for k, v in tri.items()}
        self.start = self.index.get("<s>")
        self.unk = self.index.get("<unk>")

    def distribution(self, context: list[str]) -> np.ndarray:
        ids = [self.start] + [self.index.get(w, self.unk) for w in context]
        h2 = ids[-1]
        h1 = ids[-2] if len(ids) >= 2 else None
        bo2 = self.bi_bo.get((h1, h2), 0.0) if h1 is not None else 0.0
        vec = self.uni + self.uni_bo[h2] + bo2
        if h2 in self.bi:
            w, lp = self.bi[h2]
            vec[w] = lp + bo2
        if h1 is not None and (h1, h2) in self.tri:
            w, lp = self.tri[(h1, h2)]
            vec[w] = lp
        return vec


def default_device() -> str:
    if torch.cuda.is_available():
        return "cuda"
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


@torch.no_grad()
def neural_batch(scorer, contexts: list[list[str]], device: str = "cpu") -> np.ndarray:
    n = scorer.context
    tokens = torch.full((len(contexts), n), PAD, dtype=torch.long)
    for row, context in enumerate(contexts):
        ids = ([BOS] + [
            scorer.token_id(w, is_sentence_start=(idx == 0 and len(context) < n))
            for idx, w in enumerate(context)
        ])[-n:]
        tokens[row, n - len(ids):] = torch.tensor(ids)
    logits = scorer.model(tokens.to(device))[:, -1].float()
    logits[:, :scorer.n_specials] = -1e9
    return torch.log_softmax(logits, 1).cpu().numpy()


def ngram_distribution(ng, context: list[str]) -> np.ndarray:
    first, second = ng.context(context)
    vec = 2 * ng.BACKOFF + ng.uni
    lo, hi = ng.bi_start[second], ng.bi_start[second + 1]
    vec[ng.bi_word[lo:hi]] = ng.BACKOFF + ng.bi_book[ng.bi_code[lo:hi]]
    if first is not None:
        c = ng._find(ng.ctx_word, ng.ctx_start[first], ng.ctx_start[first + 1], second)
        if c is not None:
            lo, hi = ng.tri_start[c], ng.tri_start[c + 1]
            vec[ng.tri_word[lo:hi]] = ng.tri_book[ng.tri_code[lo:hi]]
    return vec


def logsumexp(x: np.ndarray) -> float:
    m = float(x.max())
    return m + math.log(float(np.exp(x - m).sum()))


class Tally:
    def __init__(self):
        self.logp = 0.0
        self.words = 0
        self.top1 = 0
        self.top3 = 0
        self.cost = 0

    def add(self, scores: np.ndarray, target: int, word: str, prefix_index):
        self.logp += float(scores[target]) - logsumexp(scores)
        self.words += 1
        rank = int((scores > scores[target]).sum())
        self.top1 += rank == 0
        self.top3 += rank < SUGGESTIONS
        self.cost += keystrokes(scores, target, word, prefix_index)


def keystrokes(scores, target, word, prefix_index) -> int:
    words_sorted, order = prefix_index
    for k in range(len(word)):
        lo = bisect.bisect_left(words_sorted, word[:k])
        hi = bisect.bisect_left(words_sorted, word[:k] + "\U0010ffff")
        cand = order[lo:hi]
        s = scores[cand]
        if len(cand) <= SUGGESTIONS or int((s > scores[target]).sum()) < SUGGESTIONS:
            return k + 1
    return len(word) + 1


def gpt2_scores(name: str, items, limit_words: set[str]):
    """Open-vocabulary log P of each word in C under a Hugging Face causal LM, from the sentence's
    original text (case and punctuation kept)."""
    from transformers import AutoModelForCausalLM, AutoTokenizer

    tok = AutoTokenizer.from_pretrained(name)
    model = AutoModelForCausalLM.from_pretrained(name, torch_dtype=torch.float32).eval()
    total, count = 0.0, 0
    for text, words in items:
        enc = tok(text, return_offsets_mapping=True)
        ids = [tok.bos_token_id] + enc["input_ids"]
        offsets = [(-1, -1)] + enc["offset_mapping"]
        with torch.no_grad():
            lp = torch.log_softmax(model(torch.tensor([ids])).logits[0].float(), -1)
        for word, start, end in words:
            if word not in limit_words:
                continue
            s = 0.0
            for t in range(1, len(ids)):
                a, b = offsets[t]
                if a < end and b > start:  # token overlaps the word (its leading space comes with it)
                    s += float(lp[t - 1, ids[t]])
            total += s
            count += 1
    return total, count


def run(args):
    scorer = le.Scorer(args.checkpoint.resolve(), int8=args.int8)
    device = args.device or default_device()
    scorer.model = scorer.model.to(device)
    ng = bs.NGram(le.NGRAM, le.LEXICON)
    ng_words = [None] * len(ng.uni)
    for w, i in ng.ids.items():
        if ng_words[i] is None:
            ng_words[i] = w
    arpa = Arpa(args.arpa) if args.arpa else None
    vocab = [w for w, i in scorer.ids.items() if i >= scorer.n_specials and ng.ids.get(w) is not None]
    if arpa:
        vocab = [w for w in vocab if w in arpa.index]
    vocab.sort()
    C = len(vocab)
    c_index = {w: i for i, w in enumerate(vocab)}
    nn_ids = np.array([scorer.ids[w] for w in vocab])
    ng_ids = np.array([ng.ids[w] for w in vocab])
    ar_ids = np.array([arpa.index[w] for w in vocab]) if arpa else None
    prefix_index = (vocab, np.arange(C))
    print(f"shared vocabulary C: {C:,} words (ours {len(scorer.ids) - scorer.n_specials:,}, table {len(ng.uni) - 2:,}"
          + (f", ARPA {len(arpa.words):,}" if arpa else "") + f", device {device})", flush=True)

    for name in args.sets:
        started = time.time()
        items = list(sentences(load_set(name)))
        if args.offset:
            items = items[args.offset:]
        if args.limit:
            items = items[: args.limit]
        jobs = []  # (context, word)
        for _, words in items:
            ws = [w for w, _, _ in words]
            for i, w in enumerate(ws):
                jobs.append((ws[:i][-16:], w))
        tallies = {k: Tally() for k in ["ngram", "ours", "blend"] + (["arpa"] if arpa else [])}
        total_cost = 0
        oov = 0
        for b in range(0, len(jobs), 256):
            chunk = jobs[b:b + 256]
            nn = neural_batch(scorer, [c for c, _ in chunk], device=device)
            for row, (context, word) in enumerate(chunk):
                total_cost += len(word) + 1
                t = c_index.get(word)
                if t is None:
                    oov += 1
                    for tally in tallies.values():
                        tally.cost += len(word) + 1
                    continue
                ours = nn[row][nn_ids]
                ngv = ngram_distribution(ng, context)[ng_ids]
                blended = (1 - WEIGHT) * ngv + WEIGHT * np.maximum(ours, le.FLOOR)
                tallies["ngram"].add(ngv, t, word, prefix_index)
                tallies["ours"].add(ours, t, word, prefix_index)
                tallies["blend"].add(blended, t, word, prefix_index)
                if arpa:
                    tallies["arpa"].add(arpa.distribution(context)[ar_ids], t, word, prefix_index)
        n = len(jobs)
        print(f"\n{name}: {len(items):,} sentences, {n:,} words, {100 * oov / n:.1f} % outside C "
              f"({time.time() - started:.0f} s)")
        print(f"  {'model':8s} {'perplexity':>10s} {'top-1':>7s} {'top-3':>7s} {'keystrokes saved':>17s}")
        for k, t in tallies.items():
            print(f"  {k:8s} {math.exp(-t.logp / t.words):10.1f} {100 * t.top1 / t.words:6.1f}% "
                  f"{100 * t.top3 / t.words:6.1f}% {100 * (1 - t.cost / total_cost):16.1f}%")
        if args.gpt2:
            total, count = gpt2_scores(args.gpt2, items, set(vocab))
            print(f"  {args.gpt2:8s} {math.exp(-total / count):10.1f}   (open vocabulary: an upper bound over C; "
                  f"{count:,} words)", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--sets", nargs="*", default=["enron", "taskmaster", "tatoeba"])
    parser.add_argument("--arpa", type=Path)
    parser.add_argument("--gpt2", help="a Hugging Face causal LM name, e.g. gpt2")
    parser.add_argument("--offset", type=int, default=0, help="skip the first N sentences (for disjoint dev/test)")
    parser.add_argument("--limit", type=int, help="sentences per set (for a quick look)")
    parser.add_argument("--device", default=default_device())
    parser.add_argument("--int8", action="store_true", help="evaluate 8-bit quantized weights")
    run(parser.parse_args())


if __name__ == "__main__":
    main()
