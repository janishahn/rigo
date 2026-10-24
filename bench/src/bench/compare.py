"""Compares ASR systems on the same files (`bench-compare SET [SYSTEM ...]`).

For each system: the WER; the content WER, which leaves out the errors that transcription conventions decide; the
CER; the errors on reference words that no other system makes, which are its own weakness; and the stretches where it
leaves German. Then its errors by kind: particles that one side has and the other not, contractions and dialect forms,
spellings and compounds, repetitions and false starts, numbers as digits or words, and the rest, the content errors.
Then the errors every system makes, which are hard audio or a reference that differs from what was said: whether all
drop the word, all write the same other word, or differ. With `--show N`, N random errors that only the first system
makes, in context; with `--kind KIND`, N random errors of that kind instead."""

import argparse
import json
import random
import re
from collections import Counter

import jiwer

from bench.run import RESULTS, SETS
from bench.score import normalize

# Spellings that transcripts disagree on, mapped to one form on both sides. Short forms that are ambiguous alone
# ("ne": eine or the tag question; "des": Saxon das or the genitive) count only in place of their long form (`REDUCED`).
LENIENT = {
    "hab": "habe", "ham": "haben", "hamse": "haben sie", "is": "ist", "nich": "nicht", "net": "nicht",
    "nix": "nichts", "nischt": "nichts", "grad": "gerade", "grade": "gerade", "glaub": "glaube", "sach": "sage",
    "gabs": "gab es", "gibts": "gibt es", "gehts": "geht es", "wars": "war es", "hats": "hat es", "ists": "ist es",
    "isses": "ist es", "isser": "ist er", "wenns": "wenn es", "obs": "ob es", "wos": "wo es", "biste": "bist du",
    "haste": "hast du", "kannste": "kannst du", "willste": "willst du", "s": "es", "nen": "einen", "wär": "wäre",
    "ooch": "auch", "nu": "nun", "nochmal": "noch mal", "erstmal": "erst mal", "sowas": "so was",
    "garnicht": "gar nicht", "wieviel": "wie viel", "wieviele": "wie viele", "untertage": "unter tage",
    "übertage": "über tage", "nee": "nein", "nö": "nein",
}  # fmt: skip
REDUCED = {"ne": {"eine"}, "n": {"ein"}, "nen": {"einen"}, "nem": {"einem"}, "ner": {"einer"}, "m": {"dem", "einem"}, "des": {"das"}, "de": {"du", "die", "der"}}  # fmt: skip
# Reduced articles and pronouns, which one side writes and the other leaves out or joins to the word before.
CLITICS = {"n", "s", "m", "nen", "nem", "ner"}
# Discourse particles, which transcribers leave out or keep by their own rules.
PARTICLES = {"ja", "also", "halt", "eben", "ne", "genau", "irgendwie", "so", "mal", "naja", "na", "gell", "quasi", "sozusagen"}  # fmt: skip
NUMBER = re.compile(
    r"\d+|(ein|eins|zwei|drei|vier|fünf|sech|sechs|sieb|sieben|acht|neun|zehn|elf|zwölf|zwan|zig|dreissig|ssig|hundert"
    r"|tausend|und|komma)+(te|ten|ter|tes|tem|ste|sten|ster|stes|stem)?"
)
KINDS = ["particles", "contractions and dialect", "spelling and compounds", "repetitions and false starts", "numbers", "content"]  # fmt: skip
# English and Dutch words that German does not have. Three of them in six words are a stretch where a system left
# German; words the reference has, such as an English term the speaker used, do not count.
FOREIGN = {
    "the", "and", "of", "that", "its", "it's", "is", "we", "with", "have", "this", "they", "you", "what", "when",
    "there", "which", "would", "because", "then", "than", "our", "their", "from", "been", "were", "are", "or", "but",
    "just", "very", "about", "think", "know", "people", "had", "has", "my", "your", "his", "her", "she", "he", "him",
    "them", "who", "how",
    "een", "het", "niet", "wat", "dat", "wij", "zijn", "ook", "maar", "nog", "dus", "heb", "hebben", "toen", "waar",
    "naar", "van", "voor", "uit", "zo", "ik", "je", "jij", "hij", "zij", "ze", "mijn", "geen", "bedrijf", "zou",
    "kunnen", "moet",
}  # fmt: skip


