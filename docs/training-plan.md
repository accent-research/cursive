# Training our own swipe models (plan, 2026-11-11)

Goal: replace FUTO's swipe weights and the ExecuTorch runtime with our own models, trained from public, permissively licensed data and run through Core ML. Lives in this repo under `training/`, but nothing in `training/` is part of the app build.

Status (2026-11-12): **phase 0 done** (see `training/README.md`); **phase 1 harness built**: `cursive_train.evalset` writes the test sets and our models' emissions, and `CursiveTests/SwipeModelEvaluationTests` decodes them with the app's beam search and lexicon, next to FUTO's encoder through ExecuTorch (`training/README.md` → "Comparing with FUTO"). **Phase 2's first run beats FUTO** (2026-11-12, below). Still to do in phase 1: the device baseline re-measure, and a Python beam search for the per-epoch metric (greedy top-1 for now).

## Targets (all must hold before Cursive switches)

| Area | Target | Baseline to beat (FUTO `honorable_sturgeon` via ExecuTorch) |
|---|---|---|
| Accuracy, English QWERTY | top-1, top-3 and top-10 ≥ FUTO's on the `swipe-1` test split, both models run through the **same** harness, lexicon and beam search | Paper, encoder only: 92.54 / 97.33 / 98.54 %; with the QWERTY decoder: 93.30 / 97.97 / 99.16 %. Re-measure FUTO in our harness; that number is binding, the paper's is a cross-check. |
| Accuracy, KASROZ (the main alternative layout) | top-1 ≥ FUTO's on the KASROZ swipes in `swipe-5`, with KASROZ kept out of training for this comparison | Paper: 97.68 % (2,804 swipes; that they're in `swipe-5` is likely but unconfirmed, see phase 0) |
| Accuracy, unseen layout | top-1 ≥ FUTO's on the ClearFlow swipes in `swipe-5`, with ClearFlow kept out of training for this comparison | Paper: 96.84 % (11,028 swipes) |
| Accuracy in context (user, 2026-11-12: the shipped model is context-aware) | top-1 and top-3 ≥ FUTO's on all three sets scored in context: our encoder with our context model against FUTO's encoder with `chosen_planarian`, both through the keyboard's context search (`context` mode of the harness) | FUTO in context, full sets: swipe-1 92.64 %, KASROZ 96.56 %, ClearFlow 96.35 % top-1 (+3.8, +1.8, +2.6 points over isolated) |
| Accuracy, real use | Not worse than FUTO on the user's own kept swipes (`SwipeSampleStore`), judged by unseen words | Re-measure at the time |
| Per-swipe time on the iPhone 14 Pro Max | Encoder + search, p50 and p95, shorter than FUTO's | ~9 ms total (encoder 4.5, search 4.9), Release, 2026-11-10 |
| Keyboard memory | Footprint after swiping lower than FUTO's | 33.3 MB, of which ~18 MB is ExecuTorch/XNNPACK |
| Compile and load | **No swipe ever waits for model compilation**, cold or warm (see "Core ML and compile time") | ExecuTorch: load 2 ms, first swipe a little slower than later ones |

**Measured baseline in our harness (2026-11-12)**, FUTO's encoder, the app's lexicon with each set's missing words added at frequency 0, encoder-only search: swipe-1 test (49,208) **88.88 / 95.73 / 97.91 %** top-1/3/10; KASROZ (1,047 English swipes without distance codes) **94.75 / 98.76 / 99.71 %**; ClearFlow (11,514) **93.71 / 98.98 / 99.50 %**. These are the numbers to beat. With FUTO's search as published (strict CTC, no capitals cost: `CURSIVE_EVAL_SEARCH=plain`) swipe-1 is 89.35 %, so the keyboard's two tweaks cost ~0.5 points on this data; the rest of the gap to the paper's 92.54 % isn't the added words (top-1 on words the lexicon has is 89.6 %) and is most likely our much larger lexicon (more near-identical rivals). FUTO's encoder may have seen KASROZ and ClearFlow in training; ours (swipe-1 only) hasn't.

