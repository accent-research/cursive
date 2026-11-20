"""Aggregate report on swipes collected by a development build (TEMPORARY, the 0.3 test
builds; `SwipeCollection` in the keyboard). Prints counts, rates and timings only, never words
or individual swipes: the file is the user's personal data (CLAUDE.md), so ask the user each
time before copying it off the phone, keep it outside the repo (not in `training/data/`, which
syncs to the training machine), and delete the copy when done.

    xcrun devicectl device copy from --device <id> --domain-type appDataContainer \\
        --domain-identifier net.willis936.Cursive.CursiveKeyboard \\
        --source Library/Application\\ Support/SwipeCollection/swipes.jsonl --destination "$TMPDIR/swipes.jsonl"
    uv run python -m cursive_train.collected "$TMPDIR/swipes.jsonl" [--margin 1.0]

Reports: outcomes (kept, picked, deleted, typed over); how often the word finally kept was
first, in the list, or missing; pair decoding replayed on consecutive swipes (how many first
words a margin would change, and how many of those changes fix or break the word the user
kept); timings (encoder, search, context, lift to text, live previews), touch delivery gaps,
memory and heat.
"""

import argparse
import json
from collections import Counter
from pathlib import Path

import numpy as np

from . import beamsearch as bs
from .pairs import FLOOR, NGRAM


TOUCHES: list[dict] = []  # odd touches (cancelled, stale); see `report_touches`


def load(path: Path):
    swipes, outcomes = {}, {}
    with path.open(encoding="utf-8") as f:
        for line in f:
            r = json.loads(line)
            if r.get("type") == "swipe":
                swipes[r["id"]] = r
            elif r.get("type") == "outcome":
                outcomes.setdefault(r["id"], []).append(r)
            elif r.get("type") == "touch":
                TOUCHES.append(r)
    return swipes, outcomes


def label(events: list[dict]) -> tuple[str, str | None]:
    """(how it ended, the word the user ended up with if known)."""
    kinds = [e["kind"] for e in events]
    word = None
    for e in events:
        if e["kind"] in ("pick", "correct", "kept") and e.get("word"):
            word = e["word"]
    if "kept" in kinds:
        end = "picked, kept" if "pick" in kinds else "typed over, kept" if "correct" in kinds else "kept"
    elif "correct" in kinds:
        end = "typed over"
    elif "pick" in kinds:
        end = "picked"
    elif "delete" in kinds:
        end = "deleted"
    else:
        end = "no outcome"
    return end, word


def pct(values, qs=(50, 90, 99)) -> str:
    if not len(values):
        return "–"
    v = np.asarray(values, float)
    return " · ".join(f"p{q} {np.percentile(v, q):.1f}" for q in qs) + f" · max {v.max():.1f}"