def lenient(words):
    return " ".join(LENIENT.get(w, w) for w in words).split()


def repeats(words, i):
    """Whether words[i] is said again next to it, or starts the next word (a false start: "rus russen")."""
    w = words[i]
    after = words[i + 1] if i + 1 < len(words) else ""
    return (i > 0 and words[i - 1] == w) or after == w or (after.startswith(w) and len(w) < len(after))


def convention(r, h):
    """The kind of a run of edits, reference words r for hypothesis words h, that transcription conventions decide as
    a whole, or None."""
    if not r or not h:
        return "contractions and dialect" if len(r + h) == 1 and (r + h)[0] in CLITICS else None
    if "".join(r) == "".join(h):
        return "spelling and compounds"
    if "".join(lenient(r)) == "".join(lenient(h)):
        return "contractions and dialect"
    if len(r) == len(h) == 1:
        short, long = sorted((r[0], h[0]), key=len)
        # A final e dropped: "wüsst", "hätt", "würd", "heut".
        if long in REDUCED.get(short, ()) or (long == short + "e" and long.endswith(("te", "de"))):
            return "contractions and dialect"
    # Digits on one side and number words on the other; other digits are wrong numbers.
    if (
        any(w.isdigit() for w in r + h)
        and not all(w.isdigit() for w in r + h)
        and all(NUMBER.fullmatch(w) for w in r + h)
    ):
        return "numbers"
    return None


def kinds(ref, hyp):
    """The errors of hyp as (kind, reference index, reference words, hypothesis words, edits). Within each run of
    adjacent edits, the longest runs of up to six edits that a convention decides as a whole go first (`convention`).
    Each other edit has its own kind: a particle put in, left out or swapped, a word said again next to it or a false
    start, and otherwise content."""
    groups, joined = [], False
    for c in jiwer.process_words(" ".join(ref), " ".join(hyp)).alignments[0]:
        if c.type == "equal":
            joined = False
            continue
        if not joined:
            groups.append([])
        joined = True
        r, h = ref[c.ref_start_idx : c.ref_end_idx], hyp[c.hyp_start_idx : c.hyp_end_idx]
        if c.type == "substitute":
            groups[-1] += [(c.ref_start_idx + k, a, b, False) for k, (a, b) in enumerate(zip(r, h))]
            continue
        words, i0, span = (ref, c.ref_start_idx, r) if c.type == "delete" else (hyp, c.hyp_start_idx, h)
        again = span in (words[i0 + len(span) : i0 + 2 * len(span)], words[max(0, i0 - len(span)) : i0])
        for k, w in enumerate(span):
            repeated = again or repeats(words, i0 + k)
            groups[-1].append(
                (c.ref_start_idx + k, w, None, repeated) if c.type == "delete" else (c.ref_start_idx, None, w, repeated)
            )
    out = []
    for edits in groups:
        i = 0
        while i < len(edits):
            for size in range(min(6, len(edits) - i), 0, -1):
                r = [e[1] for e in edits[i : i + size] if e[1] is not None]
                h = [e[2] for e in edits[i : i + size] if e[2] is not None]
                if kind := convention(r, h):
                    break
            else:
                _, a, b, repeated = edits[i]
                if (a is None or a in PARTICLES) and (b is None or b in PARTICLES):
                    kind = "particles"
                elif repeated:
                    kind = "repetitions and false starts"
                else:
                    kind = "content"
            out.append((kind, edits[i][0], r, h, size))
            i += size
    return out


def outputs(ref, hyp):
    """What the system wrote for each reference word (the word, another word, or None for nothing), and how many
    words it inserted."""
    out, inserted = list(ref), 0
    for c in jiwer.process_words(" ".join(ref), " ".join(hyp)).alignments[0]:
        if c.type == "delete":
            out[c.ref_start_idx : c.ref_end_idx] = [None] * (c.ref_end_idx - c.ref_start_idx)
        elif c.type == "substitute":
            out[c.ref_start_idx : c.ref_end_idx] = hyp[c.hyp_start_idx : c.hyp_end_idx]
        elif c.type == "insert":
            inserted += c.hyp_end_idx - c.hyp_start_idx
    return out, inserted


