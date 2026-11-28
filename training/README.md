# training/

Training our own swipe models (plan: `docs/training-plan.md`). Nothing here is part of the app build. Data, caches, runs and the Python environment are gitignored.

## Setup (any machine)

Needs `uv` (`brew install uv`, or the installer from astral.sh on Linux), `curl`, `shasum` and `git`.

```sh
cd training
uv sync                                  # Python 3.12, PyTorch (MPS on macOS, ROCm on Linux)
./fetch-training-data.sh                 # ~6.8 GB, pinned revision, SHA-256 checked; --small skips swipe-1 train
uv run python -m cursive_train.data      # preprocessed caches in data/cache/ (~1 min)
uv run python -m cursive_train.stats     # counts per source / layout / language
uv run pytest -q
```

## Training

```sh
uv run python -m cursive_train.train configs/smoke.json        # 10 % of swipe-1, 2 epochs: timing check
uv run python -m cursive_train.train configs/reproduce.json    # phase 2: the paper's encoder, 120 epochs
```

Each run writes `runs/<config>/<UTC time>/`: `manifest.json` (git commit, dataset revision, config, seed, hardware, per-epoch metrics, wall time), `log.jsonl`, `last.pt`, `best.pt` (lowest validation CTC loss). `val_greedy_top1` is a quick check only (greedy CTC, no lexicon); the binding numbers come from the app's beam search (phase 1).

Config keys (defaults in `cursive_train/train.py`): `train` / `dev` are lists of source specs, each `{"source": …}` plus optional `layouts`, `exclude_layouts`, `languages`, `max_distance`, `keep_distance_codes`, `session_split` and `fraction` (see `select` in `cursive_train/data.py`); `model` overrides `EncoderConfig` in `cursive_train/model.py`.

## Comparing with FUTO (phase 1)

The binding numbers come from the app's own beam search and lexicon, run in the simulator (public FUTO data only):

```sh
uv run python -m cursive_train.evalset export                                    # data/eval/<set>/, once
uv run python -m cursive_train.evalset emit runs/<config>/<time>/best.pt --name <model>
cd .. && TEST_RUNNER_CURSIVE_EVAL_DIR=$PWD/training/data/eval xcodebuild test -scheme Cursive \
  -destination 'platform=iOS Simulator,name=iPhone 14 Pro Max' -only-testing:CursiveTests/SwipeModelEvaluationTests
```