def replay_pairs(swipes, outcomes, ngram: bs.NGram, margin: float):
    def lm(word, context):
        first, second = ngram.context(context)
        return max(ngram.score(word, first, second), FLOOR)

    changed = fixed = broken = labelled = 0
    pairs = 0
    for j, sj in swipes.items():
        i = sj.get("previous")
        si = swipes.get(i)
        if si is None or not si["candidates"] or not sj["candidates"]:
            continue
        pairs += 1
        alpha = si["alpha"] or 0.4
        before = si["context"]
        ci = [(c["word"], c["base"], c["base"] + alpha * lm(c["word"], before)) for c in si["candidates"]]
        ci.sort(key=lambda c: c[2], reverse=True)
        w1 = si["inserted"].lower() if si["inserted"] else ci[0][0]
        total_i = {w.lower(): t for w, _, t in ci}

        def best_next(ctx):
            return max(c["base"] + alpha * lm(c["word"], ctx) for c in sj["candidates"])

        keep = total_i.get(w1, ci[0][2]) + best_next(before + [w1])
        best_a, best = w1, keep
        for a, _, ta in ci:
            total = ta + best_next(before + [a])
            if total > best:
                best_a, best = a, total
        if best_a.lower() == w1 or best - keep <= margin:
            continue
        changed += 1
        _, truth = label(outcomes.get(i, []))
        if truth is None:
            continue
        labelled += 1
        if best_a.lower() == truth.lower():
            fixed += 1
        elif w1 == truth.lower():
            broken += 1
    return pairs, changed, labelled, fixed, broken


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("file", type=Path)
    parser.add_argument("--margin", type=float, default=1.0)
    parser.add_argument("--ngram", type=Path, default=NGRAM)
    parser.add_argument("--after", type=float, help="only swipes collected after this many seconds (`t`), e.g. "
                        "since a new build was installed; `--split` prints where each build's swipes start")
    parser.add_argument("--before", type=float, help="only swipes collected before this many seconds (`t`)")
    parser.add_argument("--split", action="store_true", help="print the time range of each run of swipes, then stop")
    args = parser.parse_args()
    swipes, outcomes = load(args.file)
    if args.split:
        times = sorted(s["t"] for s in swipes.values())
        gaps = [(b - a, a, b) for a, b in zip(times, times[1:])]
        print(f"{len(times):,} swipes from t {times[0]:.0f} to {times[-1]:.0f} s; longest pauses (s, from, to):")
        for gap in sorted(gaps, reverse=True)[:5]:
            print("  %.0f  %.0f → %.0f" % gap)
        return
    if args.after is not None:
        swipes = {k: v for k, v in swipes.items() if v["t"] > args.after}
    if args.before is not None:
        swipes = {k: v for k, v in swipes.items() if v["t"] < args.before}
    n = len(swipes)
    print(f"{n:,} swipes, {sum(map(len, outcomes.values())):,} outcomes; builds: "
          + ", ".join(f"{b} ({c})" for b, c in Counter(s["build"] for s in swipes.values()).most_common()))
    print("layouts: " + ", ".join(f"{k} {v}" for k, v in Counter(
        s["layout"] + (" split" if s["split"] else "") + (" two-thumb" if s["twoThumbs"] else "")
        for s in swipes.values()).most_common()))

    ends = Counter()
    ranks = Counter()
    for sid, s in swipes.items():
        end, word = label(outcomes.get(sid, []))
        ends[end] += 1
        if word is None or not end.endswith("kept"):
            continue
        words = [c["word"].lower() for c in s["candidates"]]
        r = words.index(word.lower()) if word.lower() in words else None
        ranks["first" if r == 0 else "2–3" if r is not None and r < 3 else "4–16" if r is not None else "missing"] += 1
    print("outcomes: " + ", ".join(f"{k} {v} ({100 * v / n:.1f} %)" for k, v in ends.most_common()))
    kept = sum(ranks.values())
    if kept:
        print(f"word kept ({kept:,}), its rank among the candidates: "
              + ", ".join(f"{k} {100 * v / kept:.1f} %" for k, v in ranks.most_common()))

    ngram = bs.NGram(args.ngram, bs.LEXICON)
    pairs, changed, labelled, fixed, broken = replay_pairs(swipes, outcomes, ngram, args.margin)
    print(f"pair decoding (margin {args.margin}): {pairs:,} swipes follow a swiped word; {changed:,} first words "
          f"would change, {labelled:,} of them with a known word: {fixed} fixed, {broken} broken")

    t = [s["timing"] for s in swipes.values()]
    for key in ("inference", "search", "context", "liftToText"):
        print(f"{key:>11} ms: {pct([x[key] for x in t])}")
    staged = [x["stages"] for x in t if x.get("stages")]
    if staged:
        print(f"  lift to text by stage ({len(staged)} swipes):")
        for key in ("wait", "decode", "toMain", "insert", "after"):
            print(f"{key:>11} ms: {pct([x[key] for x in staged])}")
        subs = [k for k in ("insert.settings", "insert.prepare", "insert.noteReswipe", "insert.reswipe", "insert.pairs", "insert.space",
                            "insert.insertText") if any(k in x for x in staged)]
        for key in subs:
            print(f"{key[7:]:>13} ms: {pct([x.get(key, 0) for x in staged])}")
    previews = [x["previews"] for x in t]
    with_previews = [x for x in t if x["previews"]]
    print(f"   previews: {np.mean(previews):.1f} per swipe; each {pct([x['previewTotal'] / x['previews'] for x in with_previews])} ms; "
          f"longest {pct([x['previewMax'] for x in with_previews])} ms")
    print(f"touch gaps: longest per swipe {pct([x['deliveryMaxGap'] for x in t])} ms; "
          f"swipes with a gap over 25 ms {100 * np.mean([x['deliveryLongGaps'] > 0 for x in t]):.1f} %")
    d = [s["device"] for s in swipes.values()]
    print(f"memory: footprint {pct([x['footprintMB'] for x in d])} MB; available min {min(x['availableMB'] for x in d):.0f} MB")
    parts = [x["memory"] for x in d if x.get("memory")]
    if parts:  # the footprint's parts, at most once a minute (debug builds, 2026-11-20)
        print(f"  footprint's parts ({len(parts)} samples, MB):")
        for key in ("footprintMB", "peakMB", "internalMB", "compressedMB", "externalMB", "reusableMB", "purgeableMB",
                    "graphicsMB", "mediaMB", "neuralMB", "dirtyMB", "walkMs"):
            print(f"{key[:-2] if key.endswith('MB') else key:>13}: {pct([x[key] for x in parts])}")
        tags = sorted({k for x in parts for k in x["dirtyByTag"]},
                      key=lambda k: -max(x["dirtyByTag"].get(k, 0) for x in parts))
        for tag in tags:
            print(f"{'dirty ' + tag:>13}: {pct([x['dirtyByTag'].get(tag, 0) for x in parts])}")
    print("thermal: " + ", ".join(f"{['nominal', 'fair', 'serious', 'critical'][k]} {v}"
                                  for k, v in sorted(Counter(x["thermal"] for x in d).items()))
          + f"; low power {100 * np.mean([x['lowPower'] for x in d]):.0f} %")
    report_touches(args.after, args.before)


def report_touches(after=None, before=None):
    """Touches iOS cancelled and ones whose end never arrived (user report, 2026-11-19)."""
    t = [r for r in TOUCHES if (after is None or r["t"] > after) and (before is None or r["t"] < before)]
    if not t:
        print("touches: none cancelled or stale")
        return
    kinds = Counter(r["kind"] for r in t)
    print("touches: " + ", ".join(f"{k} {n}" for k, n in kinds.most_common()))
    cancelled = [r for r in t if r["kind"] == "cancelled"]
    if cancelled:
        names = Counter(name.split(":")[0] for r in cancelled for name in r.get("recognizers") or [])
        print("  cancelled: duration " + pct([r["duration"] * 1000 for r in cancelled]) + " ms; moved "
              + pct([r.get("distance") or 0 for r in cancelled]) + " pt; were swipes "
              + f"{sum(1 for r in cancelled if r.get('swiping'))}")
        print("  recognizers: " + ", ".join(f"{k} ×{n}" for k, n in names.most_common(8)))


if __name__ == "__main__":
    main()
