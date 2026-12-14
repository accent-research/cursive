# A better starting dictionary: plan (2026-11-22)

Design-notes item 20. Agreed with the user on 2026-11-22; to be picked up in a fresh session on
Tuesday 2026-11-24. Read `docs/decisions.md` (2026-11-22 entries) and `LICENSES.md` first.

## Progress

- **2026-11-24:** steps 1 and 2 done (`docs/decisions.md`, 2026-11-24): 2,293 web words, swipe accuracy unchanged, the user's review found no exclusions (the top of the sample is chemistry and medicine: SCOWL size-80 words weighted by Google Books; weighting them by C4 instead was offered, not done). Shipped in 0.3.4 (TestFlight build 336). Left: real use; step 3 only if the words still fall short.
- **2026-12-13:** Priority 6.2 C4 lexicon re-weighting evaluated across geometric and linear blends and **not shipped** (`docs/decisions.md`, 2026-12-13). Best `dev` candidate (`geo_w025`) gave negligible held-out `test` differences under the shipped `BlendedContextModel` (`swipe1-test` `+0.016` pts, `ClearFlow` `-0.026` pts, `c4-00063` Balanced `+0.26` pts fixed at `+0.04` wrong), while C4's bad-word filter demoted profanity 22–27 points, lifted HTML entity noise (`quot`), and flipped `297` multi-spelling trie nodes (`apple`/`Apple`), requiring an `en-US.ngram` rebuild.

## Where it stood (2026-11-22)

- **Word list:** SCOWL v2 sizes ≤ 70, plus size-80 words with ≥ 50,000 Google Books Ngram uses
  (`scripts/fetch-dictionary.sh`, `scripts/dictionary/build_wordlist.py`), 173k words, 7.3 MB
  memory-mapped trie (`en-US.lexicon`).
- **Weights:** Google Books Ngram 1-grams, 2000–2019 (CC BY 3.0). C4 (`allenai/c4` `en`, 4 of 1024
  shards, ODC-By; `scripts/dictionary/c4_count.py`) is used only for words with apostrophes and
  about 1,070 hyphenated words. Its counts are cached in `ThirdParty/Dictionary/cache/`.
- **What's missing:** everyday compounds SCOWL writes as two words ("spacebar"), recent and
  informal words, and conversational weights (the books skew formal).
- **The search is already at its optimum** for this model (`SwipeSearchTuningTests`, 2026-11-22):
  accuracy now has to come from the dictionary, the re-ranking decoder or the model.

## Step 1: C4 as a vocabulary source (no new license)

The user's decision (2026-11-22): include C4, since it's already used under its license.

1. **Candidates:** words in the C4 counts that SCOWL lacks, above a count threshold (start: the
   count of SCOWL size-70's rarest words, scaled to Ngram units as for the hyphenated words).
2. **Filters** (web text is noisy):
   - letters only (plus the apostrophe/hyphen rules already used); length 2–24;
   - not all capitals; lowercase form dominant (names and brands mostly capitalised drop out);
   - not one edit (a slip, swap, added or dropped letter) from a word ≥ 20× more frequent:
     those are typos ("teh", "becuase") and would win swipes and corrections;
   - not on the offensive-words lists as new additions without review.
3. **Review:** write the additions with counts to a file outside the repo; the user reviews a
   sample (the top 500 and a random 500) before they ship.
4. **Build:** extend `build_wordlist.py` (source tag `c4`), rebuild `en-US.lexicon`, then the
   n-gram table (`scripts/build-context-ngrams.sh`; the counts are cached in
   `~/.cache/cursive-ngram-counts`, which stays local per the user).
5. **Records:** `LICENSES.md` (C4's role widens; same license), `docs/decisions.md`, design-notes
   item 20.

## Step 2: evaluate (before anything ships)

- **Swipe accuracy:** `SwipeModelEvaluationTests` on swipe-1 test, KASROZ and ClearFlow, old
  dictionary against new (top-1/3 in context, and top-1 on words the dictionary already had, to
  catch new words stealing swipes). Then `SwipeSearchTuningTests` again, since the frequency
  term's balance may shift.
- **Autocorrect:** the calibration words in `decisions.md` (teh, becuase, rizz, quokka …),
  `AutocorrectBehaviorTests`, `ReportedCornerCaseTests+Corrections`; check thresholds still hold
  on the new frequency scale.
- **Everything else:** all unit tests (iOS 26 and the iOS 18.0 simulator), the UI suite, the
  lexicon's size and the keyboard's memory, the Offensive words build (only dictionary words),
  the Built-in dictionary page.
- **Real use:** a TestFlight or debug build for a few days of the user's typing.
- Ship only if accuracy on the test sets doesn't drop and the review is clean.

## Step 3 (optional): wordfreq

Only if step 1 is too noisy or still misses slang. wordfreq (rspeer; code Apache-2.0, data
CC BY-SA 4.0, frozen in 2021) blends Reddit, Twitter, subtitles, Wikipedia and more.

- **As a second opinion:** keep a C4 candidate only if wordfreq lists it too (filters web junk).
- **As weights:** blend its conversational frequencies with the Ngram book weights.
- **Not as a replacement:** loses SCOWL's curated spellings; more names and typos.
- **License consequence (the user's call):** if wordfreq data shapes the shipped word list or its
  weights, `en-US.lexicon` becomes CC BY-SA 4.0. Allowed by the 2026-11-12 decision for separate
  data files: same license for the built file, attribution in the app (About), never compiled
  into code, reproducible by the fetch script, published unencrypted with the open repo.
- Work: pin and fetch it (`scripts/fetch-dictionary.sh`), its license text, About entry,
  `LICENSES.md`, decisions entry; then step 2 again.

## Other candidates found (cursory search, 2026-11-22; licenses to verify)

- **SUBTLEX-US** (subtitle frequencies): license reported both as "any use with credit" and as
  CC BY-NC-ND; NC would rule it out.
- **Wordnik word list** (~200k entries): license not confirmed.
- **ENABLE, Moby, 12dicts:** public domain, no frequencies.

## Scope

Steps 1 and 2: about one session (the n-gram rebuild is the slow part). Step 3: about half as
much again, plus the license decision.
