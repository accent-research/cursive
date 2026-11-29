# Cursive privacy

**Short version:** Cursive never sends anything anywhere. The keyboard never asks for **Full Access**, so iOS itself stops it from using the network. The app that comes with it contains no networking code at all: no analytics, no crash reporting, no ads, no third-party SDKs. Everything Cursive knows stays on your iPhone, and you can see, switch off or delete it.

This page is written for users and kept accurate for every release. Developers: if a change touches what is stored, where, or for how long, update this page in the same commit (see `CLAUDE.md`).

Last reviewed: 2026-11-29.

## What iOS guarantees

Third-party keyboards on iOS run in a restricted mode unless you turn on **Allow Full Access** in Settings. Cursive never asks for it (so iOS doesn't even show that switch for Cursive) and works fully without it. In this mode iOS prevents the keyboard from:

- using the network, so it can't send what you type anywhere, even if it wanted to;
- writing to storage it shares with the Cursive app, so what the keyboard records stays inside the keyboard.

In fields marked as passwords, iOS swaps in Apple's own keyboard, so Cursive never sees them.

## What Cursive reads while you type

To rank swipe candidates ("its" or "it's"?), complete the word you're typing, and suggest the next word, the keyboard reads the words of the current sentence before the cursor. This happens in memory, at that moment, and isn't stored. While **Learn my words** is on (outside private mode and sensitive fields), the keyboard also keeps an in-memory count of up to 256 words you've finished in the current text field — and, if **Learn word pairs** is also on, up to 256 word pairs — so a name or term you type in one sentence can already be swiped, completed or corrected to in the next without lowering the two-use bar for saving words permanently; that list is never written anywhere and is cleared as soon as you switch text fields, turn on private mode, delete learned data, or close the keyboard. What can be saved across sessions is **Learn my words** and **Learn word pairs** (below, pairs off unless you turn them on; pairs keep which word you used right after which, never more than two words together). Next-word predictions can be turned off in the app (**Predict the next word**), since words shown on screen hint at what you wrote; so can suggestions for the word you're typing (**Suggest words while typing**). Likewise, while the keyboard is open it keeps your last 30 swiped words and their alternatives in memory, so tapping back into one brings its alternatives back; that list is never written anywhere and is gone when the keyboard closes.

**Automatic correction** (**Correct typos automatically**, off by default; when on, it looks at each word you tap out when you finish it, and at the sentence before it, in memory, to pick a fix for a word the dictionary doesn't know; **Correction strength**, Balanced by default, only sets how sure that fix must be). It never runs in private mode or sensitive fields, or in fields where the app turns autocorrection off. If you undo a correction, the keyboard remembers that word in memory so it doesn't change it again; that list is gone when the keyboard closes. With automatic correction on, two swiped words in a row are also read together, so the second can change the first ("in sorry" → "I'm sorry"); this uses the scores the keyboard already keeps in memory for the last swipes, and the same in-memory list of words you put back.

## What Cursive stores

| What | Where | When | Contains | Backed up by iOS? | How to remove |
|---|---|---|---|---|---|
| **Settings** (key repeat, word delete, hold time, cursor speed, hand and one-handed width, letter layout, keyboard height, iPad key width, wide-screen keys, two-thumb swiping, key vibration, swipe trail, live swipe preview, symbol hints, suggestion, correction and learning switches, correction strength) and **themes** (your themes' names and colors, whether each theme uses Liquid Glass, and which theme is used in Light and Dark Mode) | Shared between the app and keyboard (the app writes them, plus a copy in a small settings file; the keyboard only reads) | Always | Your setting values and theme colors only | Yes, like any app's settings | Reset in the app (themes: delete them in the app), or delete the app |
| **Personal dictionary** | Shared between the app and keyboard (the app writes a plain list of words; the keyboard only reads it) | Only when you add, edit, import or delete words in the app | The words you added or imported, nothing else: no counts, no dates | Yes, like any app's data | Delete words in the app (swipe left, or ⋯ → Delete all words), or delete the app. Exported copies are files you control |
| **Built-in dictionary changes** | Shared between the app and keyboard (the app writes it; the keyboard only reads it) | Only when you swipe a word in the app's **Built-in dictionary** page | The dictionary words you chose to suggest less or turn off, and which; nothing else | Yes, like any app's data | Swipe a word right to restore it, **Restore all words** on that page, or delete the app |
| **Learned words** | Inside the keyboard only | While **Learn my words** is on in the app (it is by default), outside private mode and sensitive fields | Words you finished typing or swiping, and how many times; picking a suggestion counts extra. Also any dictionary words you asked to see less of, and a fading count of words you turned down for another word (see **Suggested less automatically** below). Nothing else: no sentences, no order. The only times kept: for a word that looks like a typo, when its current 24-hour trial started, deleted once the day is up; for a turned-down word, when its count last changed, deleted when the count fades out (about five weeks at most). Also a copy of your personal dictionary's word list as the keyboard last read it, so a word you delete in the app is forgotten here too | **No**, unless you turn on **Include in device backups** | Long-press a word in the suggestions bar, or swipe left on it under **Learned words** in the keyboard's settings, to forget it; **Delete all learned data** there; or **Delete learned data** in the app (the keyboard deletes it the next time it opens) |
| **Learned word pairs** | Inside the keyboard only, next to the learned words | Only while **Learn word pairs** is on in the app (off by default) and learning is active: never in private mode or sensitive fields | Pairs of words you used one right after the other in a sentence ("see you"), and how many times; no longer runs, no dates | Only if you turn on **Include in device backups**, like learned words | Forget a word in the keyboard's settings (its pairs go too), **Delete learned data** in the app, **Delete all learned data** in the keyboard, or delete the app |
| **Recent emoji and skin tones** | Inside the keyboard only, next to the learned words | When you pick an emoji in the keyboard's emoji picker, while **Learn my words** is on (it is by default), outside private mode and sensitive fields | The last 30 emoji you picked, newest first, and the skin tone you last chose for each emoji that has them; no dates, no counts, nothing about where you typed them | Only if you turn on **Include in device backups**, like learned words | **Delete all learned data** in the keyboard's settings, **Delete learned data** in the app (the keyboard deletes it the next time it opens), or delete the app |
| **Decoder readout switch** (debugging; development builds only since 2026-11-21) | Inside the keyboard only | When you long-press the keyboard's settings button in a development build | On/off only | Yes | Long-press again, or delete the app |
| **Private mode switch** | Inside the keyboard only | When you turn private mode on or off in the keyboard's settings (not when it turns on by itself in a sensitive field) | On/off only, so it stays on in every keyboard until you turn it off | Yes | Turn it off in the keyboard's settings, or delete the app |
| **One-handed and split keyboard buttons** | Inside the keyboard only | When you switch one-handed with the button in the keyboard's settings or the buttons beside the narrowed keys, or split with the same button (iPad, and the iPhone Duo unfolded: one choice for landscape, one for portrait) | Off, left or right; split on or off, and the app setting it was chosen against | Yes | Switch it off, change the app's setting, or delete the app |
| **Practice scores** (Learn KASROZ and ClearFlow) | Inside the app only (the keyboard never sees them) | When you finish a practice round | For each layout and level: the most stars, best accuracy, best speed and longest streak. Nothing you typed: the practice field turns correction and learning off, and its text is thrown away word by word | Yes, like any app's settings | Delete the app |
| **Practice hint** (Learn KASROZ and ClearFlow) | Shared between the app and keyboard (the app writes it; the keyboard only reads it) | Only while a practice round is on screen | The current practice word's letters and, on Easy, which one it starts with, plus when it was written. Never anything you typed | Not meant to be: it's deleted when the round ends, practice is left, the app goes to the background or opens again, and the keyboard ignores one older than two minutes | Leave practice, or delete the app |
| **Word-list order** (A–Z or by use) | Inside the keyboard only | When you change it in the keyboard's settings | That choice only | Yes | Change it back, or delete the app |

The keyboard's settings open from the sliders button at the right of the bar above the keys. In private mode a crossed-out eye shows beside it, whether you turned it on or it turned on by itself in a sensitive field.

### Learning

- **What counts:** a word is learned once you've finished it (space, return, punctuation, or swiping the next word) *and* moved on to finish the next one with it unchanged, so a typo you go back and fix isn't learned. Picking a suggestion counts double. A capital that only comes from the start of a sentence is dropped ("The" is learned as "the").
- **New words:** a word the dictionary doesn't know becomes swipeable after you've used it twice. A word that looks like a typo of a common word (one letter off, or two letters off by neighbouring keys, like "spaxr" for "space") must be used 4 times within 24 hours (adjustable from 2 to 10 in the app); otherwise its count starts over, so a slip you make now and then never gets in. Short words and names are near many common words, so these sometimes need the 4 uses too. The keyboard's settings list words that aren't swipeable yet separately from learned ones.
- **Adding a word yourself:** after you finish a word the keyboard can't swipe yet, the suggestions bar offers **Add “word”**. An added word is swipeable at once, skips the typo check, and is kept until you forget it (it's never dropped to make room). It's stored with the other learned words, under the same rules. To move such words into your personal dictionary (below), open the app's **Personal dictionary → Add words**, then in the keyboard's settings **Learned words → My added words** (untick any you want to leave out, then Type): the keyboard types them into that box, as if you had, and nothing else leaves the keyboard.
- **Suggest less:** long-press a dictionary word in the suggestions bar and choose **Suggest “word” less** to rank it below other words (it can still be swiped). The keyboard keeps a list of these words with what it learned, and still applies it in private mode because you chose it. They're listed under **Learned words → Suggested less** in the keyboard's settings, where a swipe puts one back; **Delete all learned data** clears them too.
- **Suggested less automatically:** while learning is on (never in private mode or sensitive fields), the keyboard notes a word you turned down for another: a swiped word you swapped for an alternative in the bar, deleted with one backspace and swiped again (into a different word, or into the same word, which then gives way to the next suggestion), an automatic correction you undid, or the first prediction or typing suggestion when you tapped another (counts a quarter). It keeps, per word, a count that halves every week and drops by one each time you keep the word, and the time it last changed. The count ranks the word lower when swiping (never more than **Suggest less** does) and is only used while learning is on. Every word with a count is listed under **Suggested less**, where a swipe clears the count; forgetting the word or **Delete all learned data** clears it too. Plain deleting while editing doesn't count.
- **Undoing a correction:** putting back a word Cursive corrected (backspace right after, or tapping the original in the bar) tells the keyboard you meant it. Once it's learned (after you finish the next word, as above) it's swipeable at once and skips the typo check, and it's never corrected again. Unlike an added word, it can be dropped to make room. Words you've used and kept, or added, are never corrected.
- **A capital you put back down** (backspace right after "I", or tapping "i" in the bar): counted per word; after twice, that word is left in lowercase. Forgetting the word, or deleting learned data, clears it.
- **Kept small:** at most 5,000 words; the least used are dropped first.
- **Word pairs** (**Learn word pairs**, off unless you turn it on): each learned word is counted after the word before it in the same sentence. A pair only does anything once you've used it 3 times: then it's offered as your next word, and it lifts that word in swipes and corrections after the first one. At most 5,000 pairs; the least used go first. Pairs, not longer runs, so what's kept never adds up to your sentences.
- **Off switch:** **Learn my words** in the app turns learning off and stops the keyboard using what it learned (kept until you delete it). **Private mode** in the keyboard's settings does the same until you turn it off, even when you switch apps or the keyboard closes; the same happens automatically in sensitive fields, for that field only.
- **No export:** learned data never leaves the keyboard as a file; a file of your typing habits is too easy to leak. To carry it to a new phone, **Include in device backups** (off by default) lets your iPhone backup bring it along. **That is a privacy risk unless your backups are end-to-end encrypted** (see **Backups and Apple** below), so the app asks you to confirm before turning it on.

### Swipes aren't stored

The shape of a swipe is read at that moment and then dropped; only the word it became can be learned, like a typed one. If you delete a swiped word, even a few words later, and type or swipe another in its place that was among the words offered for it, the deleted word counts as turned down (see **Suggested less automatically**) and its learned use is taken back. Replacing it with something the keyboard didn't offer counts as rewriting, not correcting.

Older versions could keep swipes to tune themselves (**Adapt to my swiping**, removed 2026-11-14 because it never improved recognition), and before that had a **swipe log** (testing aid); development builds of 0.3 could collect swipes for testing (removed 2026-11-21). Whatever any of them stored is deleted automatically the next time the keyboard opens.

Learned words are never written in private mode or sensitive fields (see below), and are stored with iOS file protection.

### Personal dictionary

Words you add on purpose in the app (**Personal dictionary**), or import from a word list you pick in the Files app. They're always swipeable, the keyboard never corrects them, and they're used even with learning off and in private mode, because you chose them; they aren't learned from your typing. The list is a plain text file in storage the app and keyboard share, so it's part of your normal iPhone backups like your settings. **Export to Files** saves a copy wherever you choose (a file you then control); **Import from Files** reads a file you pick and shows what it found before adding anything. Deleting a word in the app also makes the keyboard forget what it learned about that word (its uses, typo trial, pairs, turn-downs), the next time the keyboard reads the list; to notice deletions, the keyboard keeps a copy of the list with its learned words, removed with them. Cursive never sends the list anywhere and never downloads word lists for you.

## Backups and Apple

Apple can't see anything Cursive keeps on your iPhone: the keyboard's files are encrypted by iOS, iOS gives no one else access to an app's private storage, and the keyboard can't use the network. What can leave the phone is a backup:

- **Learned words, word pairs and recent emoji** are kept out of every backup unless you turn on **Include in device backups**. With it off, they never leave your iPhone.
- **Settings, themes, your personal dictionary and your built-in dictionary changes** are in your backups like any app's settings. Of these, only the personal dictionary holds words: the ones you added on purpose.
- **iCloud Backup** is encrypted, but unless you turn on **Advanced Data Protection** (Settings → your name → iCloud), Apple holds the keys and can read it, for example when required by law. With Advanced Data Protection on, iCloud backups are end-to-end encrypted and only your devices can read them.
- **A backup on a computer** (Finder or iTunes) is encrypted only if you turn on **Encrypt local backup**; otherwise anyone with that computer can read it.

So turn on **Include in device backups** only if your backups are end-to-end encrypted: iCloud with Advanced Data Protection, or an encrypted computer backup. Crash reports and diagnostics you choose to share with developers through iOS contain no app files and nothing you typed.

## Sensitive fields

Nothing is logged or learned, and learned words aren't used, when the app you're typing in marks the field as sensitive: passwords (iOS uses its own keyboard there anyway), one-time codes, credit card numbers and security codes, usernames, email addresses, URLs, web-search fields, and number, phone and decimal keypads. iOS has no general "don't learn from this field" signal, so this relies on how the app labels its fields.

Two more kinds of field where nothing new is learned (no words, word pairs or turned-down words, and no **Add “word”** offers), though learned words are still used: fields where the app turns autocorrection off (terminals, code editors, many username fields), and fields that don't show the keyboard their text, such as a terminal that takes what you type but never reports it back. The keyboard notices the second kind when the text it just typed isn't there, and treats the field that way until it reports something else or the keyboard closes; meanwhile it also doesn't read that field's text for corrections or suggestions. A word the app itself added letters to while you typed it isn't learned or offered either.

## The Cursive app

The app is where you change settings and try the keyboard. It contains no networking code: the project's build fails if networking APIs appear in the source, or web addresses anywhere except one list of links. Those links, on the **Where to find word lists** screen, open public word-list pages in Safari when you tap them; Cursive never loads them itself. Like any website, a page you open sees your visit; Cursive isn't involved. iOS still shows a **Cellular Data** switch for every installed app; it's iOS's own control, not something Cursive uses or asked for. The "Try it" text box keeps nothing once you leave the app.

## Dictionaries and models

The word list, its frequencies and the swipe-recognition models (Cursive's own, trained on FUTO's public swipe data) are built into the app. Nothing is downloaded after you install it. Extra words only ever come from files you choose in the Files app (see `docs/dictionaries.md` for public word lists that work).

## Check it yourself

- **Settings → Privacy & Security → App Privacy Report** (turn it on and use Cursive for a while): Cursive should never appear with network activity.
- **Settings → General → Keyboard → Keyboards → Cursive:** there's no Allow Full Access switch. iOS only shows one for keyboards that ask for Full Access, and Cursive doesn't.
- **Optional: Settings → Cursive → Cellular Data** (if iOS shows the switch): turning it off changes nothing for Cursive, which never uses the network, but it's there if you want iOS to block cellular for the app too. iOS has no per-app switch for Wi-Fi, so this isn't a complete block; App Privacy Report above is the real check.
- Cursive's code is licensed under the Apache License 2.0. Once the source is published, anyone can read it, including the build check that forbids networking code.

## Deleting everything

Deleting the Cursive app removes the keyboard and everything it stored on the iPhone. Copies inside your existing iPhone backups follow those backups' own lifetime.

## App Store

These notes keep the store listing consistent with the above.

- **App Privacy ("nutrition label"):** **Data Not Collected.** Apple counts data as collected only when it's sent off the device; Cursive sends nothing. Revisit this if anything ever changes, but the plan is that it never will.
- **Privacy policy URL** (required for every app): https://accentresearch.dev/cursive/privacy/, a summary of this page on the publisher's site (repo accent-research/accentresearch-site). Update it in the same change as this page whenever what is read, stored or backed up changes. Contact: privacy@accentresearch.dev.
- **Privacy manifests** (`PrivacyInfo.xcprivacy`, required): one each for the app, the keyboard and `CursiveKeyboardKit` (added 2026-11-10). All declare no tracking and no collected data, plus the "required reason" APIs that bundle's code calls: `UserDefaults` (CA92.1 own settings, 1C8F.1 App Group) everywhere; system uptime (35F9.1, timing between events) in the keyboard and the framework; file metadata (C617.1, modification dates of files in the container: settings, personal dictionary, dictionary changes) in the framework. Re-check before each submission.
- **Listing text (draft):**

  > Cursive is a swipe keyboard that keeps what you type on your iPhone. It works with Full Access turned off, so iOS itself blocks it from the network, and the app has no analytics, ads or tracking. Learning is optional, visible, and can be wiped with one tap. Swipe recognition is built on FUTO's swipe typing research and data.
