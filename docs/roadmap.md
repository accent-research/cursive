# Cursive — Refactor, Performance & Research Roadmap (2026-12-05)

Post-`0.5.3` engineering and research plan derived from a full audit of `CursiveTests/` (83 unit-test files), `CursiveUITests/` (9 UI-test files), `CursiveKeyboard/` (30 controller files), `CursiveKeyboardKit/` (58 framework files), and `training/`.

All work remains subject to Cursive's core invariants (`CLAUDE.md`, `docs/requirements.md`, `docs/privacy.md`): `RequestsOpenAccess = NO`, zero networking, App Store privacy label **Data Not Collected**, and evaluation strictly separated between `dev` (tuning) and `test` (held-out reporting).

---

## 1. Test Suite Speed, Isolation & Behavioral Fidelity (`CursiveTests/` — Completed in `0.6`)

### 1.1 Recurring Bug Patterns in Test History
Regressions across `ReportedCornerCaseTests*`, `KeyboardBehaviorTests*`, `AutocorrectBehaviorTests`, `RetroactiveCorrectionTests`, `PairDecodingTests`, and `SplitKeyboardTests` cluster around four boundaries:
1. **Host `UITextDocumentProxy` desynchronization and lifecycle:** non-echoing or lagging host views (`BlindField`), sliding/blank context reports during held word-delete (`BackspaceRepeat`), detached proxy trait reads after `viewWillDisappear`, Safari Private Browsing returning Objective-C `nil` for non-optional `documentIdentifier`, and distinguishing keyboard edits from user cursor taps at the same offset (`ownEditContext`).
2. **Post-word & automatic-space state collisions:** interactions across automatic trailing spaces, manual spaces, smart punctuation (`...` → `…`, `--` → `—`), `Return`, bar picks, and word separators other than space.
3. **Multi-visit accounting & user-model self-poisoning:** repeated revisits to a swiped word (`pick → pick`, `retype → pick`) drifting promotion counts or bigrams, and mistaken splits or correction-off lowercase words (`"i"`) polluting `LearnedWords` / `LearnedPhrases`.
4. **Toy-dictionary vs. real-lexicon skew:** `KeyboardHarness.dictionary` holds 18 words at uniform maximum weight (`count: 1000`), masking frequency skew, plural/possessive collisions, acronyms, and common-word split gravity until tested against `en-US.lexicon` and `en-US.ngram`.

