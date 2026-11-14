# Adapting swipe recognition to one user: findings

Roadmap item 11 (`design-notes.md`), worked on 2026-11-11. This is the write-up of what was built, what the user's own swipes showed, what published research says, and what was kept. Short version: on one user's first 639 kept swipes, none of the three adaptation steps beat FUTO's model as it ships. Steps 1 and 2 stay in the app, off unless they start helping; step 3 was removed; step 4 wasn't started.

## The plan

Four steps, cheapest first, all inside the keyboard extension (the container app can't read the keyboard's data, and nothing leaves the phone):

1. **Ranking weights.** Retune the four numbers that combine the encoder's score with word length, word frequency and the sentence so far (γ, λ, β, α in `CTCBeamSearch`), separately for swipes with and without context.
2. **Touch calibration.** Learn where this user's path passes relative to each key and shift new paths back before the encoder reads them (`TouchCalibration`).
3. **Letter corrections** ("output adapter"). A learned 27 × 27 correction on the encoder's per-step letter scores, for letters it confuses in this user's swipes.
4. **Fine-tuning the encoder** (about 650,000 weights).

## What was built (and stays)

- **Data collection** ("Adapt to my swiping", off by default, under Learn my words in the app). A swipe is kept once its word is confirmed: finished, then the next word finished with it unchanged; an alternative picked in the bar relabels it; deleting a swiped word (even a few words later; confirmed swipes are held back for 6 more) and replacing it with a word the decoder had offered relabels it and counts the deleted word as turned down. Each sample stores the candidates' score parts, the kept word, the encoder's input path and its output (`SwipeSample`, at most 1,000, never backed up).
- **Checking on held-out swipes.** Every 25 kept swipes, once there are 100, the keyboard refits in the background and keeps a step only if it gets more held-out swipes right than without it. Step 1 holds out every fifth swipe. Step 2 holds out **every swipe of about a fifth of the words** (a fixed hash of the word), so it's judged on words it never saw; this was added after step 3 overfit (below).
- **Replay.** The ranking is replayed from stored score parts (`SwipeReplay`); for step 2 the encoder is re-run on stored paths (`FUTOSwipeDecoder.reencode`, behind a lock shared with decoding) and words rescored by forced CTC (`CTCScoring`). Re-encoding a stored path reproduces the phone's encoder output to within 0.0005 (log probability) on likely letters.
- **Readout.** Long-press the keyboard's settings button, then tap the readout: decoder timing → ranking weights → touch calibration.

## Results on the user's swipes

All runs used the real encoder on swipes copied off the phone with `devicectl` (deleted afterwards). Counts are held-out swipes ranked right.

| When | Kept swipes (words) | Held out | FUTO as is | Step 1 | Step 2 | Step 3 |
|---|---|---|---|---|---|---|
| 251 swipes, held out by swipe | 251 | 50 | 42 | kept FUTO | 45 | 47 |
| 320 swipes, held out by **word** | 320 (72) | 158 | 135 | kept FUTO | 134 | 103 |
| 639 swipes, held out by word | 639 (212) | 241 | 216 | 102/112 vs FUTO 104 (mid-sentence) | 212 | 202 |