**Double-letter fix (2026-11-12) moved every number above and below:** the keyboard's search let a double letter read from one emission earn the length bonus, so "latter" beat "later" (79 of 79 swipes) and "soon" beat "son". After the fix, top-1 isolated / in context: FUTO swipe-1 89.48 / 93.34 %, KASROZ 95.61 / 97.04 %, ClearFlow 95.90 / 97.14 %; ours (reproduce) swipe-1 **91.91 / 94.25 %**, KASROZ **96.18 / 97.23 %**, ClearFlow 94.68 / 96.97 %. These are the binding baseline now. **FUTO now leads on ClearFlow** (+1.2 isolated, +0.2 in context): the multi-layout run has to close that. The tables below are from before the fix.

**Error breakdown** (`cursive_train.errors`, from the per-swipe ranks the harness writes; before the fix): on swipe-1, 61–67 % of misses are the right word ranked 2–3 (what context and ranking fix), ~20 % ranked 4–10, 13–19 % not in the top 10. A third of the "not in top 10" misses are distance-coded or outlier swipes (likely bad data, 3 % of the set); on clean swipes top-1 is ~1 point higher. Ours loses half as many words from the top 10 as FUTO (563 vs 1,029). Most-missed words are short and frequent (is, of, to, in, the): one-key or two-key swipes, where the path carries little information. 5–6-letter words are the weakest length band for both.

**First full run, `configs/reproduce.json`** (2026-11-12; 636K parameters, swipe-1 train only, 120 epochs on the RX 9070 in 5.1 h, best dev CTC at epoch 112; `runs/reproduce/20261112T163321Z`), against FUTO, full sets, top-1/3/10:

