# Cursive — design notes (2026-11-09)

## Name
**Cursive** — swiping is handwriting on glass. Repo: private self-hosted GitLab for now (the remote URL lives only in local git config, not in the repo). Local checkout: `~/the folder sync/Documents/Projects/apple-dev/cursive`.

## Goal
Personal-use iOS swipe-to-text keyboard for an iPhone 14 Pro Max. Zero telemetry. Uncensored vocabulary (Apple's keyboard filters some words/combinations; that was a motivator).

## Decisions so far
- **Full Access stays OFF.** iOS then blocks network access for the keyboard extension and blocks writes to the shared App Group container. That gives an OS-enforced "keyboard can't phone home" guarantee. Accept losing haptics (custom haptics require Full Access).
- **Distribution:** enrolled in the paid Apple Developer Program (1-year provisioning instead of 7-day free sideload). Personal use only for now.
- **Swipe engine plan:**
  1. Start with FUTO Swipe models plus our own permissively licensed dictionary-constrained beam search (avoids FUTO's GPL `swipe-library`).
  2. Log the user's own swipes on-device from day one as a personal test set.
  3. Train our own encoder on FUTO's MIT-licensed 1M-swipe dataset plus synthetic swipes (smooth curves between key centers plus noise); switch once it matches FUTO on the personal test set. Then Cursive can be fully FOSS.
- **FUTO Swipe details:**
  - Models: encoder (~635K params, layout-agnostic, CTC), QWERTY decoder (~300K), context LM (~1.5M, ~6.25 MB). ExecuTorch `.pte` format → needs ExecuTorch runtime built for iOS. Architecture described in arXiv 2606.25247.
  - `swipe-library` (C++ inference + beam search): GPL. Models: FUTO Model Weights License (attribution required). Dataset: MIT.
  - Most residual swipe errors are out-of-vocabulary words → a personal dictionary is the biggest accuracy win.
  - Keyboard extensions have a tight memory limit; FUTO models are small enough.
- **Fallback engine idea:** simple SHARK2-style shape matcher over a word list (faster to build, lower accuracy).
- **UI scaffold option:** KeyboardKit (MIT; swipe/autocorrect are Pro-only, so we'd add our own).

## Swipe capture and decoder feasibility (2026-11-10)

### What exists now
- `KeyboardView+Swipe.swift` tells taps from swipes, records the path (normalised 0–1 over the key area, plus seconds since touch-down, coalesced touches for full sampling rate), and draws the trail (`SwipeTrailView`).
- Decoder seam: `SwipeDecoder` protocol (`SwipePath` + letter-key frames + the sentence's previous words → ranked candidates) in `SwipePath.swift`; `KeySequenceDecoder` is the fallback stub.
- **The real decoder (2026-11-10):** `FUTOSwipeDecoder` = FUTO encoder → `CTCBeamSearch` over the memory-mapped `Lexicon` → rerank with `ContextLanguageModel`. See "Decoder implementation" below.
- Opt-in "Adapt to my swiping" (`SwipeSampleStore`, replaced the swipe log 2026-11-11): confirmed swipes as a personal training and test set; see `requirements.md` → Adapt to my swiping.

### Option A: FUTO Swipe models via ExecuTorch, our own beam search
**Where things come from**
- Models: Hugging Face `futo-org/futo-swipe` (whole repo 20.9 MB). Needed: encoder `honorable_sturgeon/model_fp32.pte` (635K params, 2.65 MB fp32; fp16 / mixed exports ~2.5 MB are mentioned in its `metadata.json`). Optional: QWERTY-English decoder `magic_macaw/model_fp32.pte` (304K params, 1.25 MB fp32, 0.65 MB fp16) and context LM `chosen_planarian` (~1.5M params, 6.25 MB). Encoder input: path resampled to 64 points `[1,2,64]` plus up to 64 key centres and a mask; output: CTC log-emissions `[1,32,65]` (64 keys + blank) over 32 time steps. The layout is an input, so our own key geometry plugs straight in.
- Runtime: ExecuTorch (`github.com/pytorch/executorch`), shipped for Apple platforms as prebuilt `.xcframework`s through Swift PM (branch `swiftpm-<version>`). Products: `executorch` (core), `backend_xnnpack`, `backend_coreml`, `kernels_optimized`, `kernels_quantized`, … Needs iOS 17+ (we target 27.2), and `-all_load` or per-library `-force_load` so backends/kernels register. Swift API: `Module(filePath:)`, `Tensor<T>`; documented as experimental, and `Module` isn't thread-safe (run it on one serial queue).

**Licenses (checked 2026-11-10)**
- ExecuTorch: BSD License, 3-clause form ("For ExecuTorch software", © Meta Platforms and others). Binary redistribution must reproduce the notice → acknowledgements screen.
- XNNPACK (pulled in by the XNNPACK backend): BSD 3-clause form, © Facebook and Google. Same notice requirement. Other third-party code bundled in the xcframeworks (e.g. pthreadpool, cpuinfo, flatbuffers) must be listed from the release's notices before we ship.
- Models: **FUTO Model Weights License 1.0**. Use, copying, redistribution and derivative models allowed for any purpose, commercial included. Conditions: show end users "powered by "FUTO Swipe" technology" somewhere reasonable (settings/About), no use of FUTO's marks beyond that, keep notices intact, pass the license on with any derivative, mark modified weights as modified. Licence ends automatically on breach (30-day cure once) or if we claim the weights infringe a patent. Texas law. **Important for our own-encoder plan:** a "Derivative Model" includes any model trained on *outputs* of FUTO's weights, so our encoder must be trained only on the MIT dataset and synthetic swipes, never distilled from FUTO's model, or it inherits this license.
- `swipe-library` (FUTO's C++ inference + beam search): GPL-3.0-or-later. Still avoided. The paper (arXiv 2606.25247, CC BY 4.0) describes the decoding algorithm and its scoring formula, which is enough to write our own.
- Dataset: MIT (training only).

**Binary size**
- Models: 2.65 MB encoder, +1.25 MB decoder (fp32); about half that in fp16.
- Runtime: core is advertised at ~50 KB; kernels and the XNNPACK backend add more. No published figure for an iOS build with XNNPACK; expect low single-digit MB of code. `-all_load` can drag in unused kernels, so prefer `-force_load` on just the libraries we use. **Measure** in the spike.

**Memory against the keyboard limit**
- Apple doesn't publish the limit ("varies from model to model"; exceeding it gets the extension killed). Community figures range from ~30 MB (iOS 8/9) to ~48–70 MB today. Treat ~40 MB as the working budget and profile on the iPhone 14 Pro Max with Instruments.
- Weights: ~4 MB fp32 for encoder + decoder, ~2 MB fp16; ExecuTorch can memory-map the `.pte` (clean pages, cheap). Activations are tiny (32–64 steps × 128 channels). Runtime working set should be a few MB.
- **The dictionary is the real risk.** FUTO's own dictionary loader uses ~98 MB; an independent iOS keyboard that ships FUTO Swipe (voiceiq-dictation, GPL) replaced it with a 5.2 MB memory-mapped trie. A naive Swift trie of objects/dictionaries for 160K words would also be tens of MB. Plan: build a compact, array-based trie (or DAWG) at pack-build time and `mmap` it read-only from the App Group or bundle.
- Context LM (6.25 MB) is optional and can wait.

**Speed**: Pixel 4, single-threaded ExecuTorch + XNNPACK: encoder 1.5 ms, whole swipe with width-100 beam search 2.1 ms (big core) / 10 ms (little core). An A16 is faster than either.

**Beam search in Swift**: practical. CTC prefix beam search constrained to the trie: 32 steps × beam 100 × ~26 children ≈ 80K score updates per swipe, well under a millisecond with flat arrays and no per-step allocation. The paper's recipe: width 100, length-aware pruning `s_ctc / max(d,1)^γp + βp·d`, then rescoring with length-normalised CTC + λf·log(frequency) + β·length (+ optional α·LM). Unit-testable against our logged swipes.

**Accuracy** (paper, English QWERTY, width 100, lexicon 162K words): encoder only 92.5–92.9 % top-1, 97.3–97.5 % top-3; with the decoder 93.3–93.5 % top-1, ~98 % top-3. The iOS port above reports 91.7 % top-1 on 4,931 real swipes.

### Decoder implementation (2026-11-10)
- **Lexicon** (`CursiveKeyboardKit/Lexicon/`): `LexiconFormat` (layout), `LexiconBuilder`, `Lexicon` (read-only `mmap`). A breadth-first trie over a–z keys; spellings hang off the nodes where words end, most frequent first, with 0–255 log-scale frequencies. Keys drop apostrophes, hyphens, periods and accents, so "dont" reaches "don't", "its" reaches its/it's and "cafe" reaches "café". Built at development time by `scripts/fetch-dictionary.sh`, which compiles `scripts/dictionary/BuildLexicon.swift` together with the app's own format files (one implementation, reusable later for Files import). Contents: SCOWL sizes ≤ 70 plus size-80 words with ≥ 50,000 Ngram uses: 173,320 words, 358K nodes, 7.0 MB, built in < 1 s. Output `CursiveKeyboard/Lexicon/en-US.lexicon` (gitignored, bundled with the keyboard).
- **Beam search** (`CTCBeamSearch`): our own CTC prefix beam search from the report's description; each beam is a lexicon node, width 100, the report's length-aware pruning and rescoring `log P_ctc / L^γ + λ·frequency + β·L (+ α·log P_lm)` with FUTO's tuned values from `scoring.json` (encoder-only set, or the `chosen_planarian` set when context is used). Assumption: the frequency term uses the 0–255 value directly. Two additions of ours: **double letters** — the encoder's output is peaky (one frame per key passed, blank elsewhere), so strict CTC can't make "ll" from one pass over L and preferred "helo"; one emission may now stand for a double letter at a cost of −1.5 (log prob). Such a doubled letter doesn't count towards the scoring length (fixed 2026-11-12: it had earned β per letter, more than the penalty, so "latter" beat "later" and "soon" beat "son" whenever the frequencies were close). **Capitalised spellings** sharing a key with a lowercase one score −1.5 ("hill" over "Hill"; book counts favour names). Both tuned on synthetic and simulator swipes; γ, λ, β, α can now be retuned per user (item 11).
- **Context model** (`ContextLanguageModel`, FUTO `chosen_planarian`, 6.25 MB, + `vocab.txt`): interface undocumented, found by probing: `forward(tokens [1,16] int64, hashes [1,16,2]) → [1,16,16]`, causal, right-aligned, 0 = padding, token id = vocab line + 1; `get_embeddings` returns tables, and the next-word logit is h · E₀[id] + b₁[id] (checked: "I don't" → have/think/want/know, "thank you very" → much). The hash input only matters for out-of-vocabulary tokens and FUTO's hash is unknown, so context starts after the last unknown word, and unknown candidates get log P = −12. It has no sentence-start behaviour (empty context predicts "a, and, the"), so with no usable context the decoder skips it and uses the encoder-only weights.
- **Context:** `SwipeContext.words(before:)` takes the current sentence's words before the cursor (up to 16); the keyboard passes `documentContextBeforeInput`.
- **Results** (macOS harness, M1, optimised): FUTO's sample swipe → "computer"; synthetic swipes right for hello, letter, coffee, pizza, book, off, add, tell, boss, don't, fuck's, sake; its → it's after "I think"; ~4 ms per swipe (encoder ~2 ms, search ~0.8 ms, context ~1.1 ms). Ambiguous same-path pairs (to/too, feel/fell) need the suggestions bar. In the iPhone 14 Pro Max simulator (Debug build): "Hello world" swiped correctly; footprint 11.2 → 19.5 MB after load, ~29 MB after swiping. **On the device** (Release, iPhone 14 Pro Max, 2026-11-10): ~9 ms per swipe (encoder 4.5, search 4.9), 32 MB with 45 MB headroom.

### Option B: SHARK2-style shape matcher (pure Swift)
- No runtime, no model license, nothing to download beyond the word list. Templates come from our own key geometry, so any layout works.
- Accuracy is clearly lower. The FUTO paper's SHARK2 baseline (tuned, same lexicon and validation split): **80.1 % top-1, 90.5 % top-3, 94.5 % top-10**, against 92.9 / 97.5 / 98.6 % for the FUTO encoder alone. On other layouts the gap is wider (JCUKEN 59 % vs 83 %).
- Memory: templates for 160K words can't be precomputed naively (100 points × 2 floats × 160K ≈ 128 MB); compute them lazily after pruning by start/end key and path length, so it stays small. Speed is fine with pruning.

### Recommendation
Go with **Option A**, encoder first (decoder as a cheap add-on, context LM later), with our own Swift trie-constrained CTC beam search over a memory-mapped compact trie. It is ~13 points better top-1 than SHARK2, fast, and its license cost is an acknowledgement line. Keep `SwipeDecoder` so a SHARK2 matcher can still be added later as a fallback or baseline.

Before committing to it, a **one-day spike** (needs the user's OK to download ExecuTorch's Swift package and the two `.pte` files, ~4 MB):
1. Add ExecuTorch (core + XNNPACK + the kernels the `.pte` needs) to `CursiveKeyboardKit`; check it builds with `APPLICATION_EXTENSION_API_ONLY` and Swift 6, and record the size added to the `.appex`.
2. Run the encoder on a logged swipe in the keyboard on the iPhone; record time per swipe and memory footprint (Instruments → Allocations / VM Tracker).
3. If the runtime proves too big or awkward, fall back to porting the encoder to Core ML (convert from the published architecture — 2 → 128 channels, kernel 7, dilations [1,2,3,5,8] — with weights read out of the `.pte`; that's a Derivative Model under the FUTO license) or to Option B.
Record every item in `LICENSES.md` and in the app's About screen (`Cursive/Acknowledgements.swift`; FUTO attribution + license texts) before it ships.

### Spike results (2026-11-10)
Downloaded with the user's OK: FUTO `honorable_sturgeon/model_fp32.pte` (sha256 `725242ba…`) and `magic_macaw/model_fp32.pte`, plus ExecuTorch **1.6.0** prebuilt xcframeworks from the official SwiftPM package's binary targets (`executorch`, `backend_xnnpack`, `kernels_optimized`, `kleidiai`, `threadpool`; checksums matched `Package.swift`). Both `.pte` files are XNNPACK-delegated, with ~15 portable ops left over (cumsum, atan2, where, log_softmax, …), so `kernels_optimized` is needed too.

Wiring: `scripts/fetch-swipe-deps.sh` downloads the binaries (pinned versions and SHA-256s; ExecuTorch 1.6.0, FUTO repo revision `315d4258…`) into gitignored folders — frameworks in `ThirdParty/ExecuTorch/`, linked into `CursiveKeyboardKit` with `-all_load -lc++ -framework Accelerate`; encoder bundled as `CursiveKeyboard/SwipeModels/honorable_sturgeon_fp32.pte` with FUTO's license file next to it. `FUTOEncoderDecoder` (in `CursiveKeyboardKit`) memory-maps the model, does FUTO's preprocessing (60 Hz then 64 points; coordinates mapped so the letter rows span 0–1, Q…P at x 0.05…0.95), runs the encoder and greedy-decodes the CTC output. No dictionary or beam search yet. A debug readout in the top bar shows load time, per-swipe time and memory. Builds cleanly under Swift 6 with `APPLICATION_EXTENSION_API_ONLY`; ExecuTorch's module only adds umbrella-header warnings.

| Measurement | Result |
|---|---|
| Release device binary, `CursiveKeyboardKit` | 7.1 MB (5.2 MB `__TEXT`), was ~0.5 MB → ExecuTorch ≈ +6.5 MB code |
| Model in the `.appex` | +2.65 MB (fp32; FUTO also publishes fp16 at 2.5 MB) |
| Whole app (Release, unsigned) | 15 MB |
| Model load in the keyboard (simulator) | 11 ms |
| Per swipe, simulator on M1 | first 14.1 ms (10.1 ms network), then ~5 ms (4.6 ms network) |
| Keyboard footprint, simulator | 11.2 MB idle → 14.9 MB after load → 27 MB after the first swipe, then flat |
| iPhone 14 Pro Max (Release, iOS 27.2.1) | load 2 ms, 15.0 → 15.5 MB; after swiping 33.3 MB, ~5.9 ms per swipe (5.8 ms network) |
| Keyboard memory limit on the iPhone 14 Pro Max | **≈ 77 MB** (footprint + `os_proc_available_memory`: 15.5 + 61 and 33.3 + 44) |
| Greedy output (no dictionary) | "help" for a rough h-e-l-o swipe, "comper" for "computer": plausible, needs the trie beam search |

**Findings**
- It works in a keyboard extension with Full Access off: no network, no shared-container writes, loads from the extension's own bundle.
- The cost is memory more than size: ~18 MB on top of the bare keyboard on the device (15.5 → 33.3 MB), almost all of it on the first inference (XNNPACK repacks the fp32 weights and sets up its workspace and thread pool). The measured limit on the iPhone 14 Pro Max is ~77 MB, so 44 MB is left for the dictionary, suggestions and UI: comfortable, but the trie should still be memory-mapped, and older or smaller iPhones may have a lower limit. Things to try: the fp16 export, a single-threaded XNNPACK threadpool, `-force_load` on just the backend/kernels instead of `-all_load`, and a selective-ops ExecuTorch build from source (cuts the 6.6 MB `kernels_optimized` archive down to the ~15 ops used).
- Latency is not a concern: ~6 ms per swipe on the A16, and beam search adds well under 1 ms.
- **Verdict:** Option A is viable on the target phone. Next: the dictionary-constrained beam search in Swift over a memory-mapped trie, then try the fp16 model and a single-threaded threadpool to trim the 18 MB.
- Rough edges: Xcode's MCP "Run" didn't reinstall the app after the project changed, and the simulator kept the old keyboard process alive; reinstall with `simctl install` and kill the keyboard process when testing keyboard changes.

### Sources
- Models and license: huggingface.co/futo-org/futo-swipe (model card, `LICENSE.md`, `honorable_sturgeon/metadata.json`)
- Project page: swipe.futo.tech; library: gitlab.futo.org/keyboard/swipe-library (GPL-3.0-or-later)
- Paper: arXiv 2606.25247 (decoding recipe, latency, accuracy, SHARK2 baseline)
- ExecuTorch iOS docs: docs.pytorch.org/executorch/stable/using-executorch-ios.html; `LICENSE` in github.com/pytorch/executorch; XNNPACK `LICENSE` in github.com/google/XNNPACK
- Keyboard memory: Apple, "Creating a custom keyboard" → Limit memory usage (no figure given); community figures (Stack Overflow, React Native docs: 48 MB)
- iOS port reference (GPL, read only, nothing copied): github.com/Srini-B/voiceiq-dictation PR 33

## Learning feature design (conservative)
- Learn only words tapped from suggestions or seen N times; never learn tokens containing digits.
- Skip learning in sensitive fields (see private mode in `requirements.md`).
- Store in the extension's own container; `isExcludedFromBackup = true`; file protection `completeUntilFirstUserAuthentication`.
- Editor to view/delete/clear learned words; global "learn nothing" toggle; decay of unused words.
- No model fine-tuning; user dictionary + unigram/bigram frequency boosts only. (Revisited 2026-11-10: on-device swipe personalisation is on the backlog, roadmap item 11.)

## License notes
- Apple Developer Program License Agreement §3.3: keyboard extensions must work without network access; keystroke logging must be disclosed and used only for keyboard function.
- Apple can revoke certificates at will; either party can terminate with 30 days' notice; $50 liability cap; developer indemnifies Apple.
- Xcode agreement §2.2.B: personal, non-commercial sideloading explicitly allowed; any breach terminates automatically; provisioning collects Apple Account, Mac hardware ID, device UDIDs.
- Avoid beta iOS on the daily phone (diagnostics collection + confidentiality terms).

- See `LICENSES.md` for the full inventory.
- **Great Vibes** font (SIL OFL 1.1, © 2010 The Great Vibes Pro Project Authors), added 2026-11-09 in `Design/Fonts/GreatVibes/` with its `OFL.txt`. Used only to generate the app icon's C as vector outlines; not shipped in the app.

## Verification ideas
- `rvictl -s <UDID>` on the Mac to mirror iPhone traffic; confirm zero traffic from the keyboard/container while typing.
- Settings → Privacy & Security → Analytics & Improvements → turn off "Share with App Developers".

## Next steps
1. ~~Xcode project: container app + Custom Keyboard Extension target, `RequestsOpenAccess = NO`.~~ Done 2026-11-09 (`Cursive.xcodeproj` at the repo root).
2. ~~Verify on device what the extension can read from the shared App Group container without Full Access.~~ Done 2026-11-09: read works, write doesn't. See the architecture section in `requirements.md`. Probe removed 2026-11-09.
3. ~~Settings path app → keyboard.~~ Done 2026-11-09 for key repeat: `Shared/KeyboardSettings.swift` (part of `CursiveKeyboardKit`) in the App Group defaults; app writes, keyboard reads in `viewWillAppear`. Add new settings (theme, etc.) as fields there.
4. ~~Tap-only keyboard working on device, with the in-keyboard settings panel skeleton.~~ Closed 2026-11-11 (user): in daily use on the iPhone.
5. ~~Swipe path capture~~ Done 2026-11-10 (stub decoder, trail, opt-in log). Next: the ExecuTorch spike, then FUTO encoder + our own beam search (see "Swipe capture and decoder feasibility").
6. ~~Long-press behaviour.~~ Done 2026-11-09: word delete on held backspace, character pop-ups, space-bar cursor (see `requirements.md` → Long press).
7. Dictionary: ~~base word list with weights~~, ~~memory-mapped lexicon, beam search, context model~~ (2026-11-10; see "Decoder implementation"). ~~Suggestions bar~~ (2026-11-10: `SwipeSuggestions` model + `SuggestionBarView`, wired in `KeyboardViewController+Suggestions.swift`). ~~Learning store, settings and the keyboard settings panel~~ (2026-11-10). ~~Privacy manifests~~, ~~next-word predictions~~, ~~device tests~~ (2026-11-10; results in `decisions.md`). ~~Autocorrect~~ (item 8, 2026-11-10). ~~Personal dictionary with Files import/export~~ (2026-11-10; see `requirements.md` → Personal dictionary and learning). Next: full dictionaries from Files (item 10).
8. Suggestions bar, spacing/punctuation/capitalization, ~~personal dictionary~~ (2026-11-10), private mode, ~~themes~~ (2026-11-11, Light/Dark Mode themes and an editor in the app; see `requirements.md` → Themes; Solarized, Gruvbox, Nord and Dracula added the same day).
   - ~~Suggestions while tap-typing~~ (2026-11-10: `TypingSuggestions`, completions + corrections in the bar, tap to use; switch in the app). ~~Automatic correction~~ (2026-11-10: `Autocorrection`, see `requirements.md` → Suggestions bar).
   - ~~**Autocorrect for tapped typing**~~ (built 2026-11-10; tune thresholds after a device test) (added 2026-11-10 after the first device test): tapped words are inserted as typed today, so typos stay in the text. Plan: on space, check the finished word against the lexicon (and learned words); if unknown, rank lexicon words by key-distance-weighted edits plus frequency and context-model score, replace when confident (with the original offered in the suggestions bar, and backspace right after reverting it), never in sensitive fields. The typo guard's neighbour table and near-miss search are a starting point.
   - ~~**Correction strength**~~ (built 2026-11-12: Cautious 120/30, Balanced 120/15 (the default), Eager 100/5; see `decisions.md`; try Balanced and Eager on the device and settle the default) (backlog, 2026-11-10): one three-step choice next to "Correct typos automatically" instead of sliders (user: individual numbers are too in the weeds). Cautious = today's tuning (minimum score 120, lead 30); Balanced = a smaller lead, so close calls like "cadrt" → "cadet" get fixed, at more risk to slang; Eager = closer to the system keyboard, leaning on undo. Calibrate each step on the real dictionary (the calibration words in `decisions.md`) before shipping, and decide after more device use whether retuning the default is enough.
9. **All iPhone and iPad models** (added 2026-11-10): every device that runs the current iOS/iPadOS release (Cursive targets the current release, not older ones). Today the targets are iPhone only (`TARGETED_DEVICE_FAMILY = 1`).
   - Universal app and keyboard (`TARGETED_DEVICE_FAMILY = 1,2`).
   - iPad layouts: bigger keyboard with its own key geometry, the floating (phone-sized) keyboard, landscape, Stage Manager / windowed app sizes, and behaviour with a hardware keyboard attached. Swipe on the full-size iPad keyboard may need a layout-aware coordinate mapping for the FUTO encoder.
   - Smallest and largest iPhone screens (extend `KeyboardLayoutTests` past 375/430 pt), Dynamic Island vs notch.
   - Memory: the keyboard-extension limit was ≈ 77 MB on the iPhone 14 Pro Max; older or smaller devices may allow less. Measure on the oldest supported iPhone and iPad; levers are the fp16 model, a single-threaded XNNPACK pool and a smaller dictionary size tier.
   - Memory peaks to watch (2026-11-12, after fixing the per-switch leak; `decisions.md`): an app switch holds the old and new keyboards for a moment (~10 MB peak in the simulator), and "Adapt to my swiping"'s background retune adds ~7 MB with a full swipe store (`SwipeRetuneMemoryTests`). Neither builds up, but both sit on top of the baseline. If the keyboard is still killed for memory (look for "exceeded mem limit" in `sudo log collect --device-udid …` over USB), check these first: the retune could run on fewer swipes or only while the keyboard is idle, and the swipe trail's full-size drawing layer could be dropped while hidden. `KeyboardMemoryUITests` + `footprint`/`heap` measure a run of app switches.
   - A simulator test matrix for unit and UI tests (UI tests hard-code iPhone 14 Pro Max key positions today).
10. **Long stretch: dictionaries from Files** (added 2026-11-10; one option for all extra vocabulary and languages, no separate "language packs" or downloads).
   - The container app imports a dictionary file picked in Files, shows what it detected (format, word count, whether it has weights) for confirmation, compiles it to the keyboard's trie format and writes it to the App Group; the keyboard reads it. Export too, so dictionaries and the personal dictionary can be moved.
   - Done for the personal dictionary (2026-11-10): `WordListFile` detects and parses every format below (plus macOS text replacements and Wiktionary JSON Lines) and keeps weights; `PersonalDictionary.importPlan` dedupes, ranks by weight and caps at 10,000. Still to do for full dictionaries: compile in the app (`LexiconBuilder` with real frequencies, `LexiconFormat.frequencies`) to a `.lexicon` in the App Group that the keyboard memory-maps as an extra lexicon (no 10,000 cap, no keyboard-side build), per-dictionary on/off, `.zip`/`.gz` unpacking, Hunspell affix expansion, and a memory check on the device. User-facing source list with licenses: `docs/dictionaries.md`.
   - Formats to accept (most real-world files are one of these): plain word lists (one per line); two-column word + number text (tab, space or comma; optional header; the number may be a count, a rank, a per-million rate or a Zipf value, detected and normalised); Android AOSP/LatinIME `.combined` (`word=…,f=…`, weights 0–255; the format HeliBoard-style dictionaries use); Hunspell `.dic` + `.aff` (needs affix expansion; no weights); Gboard personal-dictionary export. Binary AOSP `.dict` files maybe later. Files without weights get rank- or size-based defaults, and personal learning fills in.
   - Another language also needs a keyboard layout and swipe-model support (FUTO's encoder is layout-agnostic, but each layout needs its coordinate mapping), so the Files dictionary is enough for extra English vocabulary right away, and for other Latin-alphabet QWERTY languages once that mapping exists.
   - The user supplies and licenses the files; the app distributes nothing, so share-alike sources (e.g. Wiktionary-derived lists) are fine there. The app never downloads anything.
11. ~~**Learn from swipes: on-device personalisation of the swipe decoder**~~ Closed 2026-11-11 (user): steps 1–2 stay as built (used only while they beat FUTO), no further work; our own models (item 13) are the way forward. (backlog, 2026-11-10; user idea). The swipe log becomes the training data, renamed "Learn from my swipes" (off by default, opt-in, deletable, like learning). Labels come free: the word kept after a swipe (top choice, or the alternative picked) once the next word is finished with it unchanged, as the typo guard already checks.
   - Constraint: everything runs in the keyboard extension. The app can't read the keyboard's container, and the keyboard only runs while it's on screen (no background tasks), within ~77 MB (32 MB used today). So work in small chunks while the keyboard is open and idle, and save progress.
   - Viable steps, cheapest first:
     1. **Retune decoding weights** (frequency, context-model and length weights in `CTCBeamSearch`) per user by replaying confirmed swipes. Cache each swipe's encoder output (~32 × 27 floats, a few KB) so a replay is only the ~5 ms search. Pure Swift.
     2. **Personal touch calibration**: compare each confirmed swipe's path with the ideal path through the word's key centres and learn this user's systematic offsets (per key region), applied to new paths before encoding.
     3. **A small output adapter**: a 27 × 27 correction (plus bias) on the encoder's per-step letter scores, trained in Swift on the cached outputs; learns personal confusions (say, i for o). Tiny, cheap to train, easy to reset.
     4. **Fine-tuning the encoder itself** (research): the encoder is small (2.6 MB fp32, ~0.65 M parameters), so weights, gradients and optimiser state (~10 MB) would fit, but it needs ExecuTorch's on-device training and a training export from FUTO's PyTorch weights (check they're published), plus guarding against overfitting a few hundred swipes. A personally fine-tuned model is a FUTO "Derivative Model"; fine as long as it never leaves the phone (the license's "mark as modified" applies if distributed).
   - **Outcome (2026-11-11): see `swipe-adaptation-findings.md`.** Steps 1 and 2 built and kept in the app (used only while they beat FUTO on held-out swipes; on the user's first 639 swipes of 212 words neither did). Step 3 built, overfit (it turned "far" into "fat"), and removed; the code is in git history up to `08b5201`. Step 4 not pursued.
   - **Step 1 built (2026-11-11)**, plus the data collection all steps share: see `requirements.md` → Adapt to my swiping and `decisions.md`. Replay uses stored candidate score parts rather than re-running the search from cached emissions (no context text stored, microseconds per evaluation); the emissions and resampled path are stored too, for steps 2–3. Next: tune on the device once 100+ swipes are kept, then step 2 or 3. Device data (2026-11-11) already shows the case for step 3: consistent misreads ("brown" read as "Brian" by 6.6 nats of CTC log prob) that ranking weights can't overturn.
   - Every step needs a held-out slice of the user's own swipes to check it actually helps (keep the change only if top-1 improves), a reset switch, and a `docs/privacy.md` update (stored swipe shapes become persistent personal data; still never leaves the phone, label stays "Data Not Collected"). This revisits the earlier "no model fine-tuning" line under the learning design.
12. ~~**Demote rejected words automatically**~~ (built 2026-11-11; see `requirements.md` → Suggestions bar → Automatic demotion; tune on the device) (backlog, 2026-11-11; user). Today "Suggested less" is manual (`LearnedWords.demoted`, a fixed `demotedPenalty` of 3.0 in `FUTOSwipeDecoder`). Add automatic signals: a swiped word replaced by an alternative from the bar, a recalled swipe corrected later, a swiped word deleted with the one-tap backspace and swiped again into a different word, an autocorrection undone (the correction counts against, the original for), and a suggestion shown but passed over for another. Keep a small per-word "rejected" count with decay (e.g. halve after a week without rejections) and turn it into a graded penalty capped at the manual one, so one slip never buries a word and use (being kept) cancels it out. Start per word (not per swipe shape or typo). Same rules as learning: off with learning, never in private mode or sensitive fields; show auto-demoted words under "Suggested less" so they can be restored; `docs/privacy.md` update (a new count per word). Count only rejections where the user picked something else, not plain deletions while editing a sentence.

13. **Our own swipe models in Core ML** (added 2026-11-11): train an encoder (and later a context LM) from FUTO's public MIT data, beat FUTO on accuracy, time and memory, drop ExecuTorch, add a KASROZ layout option (and ClearFlow). Plan and targets: `docs/training-plan.md`.
14. **Revisit the alternate layouts (open question, user 2026-11-12):** with every key's secondary on a hold (letters, 123 and #+= layers), is it still worth having two alternate layers? Options to weigh: one combined symbols layer, or keeping both but trimming what the #+= hold alternates carry. Decide after living with the current layout for a while.
15. ~~**Neater settings**~~ (built 2026-11-13: the main screen lists areas, each with its own page; see `decisions.md`) (backlog, user 2026-11-12): the app's settings expose too many controls at once for a regular user. Keep every control for opinionated users, but tuck the fine-grained ones away (e.g. an "Advanced" section or sub-pages per area) so the main screen shows only the everyday choices with sensible defaults. Go through the current settings, group them, and decide with the user what stays on top.
16. **Multilingual support (backlog, user 2026-11-12).** Layouts and languages are separate problems:
   - **Layouts** are mostly app work. The encoder takes key positions as input, so a new layout needs no retraining (ours, trained on QWERTY only, scores 95.8 % top-1 on KASROZ, which it never saw). Needed: key placement, tap-typing neighbours from the geometry, long-press variants (overlaps item 13's KASROZ work). Training on many or random layouts would make the encoder sturdier on unseen ones.
   - **Languages** are mostly data work, one set per language: a dictionary with weights (word list plus frequencies), a context model (ours or FUTO's are English-only), and a mapping of accented letters to keys (é on the e key, the way punctuation is dropped today; layouts with their own ü or ß keys just have more key slots). One encoder can serve every Latin-alphabet language, but FUTO's data is overwhelmingly English (swipe-2…5 have ~4.9K German, ~2.5K French, ~1.8K Spanish, ~0.7K Polish swipes, against ~1M English), so it may lean towards English letter patterns: measure per language on those swipes before assuming it's fine; synthetic swipes from word lists are the fix if not.
   - **Size:** the English dictionary is 7.3 MB and a neural context model ~6 MB, so ~10–15 MB per extra language (more for n-grams). Ship English; other languages come in through Files (item 10), which then needs to accept context models too, or a small set of bundled languages if the size is acceptable.
   - **Text sources:** mC4 (C4's multilingual version) for word weights and context-model text in 100+ languages; check its license per language before use.
   - **Which language:** iOS gives `Locale.preferredLanguages` and each keyboard's declared `PrimaryLanguage` (the globe menu lists keyboards by it, so the usual design is one keyboard entry per language), plus `textDocumentProxy.documentInputMode` as a per-field hint. None needs Full Access. Mixing two languages in one sentence: search both dictionaries side by side (the decoder already searches extra lexicons) and let context pick.

17. ~~**Left-handed and one-handed keyboard**~~ (built 2026-11-13; see `requirements.md` → Layout and `decisions.md`) (user, 2026-11-13): a Hand setting that mirrors the controls, and a one-handed keyboard narrowed toward that hand.
## Versioning (2026-11-11)
- **One version for everything.** `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are set once, at the project level in `project.xcproj`; targets never override them. Apple rejects a keyboard extension whose version differs from its app's. The About screen shows the version, the build number and the git commit.
- **Simple numbered releases:** `0.1`, `0.2`, … with no release names. Development happens on the current number: everything until the next milestone is "0.1".
- **When to cut a release (minor version):** when a milestone changes how typing works (the swipe engine, learning, autocorrection behaviour) or another milestone the user names. Cutting a release means: tag the commit `v0.1`, keep its build artifacts (an Xcode archive, outside git), add a dated entry to `docs/decisions.md`, then raise `MARKETING_VERSION` to the next number for further work. First planned cut: when our own swipe models replace FUTO's (`docs/training-plan.md`), if that comes before the public release, 0.1 is cut and work continues as 0.2.
- **1.0 is the first App Store release**, the point where the app is ready for other people's thumbs. The user decides when.
- **Fixes to a cut release**, if one ever needs them, get a third number (`0.1.1`). Not expected before the App Store.
- **Build number** (`CURRENT_PROJECT_VERSION`) stays `1` while nothing is uploaded. Before the first TestFlight or App Store upload, decide how it increases (App Store Connect needs it to go up within a version).

## Tooling
Claude Code on the Mac with Xcode's MCP bridge:
Configured in the repo's `.mcp.json` (Claude Code asks you to approve it on first run). Enable external agents in Xcode → Settings → Intelligence first.

Signing: the Team ID is `DEVELOPMENT_TEAM` in the project file, set the normal way (Xcode's Signing & Capabilities tab).

Code layout: `CursiveKeyboardKit` is an extension-safe framework (embedded in the app, linked by the keyboard) holding the keyboard's views, layout, touch handling, settings and timing (`CursiveKeyboardKit/` plus `Shared/`). The keyboard target keeps only `KeyboardViewController` and its extensions (text-proxy logic) and `KeyboardInputView`. `Shared/` is also compiled straight into `CursiveUITests`. Public API is marked `public`; tests use `@testable import CursiveKeyboardKit`.

Tests: the **Cursive** scheme's test action runs only `CursiveTests` (seconds). `CursiveTests` also compiles the keyboard target's sources, so `KeyboardBehaviorTests` can drive the real `KeyboardViewController` through `KeyboardHarness` (fake text field, fixed settings, throwaway stores; Debug-only seams in `KeyboardViewController+Testing.swift`): add a case there when changing what the keyboard learns, turns down or keeps. the slow UI tests have their own **CursiveUITests** scheme (several minutes). Builds and device installs never run tests. Run the UI tests after touching touch handling, repeat timing or key geometry, and quit any copy of the app you launched by hand first (otherwise the first test fails to terminate it). `CursiveTests` (Swift Testing, hosted in the app) checks every setting at its extremes, storage round trips, the backspace timing math, and the keyboard's geometry (`KeyboardLayoutTests`: real `KeyboardView` laid out at 375/430 pt portrait and 812/932 pt landscape; keys in bounds and not overlapping, 123/#+= third row lined up with shift, key heights, pop-ups inside the headroom). `CursiveUITests` (XCTest) drives the real keyboard in the **iPhone 14 Pro Max** simulator and measures repeat rates, word delete, hold time and cursor speed against what the settings ask for; key positions are hard-coded for that screen, Cursive must be the selected keyboard, and the software keyboard must be showing. The app's debug-only `UITestHook` takes settings and text from launch arguments (`-CursiveUITest YES -keyRepeatRate 40 …`). Check the run destination before running UI tests: adding targets reset it to another simulator once. Measurements are logged as "Measured: …" activities and `CURSIVE-MEASURE` console lines.

Worktrees (another Claude session in a separate checkout): copy the fetched folders (`CursiveKeyboard/Lexicon`, `CursiveKeyboard/SwipeModels`, `ThirdParty/*`) into the worktree rather than symlinking them; Xcode copies a symlinked folder into the keyboard as a subfolder, and the keyboard then finds no dictionary or models (2026-11-12; `KeyboardBundleTests` catches it).

Formatting/linting: `swiftformat .`, `swiftlint`; pipe builds through `xcbeautify`. Install with `brew bundle` (see `Brewfile`). Consider `brew analytics off` (Homebrew sends anonymous install analytics by default).