Sets: swipe-1 test, KASROZ and ClearFlow (English swipes from swipe-5 without distance codes). Each run decodes every set with the keyboard's bundled encoder (Core ML, model `keyboard`; FUTO's encoder through ExecuTorch until 2026-11-13, when it left the app) and with every `emissions-<model>.f32` in the set's folder, prints `EVAL` lines (top-1/3/10, split by words the app's lexicon has and words added for the test), each twice: `isolated` (no context, the binding encoder comparison) and `context` (the words before the target from FUTO's prompt sentence, `context.txt`, through the keyboard's context search and the bundled context model) and writes `data/eval/results/<time>.json`. Options: `TEST_RUNNER_CURSIVE_EVAL_LIMIT=<n>` (first n swipes per set; 500 takes seconds), `TEST_RUNNER_CURSIVE_EVAL_MODELS=keyboard,<model>`, `TEST_RUNNER_CURSIVE_EVAL_SEARCH=plain` (FUTO's search as published, without the keyboard's tweaks), `TEST_RUNNER_CURSIVE_EVAL_CONTEXT=off`, `TEST_RUNNER_CURSIVE_EVAL_LEXICON=<file>` (a `word<TAB>count` list searched instead of the app's lexicon, e.g. the top 162K lines of `ThirdParty/Dictionary/en-US.tsv` to compare with the paper). `TEST_RUNNER_CURSIVE_EVAL_SHOW=<word,…>` prints the candidates for a word's first swipes. Each run also writes per-swipe ranks (`ranks-<model>-<mode>.u8`); `uv run python -m cursive_train.errors` breaks the misses down (rank band, distance codes, length, which model missed). Sets exported before 2026-11-12 lack `context.txt`: rebuild the caches (`python -m cursive_train.data swipe1-test swipe5`) and export again. The full run takes a couple of minutes on the M1. Emissions take ~0.5 GB per model, mostly swipe-1 test; delete old ones from `data/eval/*/`.

## Scoring in Python (any machine)

`cursive_train.beamsearch` is the app's word search ported to Python (same dictionary, settings and ranking as the Swift harness; identical ranks on all 61,769 test swipes, isolated and with an n-gram table, 2026-11-12). Use it for sweeps on many cores; the Swift harness stays the binding check.

```sh
uv run python -m cursive_train.beamsearch --model <name> --checkpoint runs/<config>/<time>/best.pt   # emit, then score
uv run python -m cursive_train.beamsearch --model <name> --ngram ../CursiveKeyboard/Lexicon/en-US.ngram   # in context
uv run python -m cursive_train.beamsearch --model reproduce --compare   # check against the Swift harness's ranks
```

~15 ms per swipe per core: the three test sets take ~2 min on 7 M1 cores.

## Context model (n-grams) and Core ML

```sh
uv run python -m cursive_train.ngrams count --shards 16 --workers 4    # ~5 min per 4 shards on the M1; cached in data/ngrams/counts/
uv run python -m cursive_train.ngrams build --shards 16 --min-bigram 10 --min-trigram 20
uv run python -m cursive_train.export_coreml runs/<config>/<time>/best.pt [--precision fp16] [--emit <name>]
```

`ngrams` streams the C4 shards pinned in `c4-shards.txt` (SHA-256 checked), drops documents overlapping the evaluation prompts, and writes `data/ngrams/*.ngram` for `NGramModel`. Score one through the harness with `TEST_RUNNER_CURSIVE_EVAL_NGRAM=<file>`, `TEST_RUNNER_CURSIVE_EVAL_ALPHA=0.4`, `TEST_RUNNER_CURSIVE_EVAL_CONTEXT_SEARCH=encoder`; tune on `TEST_RUNNER_CURSIVE_EVAL_SETS=swipe1-dev` (exported with the other sets; skipped by default). `export_coreml` writes `data/models/<name>-<precision>.mlpackage`, compares it with PyTorch, and with `--emit` writes Core ML's emissions so the harness can score the converted model.

## Autocorrect evaluation (2026-11-24)

The noisy-channel autocorrect (0.4) is measured on public text with made-up thumb typos, never the user's typing:

```sh
uv run python -m cursive_train.typo_eval     # data/eval/autocorrect/c4-00063.tsv (fetches C4 shard 00063 to ~/.cache/cursive-c4, SHA-256 checked)
```

Then, from the repo root, `TEST_RUNNER_CURSIVE_AUTOCORRECT_EVAL=$PWD/training/data/eval/autocorrect/c4-00063.tsv xcodebuild test … -only-testing:CursiveTests/AutocorrectEvaluationTests` prints typos fixed, typos changed wrongly and correct words changed per strength and typo kind (about 2 minutes), and `TEST_RUNNER_CURSIVE_AUTOCORRECT_TUNE=<same file> … -only-testing:CursiveTests/AutocorrectTuningTests` refits the costs on half the rows, with the user's reported cases as guards (about 10 minutes). The shard is one the context model never counted (it uses shards 0–15).

## Other machines

Copy `remote.example.env` to `remote.env` (gitignored) and set the SSH alias, remote directory and backend. Host names, users and keys live in `~/.ssh/config` only, never in the repo.

```sh
training/remote.sh setup                     # sync, uv sync, fetch data, build caches, check the accelerator
training/remote.sh train configs/reproduce.json
training/remote.sh status
training/remote.sh pull                      # runs/ back to this machine
```

When the remote machine has the same synced repo folder, set `REMOTE_SHARED=1`: `sync` and `pull` are skipped, since the folder sync moves the files (check it has caught up before `train`).

### Linux, RX 9070 (ROCm): setup checklist for a Claude session on that machine

Written 2026-11-12 by the Mac session, for a Claude session started on the Linux machine in the **same synced repo folder** (see `LOCAL.md`, gitignored). Goal: PyTorch on the RX 9070 working, so the Mac session can start and watch runs over SSH with `remote.sh` (`REMOTE_SHARED=1`).

Ground rules for that session (on top of `CLAUDE.md`):
- **No git writes** (commit, checkout, stash, rebase, `git add`): the `.git` folder is synced too, and two machines writing it at once can corrupt it. Leave changes in the working tree and say what changed; the Mac session commits. Read-only git (`status`, `diff`, `log`) is fine.
- **Keep the Python environment out of the synced folder**: run uv with `export UV_PROJECT_ENVIRONMENT=$HOME/.cache/cursive-train-venv` (put it in `~/.bashrc` or equivalent, and use the same path as `REMOTE_VENV`). Never create `training/.venv` on Linux: it would sync to the Mac and clobber the macOS one (ROCm PyTorch is several GB).
- `training/data/` and `training/runs/` sync between machines on purpose (the user's choice): the dataset doesn't need fetching again once the sync has it, and runs show up on the Mac by themselves. Don't delete or rewrite anything there that the Mac created.
- Edit only `training/` and, for findings, `docs/decisions.md` (one dated entry). Avoid editing files the Mac session may be editing at the same time; the sync makes conflict copies instead of merging.
- No host names, IP addresses, user names or other network details in the repo.

Steps:
1. **ROCm**: check what's installed (`rocminfo | grep -i gfx` should show `gfx1201`; `/opt/rocm/.info/version` or `apt list --installed | grep rocm`). The RX 9070 needs ROCm 6.4 or later. Installing or upgrading ROCm needs root: give the user the commands rather than running `sudo` yourself. The user must be in the `render` and `video` groups (`groups`; re-login after `usermod -aG`).
2. **uv**: `curl -LsSf https://astral.sh/uv/install.sh | sh` if `uv` is missing (installs to `~/.local/bin`; ask the user first, it downloads and runs a script).
3. **PyTorch**: `cd training && uv sync`. The lock file pins torch 2.14.1 from the `rocm7.2` index for Linux, plus `triton-rocm`. If the installed ROCm is a different series and torch can't see the GPU, change the index URL in `pyproject.toml` to the matching one on download.pytorch.org (the `rocmX.Y` folders), run `uv lock`, and note it: the lock file is shared with the Mac, so check `uv lock` still resolves for macOS (it does both platforms at once). Torch 2.15's ROCm wheels depend on ROCm's own pip packages (`rocm[device-all]`), which uv couldn't resolve from that index on 2026-11-12; stay on 2.14.x unless that's sorted.
4. **Check the GPU**: `uv run python -c 'import torch; print(torch.__version__, torch.cuda.is_available(), torch.cuda.get_device_name())'` should print `True` and the RX 9070. If it reports no device, `HSA_OVERRIDE_GFX_VERSION` is a last resort, not a fix: report it.
5. **Data**: wait until the sync has brought `training/data/` (`./fetch-training-data.sh` verifies every file and fetches only what's missing or wrong, so it's also the check), then `uv run python -m cursive_train.data --missing` (builds only absent caches).
6. **Tests**: `uv run pytest -q` (all pass on the Mac).
7. **Timing**: `uv run python -m cursive_train.train configs/smoke.json`. Report steps/s and seconds per epoch (in its `runs/smoke/<time>/manifest.json`). M1 reference: ~2 steps/s, 45 s per smoke epoch. Also try bf16 autocast (`torch.autocast("cuda", dtype=torch.bfloat16)` around the forward pass in `train.py`, as a quick local experiment): it was slower on MPS but RDNA 4 may gain a lot. Don't keep the change unless it's faster and the loss curve matches; if kept, make it a config option (`"amp": "bf16"`), default off.
8. **Remote access for the Mac session**: `sshd` running with key-only login (`PasswordAuthentication no`), `tmux` installed, the machine not sleeping during runs. The user sets up the Mac side themself: an alias in the Mac's `~/.ssh/config`, then `training/remote.env` with `REMOTE_HOST=<alias>`, `REMOTE_DIR=<path to the repo folder on Linux>`, `REMOTE_BACKEND=rocm`, `REMOTE_SHARED=1`, `REMOTE_VENV=~/.cache/cursive-train-venv`. Don't write the host or path anywhere in the repo. The Linux login shell isn't POSIX and the sync drops the executable bit, so `remote.sh` sends its commands to the remote's `sh` and runs scripts with `sh` (2026-11-12).
9. **Write up**: add the measured timing under "Measured" below and a dated entry in `docs/decisions.md` (ROCm version, torch build, smoke-test speed, anything that needed changing). Leave the full 120-epoch run to the Mac session or the user.

### Mac (MPS)

- Remote Login on (key-only), Xcode command-line tools, `uv`, `tmux` (`brew install tmux`). Runs are wrapped in `caffeinate -i`.
- More than one remote machine: one env file each, `training/remote.<name>.env` (gitignored, like `remote.env`), picked with `CURSIVE_REMOTE=<name>`: `CURSIVE_REMOTE=<name> training/remote.sh status`. Without it, `remote.env` (2026-11-27).
- Context-model runs on the CI machine (2026-11-28): the C4 word ids live outside the synced folder (`CURSIVE_LM_DATA=~/cursive-train/lm-tokens`, 16 shards, ~4.4 GB, `lm_data tokenize --shards 16 --workers 4` in ~10 min); the 256×4 model fine-tunes at ~3.7 steps/s on MPS (20,000 steps ≈ 1.5 h). `lm_train` empties MPS's allocator cache every 20 steps: without it the varying loss shapes ran it out of memory within 100 steps.

## Measured

- Apple-silicon Mac (16 GB), MPS, FUTO-sized encoder (636K parameters), batch 1024: ~2 steps/s, ~0.5 s per step of which almost all is the model's forward and backward pass (augmentation 3 ms, CTC negligible). A full swipe-1 epoch (903 steps) takes ~8 min, so 120 epochs ≈ 16 h. bf16 autocast, `torch.compile` and `Linear` in place of the 1×1 convolutions were all slower on MPS (2026-11-12).
- RX 9070 (gfx1201), ROCm 7.2.4 runtime, torch 2.14.1+rocm7.2, same model and batch: smoke run (90 steps per epoch) **5.8 steps/s, 15.4 s per epoch** once warm (the first epoch takes ~34 s, MIOpen picking kernels), so ~2.9× the M1; a full swipe-1 epoch ≈ 2.6 min, 120 epochs ≈ 5.2 h. bf16 autocast: 5.8 steps/s, 15.3 s, same losses, so not kept. `cudnn.benchmark` (MIOpen search): 166 vs 171 ms per step. Profile: ~70 % of GPU time in MIOpen's fp32 convolution kernels, mostly the backward pass; the depthwise dilated `Conv1d` (`groups=c`) is the likely culprit, the lead to try for more speed (2026-11-12).