| Set | FUTO isolated | Ours isolated | FUTO in context | Ours in context (FUTO's context model) |
|---|---|---|---|---|
| swipe-1 test | 88.88 / 95.73 / 97.91 | **91.39 / 97.16 / 98.86** | 92.64 / 97.07 / 98.27 | **93.65 / 97.86 / 98.96** |
| KASROZ (unseen by ours) | 94.75 / 98.76 / 99.71 | **95.80 / 99.04 / 99.81** | 96.56 / 98.85 / 99.71 | **97.04 / 99.33 / 99.81** |
| ClearFlow (unseen by ours) | 93.71 / 98.98 / 99.50 | **94.57** / 98.91 / **99.51** | 96.35 / 99.17 / 99.53 | **96.49 / 99.19 / 99.57** |

Every isolated and in-context number is ahead except ClearFlow top-3 isolated (−0.07, a handful of swipes). The search constants are still FUTO's, tuned for FUTO's encoder, so retuning for ours can only help. Context gains less for ours (+2.3 points on swipe-1 against FUTO's +3.8): more of what context fixes, our encoder already gets right. Still open for the switch: the device targets (time, memory, Core ML compile) and our own context model.

**Harness check against the paper (2026-11-12):** FUTO's search as published (`plain`), isolated, with other word lists (`CURSIVE_EVAL_LEXICON`): the top 162K words of `en-US.tsv` by count (the paper's lexicon size), and only the test sets' 13K words. Top-1/3/10, FUTO → ours:

| Set | Top 162K words | Test words only |
|---|---|---|
| swipe-1 test | 91.05 / 96.75 / 98.36 → **93.04 / 97.88 / 99.12** | 93.80 / 98.44 / 99.42 → **95.02 / 98.96 / 99.68** |
| KASROZ | 96.18 / 99.33 / 99.71 → **97.42 / 99.43** / 99.62 | 97.71 / 99.71 / 100 → **97.99 / 99.81** / 100 |
| ClearFlow | **95.70** / 98.91 / 99.45 → 95.28 / **99.06 / 99.61** | **97.19** / 99.43 / 99.72 → 96.36 / **99.48 / 99.85** |

FUTO's inputs are right: with a paper-sized lexicon its swipe-1 top-10 is 98.36 % (paper 98.54) and top-1 91.05 % (paper 92.54; the remaining gap is likely the paper's own word list, which we don't have). Most of the earlier gap to the paper was our lexicon's size. Our lead on swipe-1 (+1.2 to +2.5 points top-1) and KASROZ holds with every lexicon; **on ClearFlow, ours only leads with the app's lexicon**: with smaller lexicons FUTO's top-1 is 0.4–0.8 points ahead (ours still ahead on top-3 and top-10). Possible cause (untested): ours trained on QWERTY only; FUTO's training data or augmentation may have covered more layouts, so it generalises better to an unseen one. The ClearFlow target needs a run trained on several layouts (KASROZ and ClearFlow still held out), or random-layout augmentation.

Model size may exceed FUTO's (635K parameters) if it buys accuracy and stays within the time and memory targets.

## Data (all fetched by script, never committed)

- `futo-org/swipe.futo.org` (Hugging Face, **MIT**): `swipe-1` (~1.04M English QWERTY swipes, `train`/`dev`/`test` JSON Lines at the dataset root, ~5 % filtered out) and `swipe-2`…`swipe-5` (28k–59k each, single unfiltered `train` file; filter by the `distance` field). Fields: word, sentence, canvas size, orientation, points `(t, x, y)` normalised. Key geometry is in `swipe-5/layouts/*.json` (normalised key centres and radii) for qwerty, **clearflow**, **kasroz**, azerty, dvorak, qwertz and others.
- `futo-org/swipe-negatives` (Hugging Face, **Apache-2.0**): 128 similar-shaped words per English word; only needed for the optional decoder or a trained scoring head.
- Text for our own context language model: permissive only for a neural model; an n-gram table may also use share-alike text (it's a data file, user 2026-11-12, see phase 6). No share-alike sources such as Wikipedia text: the weights' license would be unclear. **C4** (`allenai/c4` `en`, ODC-By, already used for word weights) is the source: running web text, closer to what people type than books, and usable for both an n-gram model and a neural one. ~150M words per shard, so 32–64 of the 1,024 shards (10–20 GB, streamed) give billions of words. Google Books Ngram's 2- and 3-grams (CC BY 3.0) were sized and ruled out (2026-11-12): 589 shards of ~0.4 GB (~230 GB) for 2-grams, 6,881 (~2.7 TB) for 3-grams, and book text. **Contamination:** FUTO's prompts are Wikipedia sentences, and web text copies Wikipedia, so drop C4 documents containing any evaluation sentence before training, or the in-context scores flatter our model.
- **Never** FUTO model outputs: anything trained or tuned on them is a FUTO "Derivative Model". FUTO's model is used only as a measured baseline.
- The user's own swipes: evaluation only. They may go to the user's own training machines (user, 2026-11-11), but **must not be visible to Anthropic**: a Claude session copies or analyses them only after asking the user and getting a yes each time (otherwise never reads, prints or quotes them); they live outside the repo (path in the gitignored `training/remote.env`, e.g. `CURSIVE_PERSONAL_SWIPES`); scripts that touch them print only aggregate numbers (counts, accuracy, timings), never words, sentences or paths, including in error messages; deleted when no longer needed.

`training/fetch-training-data.sh` (same style as `scripts/fetch-dictionary.sh`): pinned Hugging Face revision (commit hash) and SHA-256 per file, into the gitignored `training/data/` (inside the repo on every machine, user 2026-11-12; ~6.8 GB plus ~0.6 GB of caches).

What's actually in it (2026-11-12, after our preprocessing; `uv run python -m cursive_train.stats`):
- swipe-1: 924,879 / 53,373 / 49,208 usable train / dev / test swipes. ~1.5 % are single-point taps (one-letter words) and are dropped, as the app's decoder needs two points too.
- swipe-5: **KASROZ 1,058 swipes** (not the paper's 2,804: only part of them was released), ClearFlow 11,677, plus small sets for the other layouts. 2,708 dual-finger swipes are dropped.
- `distance` holds codes, not distances, at 100001–100004 (100004 = dual-finger; the others are undocumented). They're ~2 % even of swipe-1, which FUTO filtered, and up to 10 % of swipe-2…5. Kept in the caches; each config decides (`max_distance`, `keep_distance_codes`).
- Words carry punctuation ("lava.", "Don't"); labels drop punctuation that isn't a key on the layout, and swipes with other off-layout characters (digits, accents on QWERTY) are dropped.

## Method (from arXiv 2606.25247)

Reimplement in PyTorch, then scale. The paper specifies:
- Encoder: 1D temporal conv net (2 → 128 channels, kernel 7, dilations 1, 2, 3, 5, 8), DCT spatial head (N = 8–16) that scores against the key centres given as input, so the layout is an input; 32 output steps; CTC over key slots + blank.
- Blank gate (Appendix J): per step, keys get log softmax(z) + log λ (softmax over the keys), blank gets log(1 − λ), λ = sigmoid of a linear layer (both heads zero-initialised); plus an under-emission penalty 0.05 · max(0, target length − Σλ)².
- Details found in the paper's HTML version (implemented in `training/cursive_train/`): ConvNeXt-style 1-D blocks (dilated depthwise conv, BN, 1×1 expansion with GLU, global response norm, 1×1 projection, squeeze-excite, residual), 2× adapter (stride-2 conv + BN) to 32 steps; input features from a 7-tap order-2 Savitzky–Golay filter inside the model (x, y, velocity, acceleration, speed, curvature); AdamW betas (0.9, 0.999), weight decay 1e-4, 5 % warmup, cosine to 2e-5, clip 1.0, dropout 0.1. Our adapter widens to 256 channels, which gives 636K parameters (FUTO: 635K); the paper doesn't give the width.
- Augmentation (Appendix C), applied to path and keys together: y-scale U(0.75, 1) (skipped above three rows), x-scale U(0.85, 1), shear U(−0.05, 0.05), flips p = 0.5, rotation over [0, 2π) with rejection, bounded translation, time reversal p = 0.1. Run on the GPU.
- Training: AdamW, base LR 1e-3, cosine schedule, 120 epochs, batch 1024 (decoder: 100 epochs, batch 2048).
- Decoding: trie-constrained beam, width 100, pruning (γp, βp) = (0.186, 1.139), rescoring γ = 0.105, λf = 0.050, β = 2.488 (English).

Not specified, to be found by experiment: swipe-filtering thresholds, coordinate normalisation, translation bounds, tuning search ranges. Expect the first reproduction to land a point or two short.

Our own changes on top: a model-size sweep (below), training on `swipe-2`…`swipe-5` too (layout variety), and Neural Engine-friendly ops only (FUTO's export left `cumsum`, `atan2`, `where`, `log_softmax` outside the delegate; do such steps in Swift preprocessing or replace them).

## Model-size sweep (finding the Core ML sweet spot)

Accuracy should rise with size and then level off, while Neural Engine time stays nearly flat until the model is big enough to fill it, then climbs; memory and cold compile time grow with size. The sweep finds where these cross.

- **Sizes:** about 0.3M, 0.6M (FUTO's size), 1.2M, 2.5M, 5M, 10M parameters, scaling width first (128 → 192 → 256 → 384 channels), then depth (5 → 7 → 9 blocks). Same data, augmentation, epochs and seed; the best two re-run with another seed to see the noise.
- **Each size, against FUTO's metrics** (same harness as "Evaluation"): top-1/3/10 on `swipe-1` test, KASROZ, ClearFlow, the user's swipes.
- **Each size, on the iPhone 14 Pro Max via Core ML** (fp16, fixed shapes): encoder time p50/p95 on the Neural Engine and on the CPU-only copy, keyboard footprint after load and after swiping, model file size, cold and warm load/compile time, and the share of ops running on the Neural Engine.
- **Output:** one table and a plot of top-1 against Neural Engine time and against memory, written up in `docs/decisions.md`. Pick the smallest model within ~0.2 points top-1 of the best that meets every target; the CPU-only copy must also be fast enough for the first swipes after a cold start (if a big model's CPU copy is too slow, a small model can serve as the CPU fallback instead).
- Run the sweep on the fastest training machine available; a 10 % data pilot on the M1 first to check the trend before full runs.

## Evaluation

- **Fast metric during training** (Python): validation CTC loss plus a Python trie beam search over the `dev` split.
- **Binding comparison** (Mac): both models through the app's Swift decoder (`CursiveKeyboardKit` beam search and lexicon, each test set's words added to the trie as the paper did): FUTO's `.pte` through ExecuTorch, ours through Core ML. Reported: top-1/3/10 on `swipe-1` test, KASROZ, ClearFlow, the user's swipes.
- Beam-search constants are retuned for our model on `dev` against the true words only.
- **Error breakdown** (after the first full run): split top-1 misses into "true word ranked 2–3" (ranking or layout ambiguity, which context should fix) and "not in the top 10" (the encoder missed; more data or a bigger model might help). FUTO's 97.9 % top-10 against 88.9 % top-1 on swipe-1 suggests most misses are of the first kind.
- **In context too** (user, 2026-11-12; built the same day as the harness's `context` mode): FUTO's swipes were prompted words from Wikipedia sentences, and each record keeps `sentence` and `word_idx`, so the preceding words can be rebuilt (minus skipped words). Score each set twice: words in isolation (comparable with the paper, and shows the encoder alone) and with the preceding words through the app's context model (`.withContextModel`), which is how the keyboard really runs. Context shrinks differences between encoders, so the isolated score stays the binding one; the context score shows how much of the gap context closes. The sentences are CC BY-SA text: fine for local evaluation, never bundled or used to train our context model.
- Every run writes a manifest: git commit, dataset revision, config, seed, metrics, wall time, hardware. Results summarised in `docs/decisions.md`.

## Core ML and compile time

- Export: PyTorch → `coremltools` → `.mlpackage`; Xcode compiles it to `.mlmodelc` at build time. Fixed input shapes (64 path points, 64 key slots), so nothing is recompiled for a new shape. fp16 weights; check fp16 accuracy against fp32 on the test split.
- The first load on the Neural Engine compiles the model for that chip. The system caches the result, but the cache can be cold after a reboot, an app update or an iOS update. Plan: when the keyboard appears, load a **CPU-only** copy at once (fast, no Neural Engine compile) and start the Neural Engine load in the background; swipes use whichever is ready, switching when the Neural Engine copy is. `computeUnits = .cpuAndNeuralEngine`, so Core ML can fall back.
- Measure on the device: cold load (after reboot and after reinstall), warm load, first-swipe time, p50/p95 per swipe, footprint, and whether Neural Engine memory counts toward the extension's limit. Check in Xcode's Core ML performance report / Instruments that every op runs on the Neural Engine.

## App integration

- Keep the encoder's interface FUTO-shaped (CTC emissions over key slots + blank) so the beam search, touch calibration and ranking work unchanged; a `SwipeEncoder` protocol with FUTO and Cursive implementations.
- A debug setting switches between them for side-by-side testing on the phone; FUTO stays the default until every target holds.
- The swap removes ExecuTorch only when nothing else uses it: FUTO's context LM (`chosen_planarian`) is also a `.pte`. The memory target therefore needs our own context LM (Core ML, or a memory-mapped n-gram table needing no runtime); running without one is ruled out (the shipped model is context-aware, user 2026-11-12). Optional: our own QWERTY decoder (+0.8 points top-1 in the paper).
- Where our weights live: not in git. Proposed: a release asset on the repo's GitLab, uploaded by the user or by Claude with the user's OK each time (needs `glab`, authenticated by the user), and fetched by `scripts/fetch-swipe-deps.sh`, pinned by SHA-256. The download address comes from a gitignored config while the server is private (no private host names in the repo); move the assets to a public host when the repo goes public. A repo migration (e.g. to GitHub) moves the git history and tags but not the release files: keep the files and their SHA-256s, re-upload them to the new host, and only the download address changes. Reproducible from the training scripts either way. **Open: weights license** (Apache-2.0 like the repo is the obvious choice) and credit for the MIT dataset in Acknowledgements.

## KASROZ layout option (and ClearFlow)

KASROZ is the main alternative layout (user, 2026-11-11): FUTO's layout, found by scoring about 800,000 candidate layouts with their encoder plus travel time, and the most accurate layout in their paper (97.7 % top-1 vs 92.9 % for QWERTY). ClearFlow uses the same key grid with a different letter assignment and comes almost for free once KASROZ works.

- The encoder takes the layout as input, so a new letter layout needs no retraining. Key geometry: `kasroz.json` / `clearflow.json` from the dataset (5 rows, 4-6-6-6-4 grid, vertical space bar in FUTO Keyboard).
- App work: a layout setting; key placement for shift, delete, return, space and the number/symbol switch; tap typing and typo correction need key neighbours from the geometry, not QWERTY assumptions; long-press variants; UI tests.
- Training: KASROZ and ClearFlow both held out for the FUTO comparison; a later run may train on them for best accuracy, judged on held-out sessions.
- License (checked 2026-11-11): `kasroz.json` is FUTO's own layout, published in the MIT dataset; no separate license statement for the arrangement, so credit "KASROZ layout by FUTO" in About and keep FUTO's name for it. Optional before an App Store release: ask FUTO for a one-line confirmation (the user's call). ClearFlow's site says that layout is public domain, free for any keyboard; credit it too.
- Later, optional: our own layout from the same kind of search FUTO used for KASROZ (synthetic swipes through each candidate layout, scored by our encoder, plus travel time; hill-climbing over key swaps). It would be ours outright and tuned to our model.

## Training machines

One code base: **PyTorch** on every machine (ROCm on the RX 9070, MPS on Macs); `coremltools` converts the result for the Neural Engine. No MLX (decided 2026-11-11: it would need a second implementation and has no direct path to Core ML). Python environment: `uv` with `training/pyproject.toml` and a lock file; the PyTorch build (ROCm or MPS) chosen per machine.

- **Apple-silicon Mac (16 GB):** enough for one full FUTO-sized run (estimated 12–36 h, unmeasured), Core ML export and checks. Too slow for sweeps or a language model.
- **Linux, RX 9070 (16 GB):** sweeps and the language model. Setup to document in `training/README.md`: ROCm with gfx1201 (RDNA 4) support and the matching PyTorch ROCm wheel, user in the `render` and `video` groups, `rocminfo` / `torch.cuda.is_available()` check, `sshd` with key-only login, `tmux` for long runs. Core ML conversion runs on Linux, but checking the result needs a Mac.
- **A second Apple-silicon Mac (48 GB), if available:** PyTorch MPS training plus local Core ML and Neural Engine checks. Setup: Remote Login (key-only), Xcode command-line tools, `uv`, keep awake during runs (`caffeinate`).

**Connecting.** `training/remote.sh` reads `training/remote.env` (**gitignored**; `training/remote.example.env` is the committed template). It holds an SSH host alias (the real host name, user and key stay in `~/.ssh/config`), the remote checkout directory and the backend (`rocm` or `mps`). Commands: `sync` (rsync the git-tracked files of `training/`), `setup` (create the environment, fetch the data on the remote), `train <config>` (inside `tmux`), `status`, `pull` (copy `runs/` back). No host names, addresses or network details in the repo.

## Phases

0. **Setup:** `training/` skeleton, `uv` environment, data fetch script, remote scripts, M1 smoke test on 10 % of the data to measure time per epoch. Count `swipe-5` swipes per `layout` to confirm the KASROZ swipes are there (the paper says the ten non-ClearFlow layouts each have under 3,000, and KASROZ had 2,804, but doesn't say they were released).
1. **Baseline:** Python data pipeline and fast metrics; FUTO measured through the Swift harness on `swipe-1` test, KASROZ and ClearFlow; device baseline re-measured.
2. **Reproduce** the FUTO-sized encoder from the paper; target within a point of the baseline.
3. **Core ML:** export, Swift `SwipeEncoder` integration behind the debug switch, device measurements including cold compile.
4. **Improve:** model-size sweep (see above), extra data, KASROZ/ClearFlow runs; pick the model that meets every target. First, a **learning curve** to see whether we're data-limited: the reproduce config on 25 % and 50 % of swipe-1 (~1.3 h and ~2.6 h on the RX 9070) against the full run. If top-1 is still rising at 100 %, more data helps (synthetic swipes first; collecting from others is shelved); if it has levelled off, effort goes into model size, ranking and context.
5. **KASROZ layout** in the app, then ClearFlow (can start any time: FUTO's encoder already handles both).
   **Done 2026-11-12:** `cursive_train.export_coreml` (coremltools 9, ML Program, fixed shapes, FUTO's interface: `path` [1,2,64], `keys` [1,64,2], float `mask` [1,64] → `log_probs` [1,32,65]; `log_sigmoid` added as a custom op). The reproduce model at fp16 is **1.36 MB** (fp32 2.62 MB) and scores the same through the harness as PyTorch (swipe-1 top-1 91.92 vs 91.91 %, KASROZ −2 swipes, ClearFlow +16). Raw outputs differ on ~0.6 % of swipes even at fp32: the curvature feature (turn angle wrapped to ±π, clamped to ±2) flips sign at sharp reversals on tiny float differences, a discontinuity in the feature itself. Harmless here; for a future architecture, sin/cos of the turn would be continuous (needs retraining). Still to do: Swift `SwipeEncoder` integration behind the debug switch, and device measurements.
6. **Context LM** of our own, required for the switch (user, 2026-11-12); R&D runs alongside phases 2–4, since it doesn't depend on the encoder. Steps: (a) the harness's `context` mode (done, 2026-11-12); (b) a C4 text pipeline (pinned shards, streamed, contamination filter, vocabulary from the lexicon); (c) an n-gram model (word pairs and triples, pruned, smoothed with stupid backoff or Kneser-Ney, quantised into a memory-mapped table like the lexicon, a small Swift lookup). N-gram tables count as data files (user, 2026-11-12), so besides C4 they may come from share-alike conversational text such as OpenSubtitles, which is closer to typing than web text: the table is then released CC BY-SA, attributed, and shipped unencrypted. Check each source's license first (OpenSubtitles' subtitle text has rights of its own), and compare a C4 table with a conversational one in the harness. The neural model (d) still trains on permissive text only; (d) a small neural model like FUTO's (16-word context, tied embeddings over a ~32K vocabulary) trained on the RX 9070, through Core ML; **(b)–(c) first results (2026-11-12):** `cursive_train.ngrams` streams pinned C4 shards (`training/c4-shards.txt`, SHA-256 checked), drops documents sharing any 8-word run with the evaluation prompts (~170 per shard), counts with `<s>` sentence starts and the dictionary as vocabulary (4.9 % of tokens unknown), and writes a memory-mapped stupid-backoff table read by `NGramModel` (Swift). Tuned on a fifth of swipe-1 dev (`swipe1-dev` set, never reported), our encoder, top-1 in context: FUTO's `chosen_planarian` 94.87 %; n-grams from 1 shard (70 MB) 95.49 %, 16 shards 95.66 % (84 MB, pairs ≥ 10, triples ≥ 20) / 95.74 % (173 MB, ≥ 4 / ≥ 6) / 95.79 % (286 MB, ≥ 2 / ≥ 3). Best settings: context weight α 0.4 with the encoder-only search constants (FUTO's context-tuned constants were worse with n-grams), and scoring sentence starts (+0.2). Test sets with the 173 MB table, top-1 in context: swipe-1 ours **95.26 %** (FUTO encoder 94.40 %; with `chosen_planarian` 94.25 / 93.34), KASROZ 97.33 % (FUTO 97.90), ClearFlow 97.35 % (FUTO 97.82). Next: shrink the table (18-bit ids, 4-bit scores, entropy pruning), measure memory-mapped footprint on the phone, a conversational table once a share-alike source passes its license check, then the neural model (d) to compare. (e) compare (c) and (d) with `chosen_planarian` in context, plus size, memory and time on the phone, and pick one. Retune the context search constants (`alpha` and the rest) for our encoder and LM together. Then remove ExecuTorch; optional decoder.
7. **Switch:** Cursive models by default, FUTO removed, `LICENSES.md` and About updated (the "powered by" notice goes, but the thanks to FUTO stays near the top of About), decision logged. `docs/privacy.md` only changes if what is read or stored changes (it shouldn't).

## Also to remember

- Oldest supported iPhone (A13 under the current iOS): its memory limit and Neural Engine speed may differ; measure there before shipping widely.
- Touch calibration and ranking weights in "Adapt to my swiping" were fitted to FUTO's output; recheck after the switch and drop saved results tied to FUTO (bump `formatVersion`).
- Python dev tools (PyTorch, coremltools, numpy, `uv`; BSD/MIT/Apache) go in `LICENSES.md` → build tools when they land.
- Disk: the dataset, augmented caches and checkpoints need several GB per machine; checkpoints and runs stay out of git.
- Determinism: fixed seeds and pinned versions so a published model can be rebuilt.
