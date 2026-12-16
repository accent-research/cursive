# Word lists you can import

Cursive's app can import a word list from the Files app into either your **personal dictionary** (Cursive → Personal dictionary → ⋯ → Import from Files) or a compiled **dictionary pack** (Cursive → Learning → Dictionary packs → Import dictionary from Files). Both screens link to **Where to find word lists**, a shorter version of this page whose links open in Safari. The list below shows public word lists that work with them. Cursive doesn't include or download any of them. You fetch the file yourself, and you're responsible for following its license. Most allow personal use. Some (share-alike, non-commercial) limit what you may do if you pass the file on.

Last checked: 2026-12-16. Links and licenses can change, so check each source's own page.

## Personal dictionary vs. Dictionary packs

- **Personal dictionary (up to 10,000 words):** meant for words you want always swipeable and never autocorrected — slang, names, jargon, or a curated subset from another language. When a file has frequencies and is bigger than the room left, Cursive keeps the most frequent words and tells you how many it left out.
- **Dictionary packs (no 10,000-word cap):** meant for whole extra-language or domain word lists. The app compiles the imported file into a memory-mapped `.lexicon` trie inside the App Group (preserving relative 0–255 frequencies when weighted, or a baseline weight when unweighted), and you can toggle individual packs on or off or export/delete them without affecting your personal dictionary.
- Swiping uses the **English QWERTY layout**. Accented letters are swiped as their plain letters ("café" from c-a-f-e, "straße" from s-t-r-a-s-s-e, "łódź" from l-o-d-z), so Spanish, French, German, Portuguese, Italian, Dutch, Polish, Turkish, Vietnamese, Indonesian, Swedish and other Latin-alphabet words all work. Words in other alphabets (Cyrillic, Greek, Arabic, CJK…) are skipped.
- Compressed downloads work as they are: `.zip`, `.gz` and `.tar.gz`. Cursive opens them and takes the file that looks like a word list (for example Leipzig's `…-words.txt`, Gboard's `dictionary.txt`, or a `.combined` or `.dic`). Anything that isn't text is refused instead of being read as garbage.

## Formats Cursive reads

It works out the format from the file's content, not its name:

| Format | Looks like | Notes |
|---|---|---|
| Plain word list | one word per line | Also words separated by spaces or commas. Lines starting with `#` are skipped. |
| Frequency list | `word 12345`, `word<TAB>12345`, `word,12345`, or `rank<TAB>word<TAB>count` | An optional header line is fine. Counts, per-million rates, Zipf values and ranks are all understood; the biggest count (or rank 1) is the most frequent. |
| Android AOSP / HeliBoard `.combined` | ` word=hello,f=200,…` after a `dictionary=…` header | Shortcuts, bigrams, `not_a_word` and offensive-flagged entries are skipped. |
| Hunspell `.dic` | a count line, then `word/FLAGS` | Only the base words are read (the `.aff` rules that make "walks" from "walk" aren't applied). Older Latin-1 files work. |
| Gboard personal dictionary | `# Gboard Dictionary version:1` or `:2`, then tab-separated columns | Import Gboard's export zip as it is. Phrases are skipped. |
| macOS text replacements | `Text Substitutions.plist` dragged out of System Settings → Keyboard → Text Replacements | Single-word phrases are read. |
| Wiktionary extract (JSON Lines) | one `{"word": …}` object per line | Only practical for small extracts; the full files are gigabytes. |

Cursive's own export is a plain word list, one word per line.

## Sources

### Everyday and contemporary English

| Source | What it is | License | Format |
|---|---|---|---|
| [FrequencyWords](https://github.com/hermitdave/FrequencyWords/tree/master/content/2018) (OpenSubtitles) | Word counts from film and TV subtitles, so conversational and current-ish. 62 languages. Don't download the repository (gigabytes, no releases): open `content/2018/<language>/`, tap `xx_50k.txt`, tap **Raw**, then Share → Save to Files. | CC BY-SA 4.0 | `word count` |
| [HeliBoard dictionaries](https://codeberg.org/Helium314/aosp-dictionaries/src/branch/main/wordlists) | The word lists of the HeliBoard and AOSP Android keyboards, with frequencies. About 100 locales. In `wordlists/`, tap `main_<locale>.combined` (plain text, 5–40 MB), then long-press **Raw** → **Download Linked File**; the matching `.source` file states its license. | Varies per list: Apache 2.0 (AOSP), CC BY 4.0 (Leipzig-based "experimental" lists), some others; see the repository's table | `.combined` |
| [Leipzig Corpora Collection](https://wortschatz.uni-leipzig.de/en/download) | Word counts from news, web and Wikipedia text, 250+ languages. The `…-words.txt` file inside each download. | CC BY (see their [terms](https://wortschatz.uni-leipzig.de/en/usage)) | `id<TAB>word<TAB>count` |
| [Wiktionary via Kaikki](https://kaikki.org/dictionary/) | The broadest source of slang and new words, with no frequencies. Files are very large; use a small extract. | CC BY-SA 4.0 and GFDL (Wiktionary's terms) | JSON Lines |
| [SCOWL / ESDB](https://github.com/en-wl/wordlist) | Spell-checker word lists in size tiers (the source of Cursive's own dictionary). | Permissive (MIT-like) | one word per line |
| [Google Books Ngram](https://storage.googleapis.com/books/ngrams/books/datasetsv3.html) | Word counts from books (weights for Cursive's own dictionary). Raw files need processing on a computer first. | CC BY 3.0 | needs processing |

### Other languages (Latin alphabet)

FrequencyWords, HeliBoard and Leipzig above cover most languages with frequencies. Spell-checker (Hunspell) dictionaries are another source, without frequencies:

| Source | License |
|---|---|
| [wooorm/dictionaries](https://github.com/wooorm/dictionaries) (Hunspell dictionaries in UTF-8, per language: `index.dic`) | Per language; for example Spanish GPL/LGPL/MPL, French MPL 2.0, German GPL, Italian GPL, Dutch BSD or CC BY 3.0, Polish GPL/LGPL/MPL, Portuguese LGPL/MPL, Swedish LGPL, Turkish MIT, Vietnamese GPL 2.0 |
| [LibreOffice dictionaries](https://github.com/LibreOffice/dictionaries) (the originals) | As above, per language |

Hunspell files list base words only ("hablar" but not "hablamos"), which matters for languages with many word endings. For those, a frequency list is the better choice.

### Your own words from other keyboards

- **Gboard** (Android): Gboard's settings → Dictionary → Personal dictionary has an Export option. Import the zip it saves.
- **iPhone/Mac text replacements**: on a Mac, select entries in System Settings → Keyboard → Text Replacements and drag them to a Finder window, then import the `.plist`.
- **Another Cursive**: Personal dictionary → ⋯ → Export to Files, then Import on the other iPhone.

### Not listed

- **wordfreq** (CC BY-SA 4.0 data): a good source, but its data files are a binary format, not text.
- **Urban Dictionary**: no data license and no downloads.
- **Norvig's `count_1w.txt`** and **dwyl/english-words**: unclear rights to the underlying data.