def stretches(hyp, said):
    flags = [w in FOREIGN and w not in said for w in hyp]
    count = i = 0
    while i < len(flags):
        if sum(flags[i : i + 6]) >= 3:
            count += 1
            i += 6
        else:
            i += 1
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("set", help="a set, or SET:PREFIX for its files whose id starts with PREFIX")
    parser.add_argument("systems", nargs="*", help="default: every system with words for each file")
    parser.add_argument("--show", type=int, default=0, metavar="N", help="N errors only the first system makes")
    parser.add_argument("--kind", choices=KINDS, help="with --show: N of the first system's errors of this kind")
    args = parser.parse_args()
    set_name, _, prefix = args.set.partition(":")
    rows = [
        r
        for r in map(json.loads, (SETS / set_name / "manifest.jsonl").read_text().splitlines())
        if r["id"].startswith(prefix)
    ]
    systems = args.systems or sorted(
        d.name
        for d in (RESULTS / set_name).iterdir()
        if all((d / f"{r['id']}.json").exists() for r in rows)
        and "words" in json.loads((d / f"{rows[0]['id']}.json").read_text())
    )
    acc = {s: Counter() for s in systems}
    shared, same = Counter(), Counter()
    shown = []
    words = chars = 0
    for row in rows:
        ref = normalize(row["text"], "de").split()
        hyps = {
            s: normalize(
                " ".join(
                    w["text"] for w in json.loads((RESULTS / set_name / s / f"{row['id']}.json").read_text())["words"]
                ),
                "de",
            ).split()
            for s in systems
        }
        words += len(ref)
        chars += len("".join(ref))
        out = {s: outputs(ref, h)[0] for s, h in hyps.items()}
        for s, h in hyps.items():
            a = acc[s]
            for kind, i, r, w, n in kinds(ref, h):
                a["errors"] += n
                a[kind] += n
                if s == systems[0] and kind == args.kind:
                    shown.append(
                        (
                            row["id"],
                            " ".join(ref[max(0, i - 6) : i]),
                            " ".join(r),
                            " ".join(w),
                            " ".join(ref[i + len(r) : i + len(r) + 4]),
                        )
                    )
            a["char errors"] += round(jiwer.cer("".join(ref), "".join(h)) * len("".join(ref)))
            a["stretches"] += stretches(h, set(ref))
            for i, r in enumerate(ref):
                if out[s][i] != r and all(out[o][i] == r for o in systems if o != s):
                    a["own"] += 1
                    if s == systems[0] and not args.kind:
                        shown.append(
                            (row["id"], " ".join(ref[max(0, i - 6) : i]), r, out[s][i], " ".join(ref[i + 1 : i + 4]))
                        )
        for i, r in enumerate(ref):
            written = [out[s][i] for s in systems]
            if all(w != r for w in written):
                if all(w is None for w in written):
                    shared["all drop it"] += 1
                elif len(set(written)) == 1:
                    shared["all write the same other word"] += 1
                    same[(r, written[0])] += 1
                else:
                    shared["they differ"] += 1
    hours = sum(r["duration"] for r in rows) / 3600
    print(f"{args.set}: {len(rows)} files, {hours:.1f} h, {words} reference words\n")
    print("| system | WER % | content WER % | CER % | errors only it makes /100 words | leaves German /h |")
    print("|---|---|---|---|---|---|")
    for s, a in acc.items():
        print(
            f"| {s} | {100 * a['errors'] / words:.1f} | {100 * a['content'] / words:.1f} "
            f"| {100 * a['char errors'] / chars:.1f} | {100 * a['own'] / words:.1f} | {a['stretches'] / hours:.1f} |"
        )
    print("\nErrors by kind, per 100 reference words:\n")
    print("| system | " + " | ".join(KINDS) + " |")
    print("|---|" + "---|" * len(KINDS))
    for s, a in acc.items():
        print(f"| {s} | " + " | ".join(f"{100 * a[k] / words:.1f}" for k in KINDS) + " |")
    print(
        f"\nErrors every system makes: {100 * shared.total() / words:.1f} /100 words = "
        + ", ".join(f"{k} {100 * v / words:.1f}" for k, v in shared.most_common())
    )
    print("Commonest same other word:", ", ".join(f"{r} → {w} {k}" for (r, w), k in same.most_common(20)))
    random.seed(0)
    for file_id, before, r, w, after in random.sample(shown, min(args.show, len(shown))):
        print(f"\n{file_id}: {before} [{r or '–'} → {w or '–'}] {after}")


if __name__ == "__main__":
    main()