### 1.2 Planned Test Refactors
1. **Gate device benchmarks and exhaustive synthetic sweeps out of PR runs:**
   - Every PR runs `CursiveTests` across all six simulators in the simulator plan and erases them afterward (clearing Core ML's compiled model cache).
   - Keep a fast (~100-decode) smoke check in `TwoThumbSwipeTests.syntheticTwoThumbExperiment` (`CursiveTests/TwoThumbSwipeTests+Hunting.swift`) and gate the full 4,746-decode sweep behind `CURSIVE_TWOTHUMB_BENCH`, matching all other corpus benchmarks.
   - Gate the assertion-free device timing harness in `CoreMLSwipeEncoderTests.swift` (`CoreMLComputeUnitTimingTests` / `CoreMLComputePlanTests`, 8 uncached `MLModel` compilations + 2,400 predictions per simulator) behind `CURSIVE_COREML_BENCH`.
   - Deduplicate scale-invariant `VariantPopupView` checks in `LayoutExtremesTests.swift` (~66 % fewer popup allocations with identical geometry coverage).
2. **Process-wide cached `RealAssets` & encoder-optional typing engine:**
   - Replace per-test re-mappings of `en-US.lexicon`, `en-US.ngram` (and its 174K-word `computeUnigramNormalizer()` loop), `Emoji.tsv`, and ~110 `CoreMLSwipeEncoder` loads in `CursiveTests/TestModels.swift` with cached process-wide singletons loaded from `CursiveKeyboard.appex` (with an internal lock on `CoreMLSwipeEncoder.run` and an optional encoder on `SwipeDecoderEngine` for typing-only tests), replacing silent `#filePath` `guard let ... return` skips with `#require`.
3. **Higher-fidelity `KeyboardHarness` & full `KeyboardTestEnvironment` isolation:**
   - Lay out `controller.inputView` at a non-zero frame by default in `KeyboardHarness.init` and route standard typing through `KeyboardView.tap(at:)` key centres (with automatic `.shift` and `123` layer transitions) so `WordTapBuffer` (`TapContext`), `Outbox`, and shift consumption are exercised end-to-end.
   - Upgrade `FakeTextField`: selection-aware `deleteBackward()`, default `.sentences` autocapitalization option, configurable `textContentType` and nullable `documentIdentifier`, bounded `contextWindow`, `lagSteps` (simulating 1-turn XPC proxy lag), and `typeWithoutFlushing` (exposing async races when typing ahead while `retroWork` or `barWork` is still in flight).
   - Move `learnedPhrases` and `dictionaryChanges` into `KeyboardTestEnvironment` (and route view-controller `UserDefaults.standard` keys through `keyboardDefaults`) so suites run in parallel without shared-state races.
4. **Seeded stateful invariant testing (`KeyboardStateInvariantsTests`):**
   - Switch `PairDecodingTests` to deterministic `SplitMix(seed:)` and run seeded action sequences (taps, swipes, bar picks, backspaces, word deletes, cursor moves, lagged/windowed proxy reports, `endSession`) checking universal invariants: 1-backspace undo idempotence, non-negative learning/session counts, zero learning or session retention in Private Mode / sensitive / blind fields, and zero proxy trait reads after `endSession()`.

---

## 2. Controller State-Machine Consolidation & Bug Fixes (`CursiveKeyboard/` — Completed in `0.6` / `0.6.1`)

### 2.1 Targeted Bug Fixes
1. **Preserve `lastPairRevision` across non-mutating keys (`CursiveKeyboard/KeyboardViewController+KeyboardViewDelegate.swift`):** `resetEditingState(for:)` clears `lastPairRevision` even when `action.keepsTextUnchanged` is true (`.shift`, `.switchLayer`, `.capsLock`, `.emoji`), unlike the other undo records; also clear `lastRetroactiveCorrection`, `deletedSwipe`, `automaticSpaceContext`, `doubleSpacePeriodContext`, `wordDeleteContext`, and `isDeletingWords` in `endSession()` (`+EndSession.swift`).
2. **Clean up `SessionCache` and `pendingPrevious` on retroactive correction (`CursiveKeyboard/KeyboardViewController+Retroactive.swift`):** When word $W_1$ is left uncorrected and word $W_2$ finishes, `learnFinishedWord()` records $W_1$ into `learnedWords`, `sessionCache`, and `pendingPrevious` before async `applyRetroactiveCorrection` lands; when $W_1$ is retroactively replaced, unrecord $W_1$ from `sessionCache` and update `pendingPrevious` (and `learnedPhrases`) to the corrected word. Also allow `applyRetroactiveCorrection` to succeed when the user has already typed the first letter(s) of word $W_3$ by stepping back across the in-progress prefix.
3. **Run 1-word look-back across tap → swipe boundaries (`CursiveKeyboard/KeyboardViewController+KeyboardViewDelegate.swift`):** Trigger `takeUncorrectedWord()` and `scheduleRetroactiveCorrection` when a swiped word follows an uncorrected tapped word, not only when a tapped separator finishes a tapped word.
4. **Full-width iPad key centres (`CursiveKeyboardKit/LetterLayout+Keys.swift`, `KeyboardLayout+Pad.swift`):** Derive `TapContext.keyCentres` directly from `KeyboardView`'s laid-out key positions (and add iPad row stagger awareness to discrete neighbour tables) so full-width iPad layouts (`1.5`-unit Tab, `1.8`-unit Caps Lock, `2.0`-unit Shift) use exact physical centres rather than phone staggers.

### 2.2 Consolidating `KeyboardViewController` into `TypingSession`
Replace ~25 parallel properties scattered across extensions with three explicit value-typed state machines:
- **`FieldSnapshot`:** Snapshot `(documentID, before, after, selectedText, traits)` once per event instead of 12–16 separate XPC `textDocumentProxy` reads per spacebar tap, invalidating `before`/`after` only through a single mutating edit wrapper, and throttling App Group file `stat()` checks (`0.5 s` / `viewWillAppear` / `documentID` change).
- **`BarState` enum:** Replace the 9 coupled suggestion-bar properties (`suggestions`, `isRecalled`, `recalledAfterCount`, `predictions`, `typingSuggestions`, `typedWord`, `typedWordTail`, `selectionSuggestions`, `isConfirmingForget`) with a single sum type and exhaustive `switch` dispatch in `suggestionBar.onSelect`.
- **`UndoableEdit` enum + `TurnHistory` ring buffer:** Unify `pendingWord`, `pendingPrevious`, `uncorrectedWord`, `wordTaps`, `recentSwipes`, and `swipedWords` into `[CommittedTurn]` keyed by `WordPosition`. Committing turn $N$ (tapped or swiped) uniformly drives turn $N-1$ confirmation and look-back, and any replacement runs one shared ledger transaction across `LearnedWords`, `LearnedPhrases`, and `SessionCache`.

---

## 3. Hot-Path Performance, Cold-Start Latency & Idle Memory (Completed in `0.6` / `0.6.1`)

### 3.1 Cold-Start & Background-Jetsam Resilience
When the keyboard extension sits suspended in the background, iOS places it in an idle jetsam band where ~30–40 MB of dirty pages makes eviction likely; if evicted, resuming a backgrounded app with an active text field can hit UIKit's tight remote-keyboard attach deadline (falling back to the system keyboard), and switching back via the Globe key incurs a full cold process start.
1. **Zero-I/O first frame on cold launch (`KeyboardViewController.swift`, `+Settings.swift`, `+Learning.swift`):**
   - Load lightweight `KeyboardSettings` and active `KeyboardTheme` *before* constructing `KeyboardView` so keys are built and themed once (avoiding building default QWERTY + `.amber` in `viewDidLoad` and rebuilding/re-theming in `viewWillAppear`).
   - Keep `KeyboardPanelView` truly lazy — construct and attach it only when the settings button is tapped, rather than unconditionally in `viewDidLoad`.
   - Defer `LearnedWords`, `LearnedPhrases`, `PersonalDictionary`, `DictionaryChanges`, `EmojiHistory`, `OffensiveWordList`, and `setResourceValue(.isExcludedFromBackupKey)` disk I/O off the main thread until after the first frame commits.
   - Start `loadModels()` after `viewDidAppear` (or at `.utility` QoS until first frame commits, promoting to `.userInitiated` afterward or on touch-down) so Core ML load/warm-up and vocabulary setup never contend with drawing the keys.
2. **Shrink idle dirty heap so iOS keeps the suspended process resident longer:**
   - Binary-pack `CursiveContext-vocab` into an `mmap`-able offset/byte table (like `Lexicon`) instead of allocating 32,768 heap `String`s and a 32,768-entry `[String: Int32]` dictionary (~3–4 MB dirty heap saved).
   - Store `NGramModel`'s scalar `unigramNormalizer` in the `CNG3` header at build time instead of scanning 174K vocabulary entries on every cold process start.
   - Drop `NeuralContextModel.cache` (~1.05 MB), `sharedEmojiCatalog`, and `sharedOffensiveWords` in `endSession()` / on `UIApplication.didReceiveMemoryWarningNotification`.

### 3.2 Keystroke & Decode Hot Paths (`CursiveKeyboardKit/`)
1. **Shared zero-allocation Trie-DFS edit walker (`TypingSuggestions.swift`, `LearnedWords+NearMiss.swift`):** Replace `TypingSuggestions.corrections`, `slipAfterEdit` (which allocates ~16,500 `[UInt8]` arrays and performs 40,000+ root-to-leaf trie walks on a 10-letter Tier-2 miss), and `LearnedWords.isNearMiss` with a bounded Trie-DFS cursor walker (as in `Autocorrection+SloppySearch.swift`), plus sorted early-exit in `Lexicon.child(of:letter:)`.
2. **Upper-bound pruning of neural LM calls in `retroactiveCorrection` & `splitReadings` (`Autocorrection+Retroactive.swift`, `Autocorrection+NoisyChannel.swift`):** Rank candidate readings by `P(w_1 | context) + channel + P_ngram(w_2 | w_1)` upper bound first and invoke `NeuralContextModel` only on candidates within margin of the leader (cutting sequential Core ML calls from 80–200 down to 1–5 and halving `NeuralContextModel.cacheSize`).
3. **Eliminate per-word $O(|V|)$ scans & redundant rebuilds:**
   - Replace `Set(userWordBoosts(lexicons).keys)` in `Autocorrection+NoisyChannel.swift` (up to 10,000 `CFStringFold` + trie lookups per spacebar tap) with an $O(1)$ membership check.
   - Update `UserUnigramTable` incrementally instead of rebuilding over all learned and personal words on every confirmed word; rebuild `sessionLexicon` only when `SessionCache`'s OOV spelling list actually changes; cache `suggestedLessWords` across keystrokes.
   - Add an ASCII byte fast path to `LexiconFormat.key(for:)` (skipping `CFStringFold` for ordinary ASCII words), raw UTF-8 slice comparison in `Lexicon.entryIndex(ofLowercased:)`, single-scope `withUnsafeBytes` in `NGramModel`, cached `PitchFrame` / `SwipeLayoutCache` in `KeyboardView.layoutSubviews()`, incremental Catmull-Rom segment caching in `SwipeTrailView`, and stride/float16-safe `MLMultiArray` reading in `NeuralContextModel.distribution`.

---

## 4. Next Research Directions (`0.6` / `1.0` Status & Post-`1.0` Follow-Ups)

- **Shipped by `1.0`:** Priorities 1 (spatial space splits), 2 (`SessionTouchCalibration`), 3 (2-turn marginalized lattice rescoring), 4 (`lm-256x4-end` + punctuation revision), 5.3a (beam frequency look-ahead `0.0264`), 6.1 (`UILexicon` Contacts & Text Replacements), and 6.3b (app-compiled `.lexicon` Files dictionary packs).
- **Evaluated & dropped:** Priorities 5.1 (anisotropic swipe endpoints) and 6.2 (C4 lexicon re-weighting).
- **Shipped in `1.1`:** Priority 5.3b (`SoftShortSwipe` + `SwipeDecoderEngine+ShortSwipe` key-aspect distance and lift-time soft 2-key short-swipe resolution), §5.1 swipe-up capitalization + upward-tick knee excision, and §5.2 Accessibility Phase 1 & 2, motor accommodations, and all 7 App Store Accessibility Nutrition Labels.
- **Active in `1.2` (model retraining — selected, pending `models-1.2` release):** Priorities 5.2 (`multilayout-kinematics-pause`: 11-channel `dwell_sincos` + `pause_augment: 0.25`, pure `fp32` Core ML export) and 6.3a (`lm-256x4-morph-end`: morphological/casing `<unk>` buckets with sentence-end token) are trained and selected for `1.2` (`+35` net held-out swipes across `61,769`: `swipe1-test + lm` `96.02 → 96.08 %`, `clearflow + lm` `98.40 → 98.50 %`). **Pareto-frontier caveat:** this encoder may not sit strictly on the multi-layout Pareto frontier because held-out `kasroz` (`n = 1,047`) regresses `-0.47 pp` (`98.85 → 98.38 %`, `-5` swipes) relative to `legacy 8ch`.

### Priority 1 — Spatial Space-Bar & Multi-Slip Split Scoring (`Autocorrection+Splits.swift`)
- **Gap:** On `noisy_typing_eval`, isolated phone word WER is `11.03 %` while sentence WER is `18.85 %`, driven largely by missed-space run-ons (`"withbthe"`, `"wuthbthr"`). `Autocorrection+Splits.swift` currently ignores `TapContext`, applying flat discrete penalties regardless of whether `'c'`/`'v'`/`'b'`/`'n'`/`'m'` was tapped near the space-bar seam or squarely in the bottom letter row.
- **Plan:** Score index $k$ against the space-bar top-edge motor density $p_{\text{space}}(x_k, y_k)$ and score left/right tap slices with `motorChannelScore` + `spatialPlausibleCandidates`, tuned on `noisy_typing_eval` `dev` + `c4-00063`.

### Priority 2 — Ephemeral RAM-Only Online Touch Calibration (`SessionTouchCalibration`)
- **Gap:** Hand posture (one-handed thumb reach, two-thumb portrait, landscape, small keys) shifts systematic tap centres by $\pm 0.25$ key pitches within 20–50 taps (Weir et al., CHI 2014; Mott & Wobbrock, CHI 2019).
- **Plan:** Maintain an ephemeral, in-memory conjugate Gaussian/Kalman spatial adapter ($\kappa_0 = 20$ prior anchored at $\mu_0 = (0, +0.14), \sigma = (0.40, 0.34)$) per keyboard half from high-posterior confirmed taps — cleared on field switch, Private Mode, sensitive/blind fields, and `endSession()` with zero disk persistence — feeding both `Autocorrection+Spatial` and `SwipeTemplate` start/end centres.

### Priority 3 — Unified 2-Turn Marginalized Lattice Rescoring
- **Gap:** `SwipeDecoderEngine+Pairs.swift` only handles `swipe → swipe`, and `Autocorrection+Retroactive.swift` skips known words and contractions (`!isKnown`), missing `its/it's`, `well/we'll`, `your/you're`, `their/they're`, `form/from`, `in/on`, and mixed `tap ↔ swipe` sequences.
- **Plan:** Unify `Pairs` and `Retroactive` into a pruned 2-turn lattice over `(Turn_{t-1} top-8 candidates) × (Turn_t noisy-channel posterior)` so $Turn_{t-1}$ can be revised even when $Turn_t$ is itself sloppily typed or swiped.

### Priority 4 — Sentence-End LM (`lm-256x4-end`) & Conversational WiSE-FT Blend
- **Gap:** `runs/lm-256x4-end` is already trained and raises sentence-final near-miss accuracy from `85.50 %` to `88.88 %` (+3.38 points, `docs/decisions.md` 2026-11-28), while `lm-256x4-chat` lowers Enron Mobile perplexity from `139.4` to `124.1`.
- **Plan:** Sweep weight-space checkpoint interpolation $\theta(\tau) = (1-\tau)\theta_{\text{base}} + \tau\theta_{\text{chat}}$ with end-of-sentence scoring across all four benchmarks simultaneously (`swipe-1`, `c4-00063`, `noisy_typing_eval`, `EnronPersonalizationValidation`), and wire $\log P(\text{end} \mid c, w)$ into punctuation-terminated autocorrect and swipe revision.

### Priority 5 — Anisotropic Swipe Endpoints, Dwell Kinematics & Look-Ahead Beam Pruning
- **Gap:** Over half of residual `swipe-1` errors (`2.14 %` of `3.98 %`) are rank 2–3 short neighbours (`has/had`, `in/on`) and doubled letters (`to/too`, `of/off`), while `0.40 %` are long words pruned mid-beam.
- **Plan:**
  1. Replace isotropic `SwipeTemplate.endWeight` with longitudinal-vs-lateral endpoint scoring (penalizing lateral key misses while tolerating lift-off overshoot along the stroke heading).
  2. Add repeated-letter dwell-density features and continuous $(\cos\Delta\theta, \sin\Delta\theta)$ turning features to the next encoder training run *(trained and selected for `1.2` via `multilayout-kinematics-pause`, with the open `kasroz` Pareto-frontier caveat noted above and in §6.3)*.
  3. Include `lexicon.bestFrequency(below:)` upper-bound look-ahead in `CTCBeamSearch.pruneScore` (`CTCBeamSearch.swift`), and evaluate soft 2-key tap-vs-short-swipe boundary decoding (`0.6–1.4` key widths).

### Priority 6 — `UILexicon`, C4 Lexicon Re-Weighting & Morphological `<unk>` Buckets
- **Gap:** Contact names and system text replacements (`UILexicon`, available without Full Access per `docs/requirements.md`), book-skewed SCOWL weights (`docs/dictionary-plan.md`), and the 6.1 % of tokens outside the 32K neural vocabulary (`<unk>` masked out in `ContextLM`).
- **Plan:**
  1. Integrate `requestSupplementaryLexicon` in extension memory for contact names and text-replacement shortcuts.
  2. Blend cached C4 unigram counts into `en-US.tsv` weights (`dictionary-plan.md` Step 2).
  3. Train `ContextLM` with morphological/casing `<unk>` buckets (`<unk-ing>`, `<unk-ed>`, `<unk-ly>`, `<unk-s>`, `<unk-cap>`) so out-of-32K words receive syntactic Transformer expectations, and complete app-compiled `.lexicon` Files dictionary packs (`docs/design-notes.md` item 10).

---

## 5. Post-1.0 Features & Decoder Research

### 5.1 Swype-Style Swipe-Up Capitalization Gesture (Built)
- **Built (`SwipeUpCapitalization.swift`, `KeyboardSettings.swipeUpToCapitalize`, default on):** Starting a single-thumb swipe on the first letter, dragging above the top key row into the suggestions bar (`capY = -min(max(0.7 * rowHeight - topKeyMinY, 16), topBarHeight - 6)` before drifting > 1.5 key widths on the keys), and continuing through another letter excises the off-keyboard excursion (`originFrame` launch bridged across `0.02 s` to `topRowMidY` re-entry), marks `SwipePath.capitalizesFirstLetter`, title-cases the decoded word, and offers the uncased spelling as the first bar alternative (`SwipeSuggestions.includeUncasedCurrent`). Lifting above the top row (or returning only to the starting key) bypasses the decoder and inserts that single capital letter with its lowercase alternative in the bar. Evaluated against all `54,269` `swipe-1` `dev` swipes at `0.7 * rowHeight` (`0.0037 %` first-key false-positive rate). Double-loop `ALL CAPS` remains an optional future follow-up.

### 5.2 Accessibility & App Store Nutrition Labels
- **Goal:** Support and verify end-to-end compliance across all seven applicable App Store Connect Accessibility Nutrition Labels (`accessibilityDeclarations`, covering `IPHONE` and `IPAD`; *Captions* and *Audio Descriptions* are N/A since Cursive has no audio/video media), plus keyboard-specific motor accommodations:
  1. **VoiceOver Direct Touch / Touch-Typing & custom actions (`supportsVoiceover`):** Implemented in PR #47 (`KeyAccessibility`, `KeyCapView.accessibilityActivate()`, `KeyboardViewDelegate.keyboardViewAdvanceToNextInputMode`, dynamic `.selected` / `accessibilityValue` on Shift and Caps Lock, lazy `accessibilityCustomActions` for popup alternates / math / space cursor / `"Word options"` / emoji skin tones, single-delete activation on `EmojiPickerView.backspaceButton`, and privacy-gated `UIAccessibility.Notification.announcement` on automatic corrections) + Phase 2 (privacy-gated spoken `announceFinishedSwipe` on swipe lift; physical Touch-Typing lift behavior still to verify on device with VoiceOver).
  2. **Voice Control input labels (`supportsVoiceControl`):** Implemented in PR #47 (`accessibilityUserInputLabels` on punctuation/symbol/layer keys, one-handed strip controls, suggestion slots, settings button, panel Done/Hide buttons, and emoji ABC/Delete buttons).
  3. **Larger Text, Bold Text & Uppercase Keys (`supportsLargerText`):** Implemented in PR #47 + Phase 2 (`UITraitLegibilityWeight` and Dynamic Type `UITraitPreferredContentSizeCategory` scaling via `UIFontMetrics` across `KeyCapView` labels/symbols/corner hints, `SuggestionBarView`, `KeyboardPanelView`, and container practice views, plus opt-in `KeyboardSettings.uppercaseKeys` **Keys → Layout → Always show uppercase keys**).
  4. **Contrast, Button Shapes, Color Differentiation & Reduced Motion (`supportsSufficientContrast`, `supportsDifferentiateWithoutColorAlone`, `supportsReducedMotion`, `supportsDarkInterface`):** Implemented in PR #47 + Phase 2 (`KeyboardTheme.adaptedForAccessibility(highContrast:reduceTransparency:)` guaranteeing `>= 7.0:1` WCAG AAA contrast, opaque fills under Increase Contrast / Reduce Transparency, 1 pt key borders, `UIAccessibility.buttonShapesEnabled` underlines/bordered icon pills across `SuggestionBarView` / `KeyboardPanelView` / `settingsButton` / one-handed buttons, `UIAccessibility.shouldDifferentiateWithoutColor` dashed border on `.word` practice keys and active suggestion underline, `UIAccessibility.isReduceMotionEnabled` suppression of `SwipeTrailView` ink trail, `SuggestionBarView.nudge()`, and `10 Hz` mid-swipe previews while keeping discrete post-swipe suggestions, plus `NSExtensionHostWillEnterForeground` / `UIApplication.willEnterForegroundNotification` live accessibility re-sync so non-trait toggles update an open keyboard immediately).
  5. **Motor & tremor accommodations (Built):** Added `KeyboardSettings.stickyShift` (**Keys → Sticky keys → Sticky Shift**, second Shift tap locks Caps Lock at any speed without the `0.3 s` double-tap timer, plus `"Caps lock"` / `"Turn off caps lock"` VoiceOver custom actions), `KeyboardSettings.stickyNumbers` (**Sticky 123**, tapping `123` switches to `.numbers` for one character including `#+=` hops, while holding `123` or using `"Lock numbers"` locks `.numbers`), `KeyboardSettings.tapDriftThreshold` (**Swiping → Tap drift → Swipe start distance**, `1.0–2.5` key widths scaling `KeyboardView+Swipe` start distance and `effectiveHoldSlop`), and a subtle haptic tick (`AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)` when `keyHapticsEnabled`) when a swipe crosses the swipe-up capitalization threshold.

### 5.3 Remaining 1.2 Research Queue (Active)
Pure-Swift decoder, dictionary, and performance research queued behind `1.2` model retraining (Priorities `5.2` and `6.3a`):
1. **Velocity-minimum row-1 knee detection (Built in `1.2.1` — `SwipeUpCapitalization+Knee.swift`)** (+ optional double-loop `ALL CAPS`): distinguish intentional deceleration over a top-row second letter in collinear vertical swipe-up dives from flyovers, closing more of the ~`1.3–2.5 %` upward-tick residual gap.
2. **Hunspell `.aff` affix expansion for Dictionary Packs (Built in `1.2.1` — `HunspellAffix.swift`, `WordListArchive+Affix.swift`)**: expand `PFX`/`SFX` rules (including `FLAG` single/long/num, `AF` aliases, cross-products, and 1-hop continuation flags) when compiling `.dic` + `.aff` pairs so imported Hunspell dictionaries include inflected forms rather than stems alone.
3. **Lighter live-preview beam & zero-alloc `SwipeTrailView.outline` (Built in `1.2.1`)** (`SwipeDecoderEngine.previewBeamWidth = 32` when `recording == false`, keeping final decode at `100`; direct positive-area quad emission in `SwipeTrailView`): reduce per-frame allocation and CPU cost during swiping on older devices.
4. **Offline `"Clean link"` suggestion-bar action (Built in `1.2.1` — `URLCleaner.swift`, `KeyboardViewController+URLBar.swift`)**: 1-tap tracking-parameter stripper (`utm_*`, `mtm_*`, `pk_*`, `mc_*`, `hsa_*`, `_hs*`, `fbclid`, `gclid`, `si`, `igsh`, etc.) on trailing HTTP(S) URLs, preserving functional query params/percent-encoding/fragments and surrounding punctuation, undoable with one backspace, requiring zero network or Full Access.

---

## 6. Post-1.2 Backlog & Field Research Survey

Deferred behind the active `1.2` roadmap items (Priorities `5.2`, `6.3a`, and §5.3) so swipe-reinterpretation benchmarks can run directly against the retrained `1.2` encoder:

### 6.1 Full-Hold Backspace Undo & Drag-Off Abort / Swipe Reinterpretation
(`KeyboardView+Touches.swift`, `KeyboardView+Gestures.swift`, `KeyboardViewController+UndoBar.swift`)
- **Full-hold undo (§6.1a — Built):** Expanded held-backspace undo tracking to record deletions starting from initial `touchesBegan` through both `.character` and `.word` repeat ticks (including whole-word swipe deletions, selected text, and 1-step proxy lag), showing `"Undo …"` on lift whenever at least one repeat tick fired or drag-off aborted the hold while keeping single tap-backspaces quiet.
- **Drag-off abort (§6.1a — Built):** Cancels backspace repeat immediately if the touch drifts beyond `tapDriftThreshold` outside `⌫`, un-presses `⌫`, offers `"Undo …"`, and prevents lifting onto a letter key from typing it.
- **Drag-off swipe reinterpretation (§6.1b — Built):** When `keyboardWasIdle` on `.letters` (outside Private Mode and panel/emoji search) and the touch exits `⌫` past `tapDriftThreshold` within `0.25 s` before any repeat tick, buffers coalesced `(point, time)` samples and uses a two-phase handoff with `trimmed_entry` (dropping samples before the first `.character` key): lifting on the first letter keeps §6.1a's deletion + `"Undo …"` chip, while gliding onto a second letter triggers `becomeSwipe`, restores the aborted touch-down deletion via the FIFO outbox before decoding, and decodes the trimmed swipe (`swipe-1` `dev` benchmark across `500` perturbed `L`/`M`-initial swipes with `models-1.2-beta1`: `trimmed_entry` `74.4%` top-1 / `80.4%` top-3 vs. `75.4%` baseline, `73.4%` entry-snapped, `67.2%` raw, and `55.0%` nearest-letter-snapped).

### 6.2 Elastic Word-Boundary Decoding & Heavy-Tailed Sloppy Typing (Built)
(`KeyboardView+TapContext.swift`, `Autocorrection+ElasticBoundary.swift`, `Autocorrection+Splits.swift`, `Autocorrection+Spatial.swift`, `Autocorrection+SloppySearch.swift`, `KeyboardViewController+Retroactive.swift`)
- **Elastic word boundaries (Built):** Records pitch-normalized `(x, y)` coordinates on `.space` taps (`KeyboardView.lastSpaceTap`) and retains `(spaceTapPoint, spaceKeyCentres)` on `UncorrectedWord` so 2-turn rescoring evaluates:
  1. **Spurious space merge:** `"th e"` → `"the"`, `"wi th"` → `"with"`, `"an d"` → `"and"`, `"to gether"` → `"together"`, `"bec ause"` → `"because"`.
  2. **Space-for-letter substitution:** `left + {z,x,c,v,b,n,m} + right` → 1 word weighted by 2D proximity to the `.space` tap.
  3. **Cross-thumb boundary shift:** `"an dthe"` → `"and the"`, `"thec at"` → `"the cat"` (when at least one side is unknown/fragment).
  - Reversible via the retroactive undo chip (`"Undo “…”"`) and 1-backspace undo; unlearns broken fragments from `LearnedWords`/`SessionCache` and respects `keptOriginals`.
- **Heavy-tailed motor channel & 2-indel search (Built):** Replaced the Gaussian quadratic tail in `tapLogLikelihood` with a 2D Student-`t` density (`motorTailDF = 5.0`, peak-relative, capped at `-7.5`) and enabled a high-frequency-gated (`freq >= 120`) `edits <= 2` budget in `DiscreteSloppyWalker` and `SpatialTrieWalker` for words of `length >= 6`.

### 6.3 Field Literature Survey, SOTA Assessment & Friction-Reduction R&D Report
(`docs/`)
- Once the existing `1.2` feature set ships (further model R&D deferred to `1.3`), conduct a comprehensive survey of academic and industry work across touch motor/adaptation modeling, span/sentence tap decoding (Goodman et al., VelociTap, FST/neural noisy-channel decoders), neural CTC/transducer swipe decoding (including multi-layout turning/dwell representations to close the `kasroz` Pareto-frontier gap without giving up QWERTY or ClearFlow gains), zero-network on-device personalization, and low-friction error-recovery UX.
- Publish a technical review paper in `docs/` comparing Cursive's architecture and benchmarks against the state of the art, link it from the website technical details page, and produce a ranked next-generation R&D backlog focused on minimizing user friction and maximizing intent-capture accuracy under `RequestsOpenAccess = NO`.

### 6.4 Additional `1.2` Product Priorities (Model R&D Deferred to `1.3`)
- **Sloppy prefix / word-family completions (Built):** Added `TypingSuggestions+SloppyPrefix.swift` to find longer word-family completions within one edit (or two neighbour slips on prefixes of length ≥ 6) in both static and contextual typing suggestions (e.g., `"microcontri"` → `"microcontroller"` family; `"docube"` → `"document"`, `"documents"`, `"documentation"`), keeping exact/1-edit whole-word fixes ahead via `sloppyPrefixExtraPenalty = 20`.
- **Long-press special-character spacing (Built):** Unified swiped-word and deferred-punctuation leading-space rules in `PunctuationSpacing.startsNewToken(_:after:)` (adding `§`, `№`, `¶`, `•`, `@`, `#`, `&`, currency symbols, `«`/`„`/`⟨`/`¡`/`¿`, `‘`, and emoji; closing `»`/`⟩` stay attached), so long-press popup insertions get automatic spacing consistently.
- **Proper-noun auto-capitalization (Built):** Added `Autocorrection+ProperNouns.swift`, `Autocorrection+ProperNounPhrases.swift`, and `KeyboardViewController+ProperNouns.swift` for unambiguous single-word proper nouns (curated dual-case overrides, lexicon-capitalized-only words at `freq ≥ 130`, non-acronym mixed-case brands at `freq ≥ 75`, and user-lexicon names at length ≥ 3) and two-/three-word proper-noun phrases (e.g., `"new hampshire"` → `"New Hampshire"`, `"new york city"` → `"New York City"`) across tap typing, typo correction, swiping, and mixed-mode entry, respecting undo, `keepsOwnCasing`, Private Mode, and restricted fields.
- **International language support (`1.2`, 5 phases):**
  1. **Phase 1 (Built):** Raise minimum OS to iOS/iPadOS 26.0 (required for Apple-hosted Managed Background Assets, replacing deprecated ODR), remove obsolete `#available(iOS 26.0, *)` guards, and update CI simulator list (`5` simulators), tests, and docs.
  2. **Phase 2 (Built):** Multi-language engine (`en-US/GB/CA/AU`, `es`, `fr-FR`, `fr-CA`, `de`, `pt`, `it`, `nl`), strict per-language regional & ergonomic layouts (`AZERTY`, `BÉPO`, `QWERTY-CA`, `QWERTZ`, `QWERTZ Ä/Ö/Ü`, `Neo 2`, `German Dvorak`, `Spanish QWERTY (Ñ)`, `Spanish Dvorak (Ñ)`, `Portuguese QWERTY`, `Nativo`, `Italian QWERTY/Dvorak`, `Dutch QWERTY/AZERTY`; excluding layouts that do not fit the active language), extended >26-key `TypingLayout` + `SwipeDecoderEngine` accented-key folding, top-bar menu Language dropdown, per-language learned words/phrases/packs and typing/quote/elision rules, `PrimaryLanguage = mul`.
  3. **Phase 3 (Built):** Apple-hosted Managed Background Assets (`BackgroundAssets` + `StoreDownloaderExtension` + `AssetPackManager`, strict `onDemand` policy, App Group `LanguagePacks/<id>/` install/remove excluded from backups, `Settings → Languages` UI, updated honest privacy text).
  4. **Phase 4 (Built):** Permissively licensed offline lexicon + compact `CNG3` v4 3-gram pipeline (`scripts/dictionary/BuildSimpleLexicon.swift`, `scripts/dictionary/build_multilang_pack.py`, `scripts/build-language-packs.sh`), Wave-1 Apple-hosted on-demand `.aar` packaging (`xcrun ba-package`), updated `LICENSES.md` and `Acknowledgements.swift`, and per-language/layout swipe, autocorrect & `NGramModel` round-trip tests (`LanguagePackPipelineTests.swift`).
  5. **Phase 5 (Built):** App UI localization (`Localizable.xcstrings`) across `Cursive`, `CursiveKeyboard`, and `CursiveKeyboardKit` (`en`, `es`, `fr`, `de`, `pt`, `it`, `nl`), per-language `space`/`return` key cap labels, `LocalizationTests.swift`, plus `1.2` App Store docs, release notes, and website updates.
- **Website & onboarding documentation (Built):** Added Private Mode guidance (what, why, when), hamburger-menu scope and limits, personal dictionary management, and narrower-width keyboard details (`accentresearch-site` PR #28); collapsed all collapsible sections by default; linked Technical details in the top-of-page overture; link the SOTA report from `/cursive/details/` once published.
- **`1.2.1` Tier-1 non-Latin expansion & backlog (Built):** Generalized `LexiconFormat`/`Lexicon` to `CVLX` v2 across 8 scripts (`ScriptAlphabet`, `UInt64` masks, Latin stays `CVLX` v1 byte-for-byte), added 34 Tier-1 languages (**59 total / 58 optional Apple-hosted packs**, including 10 Cyrillic with Kazakh `kk` and Russian `ru`, Greek, Armenian, Georgian, 16 additional `mC4` Latin, Arabic/Hebrew/Persian/Urdu RTL abjads, and Korean Hangul 2-beolsik composer/decomposer), 23 new layouts (**44 total**, including 4-row `.kazakhCyrillic`, `.armenian`, `.georgianFull`, `.urdu`), all 55 UI locales (covering all 59 languages), single global language setting with alphabetical + searchable list, 20-language bundled LDNOOBW offensive-word lists, Hunspell `.dic` + `.aff` affix expansion, velocity-minimum row-1 swipe-up knee detection, and `32`-beam live preview with zero-alloc trail rendering. Tier-2 per-language neural context LMs and Thai/Lao/Khmer/CJK remain deferred to `1.3`/`2.0`.
- **Deferred to `1.3`:** Further swipe-encoder and LM R&D (including closing the `kasroz` non-Pareto gap).