- **Step 1** never found weights better than FUTO's (mid-sentence: 26/29, 39/43, 50/54 and 102/112 against FUTO's equal or better). Sentence starts never reached the 100 swipes needed (66 at the end).
- **Step 2** looked like a gain when held out by swipe (42 → 45), but on unseen words it was neutral to slightly worse (135 → 134, 216 → 212). The learned offsets were consistent: about 0.1 key left and 0.1 key low on average, with "r" and "a" at the 0.4-key cap (the user's "over" runs a full key past "r").
- **Step 3** looked best when held out by swipe (47/50) but was the clearest failure on unseen words (135 → 103 at the default strength, 120 and 128 with a much stronger pull towards no change; 216 → 202 with 639 swipes of 212 words). It also broke clean swipes of common words: on the user's own "far" swipe it turned "far" (−1.9) into "fat" (−0.9 vs "far" −6.0), and a clean swipe of "school" lost 5.2 (log probability).
- **Why the early numbers misled:** the data was dominated by a repeated test sentence (the 8 words of "the quick brown fox…" were 44% of 639 swipes). Holding out random swipes tested the model on the same words it was fitted to. Holding out whole words fixed the measurement and showed no real gain.
- **Cost:** the background run took about 4.4 s (Mac simulator, 639 swipes) with step 3 and roughly a third of that without it; step 3 needed about 460 of 780 encoder runs at 320 swipes, and once it was being trained it was most of the run. Unoptimised, it took 75 s, which is why `CursiveKeyboardKit` now builds with `-O` in Debug too.

## Cursive's own models, five folds (2026-11-14)

The user asked for a thorough check before deciding whether the feature stays. 1,077 kept swipes of 450 words, all made on Cursive's own encoder with the n-gram context model, copied off the phone with permission and deleted afterwards (`SwipeAdaptationDeviceDataTests.adaptationAcrossFolds`). Five folds by word: every swipe is tested once, against fits that saw no swipe of its word. Both steps are paired per swipe with the plain model, with a bootstrap 95 % interval on the difference, and fitted on 25, 50 and 100 % of each fold's training swipes to see whether a gain grows with data.

| Fitted on | Ranking weights (step 1) | Touch calibration (step 2) |
|---|---|---|
| 25 % | 1,011 vs 1,020 right; +2 / −11; −0.84 points (−1.49 to −0.19) | 1,011 vs 1,020; +6 / −15; −0.84 (−1.76 to 0.00) |
| 50 % | 1,012 vs 1,020; +0 / −8; −0.74 (−1.30 to −0.28) | 1,010 vs 1,020; +6 / −16; −0.93 (−1.86 to −0.09) |
| 100 % | 1,018 vs 1,020; +1 / −3; −0.19 (−0.56 to 0.19) | 1,009 vs 1,020; +8 / −19; −1.02 (−2.14 to −0.09) |

The plain model ranks the kept word first for 1,020 of 1,077 (94.7 %). Neither step beats it at any amount of data. Calibration is worse with more data, not better, and its interval excludes a gain. Ranking weights approach the plain model as data grows (they converge back to the shipped weights) but never pass it. Same verdict as on FUTO's models, now with every swipe tested and intervals.

Caveat: only kept swipes are labelled. Swipes the user deleted and redid are labelled only through the delete-and-reswipe signals, so the data leans towards swipes the model already got right. That makes a gain harder to show, but it's the same data the feature itself would learn from.

## What research says

- **Touch offsets (step 2)** are well studied for *tapping*: per-user, nonlinear offset models beat pooled ones with about 200 examples (Weir et al., CHI 2014); personalised key-press models made typing about 15% faster (Findlater & Wobbrock); Cluster Touch needs about 20 examples (Mott & Wobbrock, CHI 2019); Gboard shipped tap-typing spatial personalisation and named *gesture* personalisation as harder future work, because swipe errors depend on neighbouring keys (Gboard, arXiv 2209.11311). That fits what we saw: per-key offsets measured on swipes didn't transfer.
- **Output adaptation (step 3)** resembles speaker adaptation in speech recognition, where adapting a CTC model's outputs from little data is known to be hard (output sparsity; arXiv 1901.01239). The usual remedies are an input-side linear layer and a KL-divergence tie to the original model; reported gains come from hours of data, not hundreds of examples.
- **Fine-tuning a neural swipe decoder (step 4):** Gesture2Text (arXiv 2410.18099) fine-tuned per *dataset* and gained 3.4% on average, concluding fine-tuning isn't necessary. No published work was found on per-user fine-tuning of a swipe decoder.
- **Ranking weights (step 1):** FUTO tuned these once for everyone; we found no work retuning them per user.

## Decisions

- **Step 3 removed** (user, 2026-11-11). It failed with the agreed amount of data (500 swipes of 150 words; checked at 639 of 212), harmed clean swipes, and was most of the background cost. The code (`OutputAdapter`, the adapter training and clean-swipe check in `SwipePersonalizer`, the forced-CTC gradient in `CTCScoring`) is in git history up to commit `08b5201`.
- **Steps 1 and 2 stay.** They're cheap, and they're used only while they beat FUTO on held-out swipes (step 2 on unseen words), so they cost nothing in accuracy if they never help.
- **Step 4 not pursued.** Step 3, with about 750 numbers, already overfit; step 4 has about 650,000. Prerequisites if it's ever revisited: FUTO's trainable checkpoint, ExecuTorch training on iOS, and fitting training into the keyboard's ~45 MB of headroom.

## What would change the conclusion

- **More varied data.** Weeks of everyday swiping rather than a test sentence; step 2 is re-checked every 25 kept swipes.
- **A data gap:** a misread whose right word wasn't among the decoder's candidates isn't saved (it can't be told from a rewrite), so the samples lean towards cases the decoder nearly gets right.
- **Better tools for swipes specifically:** offsets per key *pair* or per direction (Gboard's point about neighbouring keys), or showing more than three alternatives so corrections become labels more often.
