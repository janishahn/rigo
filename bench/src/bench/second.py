"""The app's marks on uncertain words, with and without Apple's recognizer as a second opinion (`app+second` in
`bench-run`). For each confidence cut-off: the marks per 45 minutes, the share of them on a wrong word, the share of
all wrong words they cover, how often Apple's proposal is the reference's text, the proposals that differ from the
recognized words only in spelling after the benchmark's normalization (numbers, compounds), and the wrong words the
second opinion clears because Apple heard the same.

Marks as the app shows them: without a second opinion, each word below the cut-off; with it, each difference Apple
heard that has a word below the cut-off, as one mark with Apple's words as the proposal (without one where the judge
rejects Apple's words, margin below REJECTED_BELOW), or, where Apple heard nothing, the uncertain words as plain marks.
Uncertain words where Apple heard the same are not marked.

Then what applying Apple's proposals would do where the judge's margin, or Apple's own confidence, is above a
threshold: of the proposals that change the text, how many, how often Apple is right, and the alternatives fixed minus
those broken (ours right, Apple not), for all differences and for the marked ones."""

import json

import jiwer

from bench.run import CONV_SETS, PUBLIC_SAMPLE, RESULTS, SETS
from bench.score import normalize

CUTOFFS = [0.5, 0.6, 0.7, 0.8]
MARGINS = [-5, -2, 0, 2, 5]
# Transcript.Alternative.rejectedBelow: the app does not offer Apple's words below this margin.
REJECTED_BELOW = -10
CONFIDENCES = [0.5, 0.7, 0.9]


def reference_of(words, ref):
    """For each word: whether it is wrong, and the reference tokens it stands for (a deleted reference token goes with
    the word before it)."""
    toks, owner = [], []
    for i, w in enumerate(words):
        for t in normalize(w["text"], "de").split():
            toks.append(t)
            owner.append(i)
    wrong, refs = [False] * len(words), [[] for _ in words]
    for c in jiwer.process_words(" ".join(ref), " ".join(toks)).alignments[0]:
        for k in range(c.hyp_end_idx - c.hyp_start_idx):
            h = c.hyp_start_idx + k
            wrong[owner[h]] |= c.type != "equal"
            if c.type in ("equal", "substitute"):
                refs[owner[h]].append(c.ref_start_idx + k)
        if c.type == "delete" and c.hyp_start_idx > 0:
            refs[owner[c.hyp_start_idx - 1]] += range(c.ref_start_idx, c.ref_end_idx)
    return wrong, refs


def squash(text):
    return normalize(text, "de").replace(" ", "")


def score(rows):
    """Totals over files: minutes, wrong words, and per cut-off the counts for plain and second-opinion marks."""
    total = {"minutes": 0.0, "wrong": 0}
    for t in CUTOFFS:
        total[t] = dict.fromkeys(
            [
                "plain",
                "plain_hit",
                "plain_found",
                "second",
                "second_hit",
                "second_found",
                "proposals",
                "right",
                "spelling",
                "cleared",
            ],
            0,
        )
    for transcript, ref in rows:
        words, alts = transcript["words"], transcript["alternatives"] or []
        wrong, refs = reference_of(words, ref)
        conf = [w["confidence"] for w in words]
        covered = {i for a in alts for i in range(*a["words"])}
        total["minutes"] += transcript["duration"] / 60
        total["wrong"] += sum(wrong)
        for t in CUTOFFS:
            s = total[t]
            plain = [[i] for i in range(len(words)) if conf[i] < t]
            second = []
            for a in alts:
                span = range(*a["words"])
                unsure = [i for i in span if conf[i] < t]
                if not unsure:
                    continue
                if a["text"]:
                    second.append(list(span))
                    if a.get("margin", 0) < REJECTED_BELOW:
                        continue
                    s["proposals"] += 1
                    said = " ".join(ref[r] for r in sorted({r for i in span for r in refs[i]}))
                    s["right"] += squash(a["text"]) == said.replace(" ", "")
                    s["spelling"] += squash(a["text"]) == squash(" ".join(words[i]["text"] for i in span))
                else:
                    second += [[i] for i in unsure]
            for name, marks in [("plain", plain), ("second", second)]:
                s[name] += len(marks)
                s[name + "_hit"] += sum(any(wrong[i] for i in m) for m in marks)
                s[name + "_found"] += len({i for m in marks for i in m if wrong[i]})
            s["cleared"] += sum(1 for i in range(len(words)) if conf[i] < t and wrong[i] and i not in covered)
    return total


def table(total):
    per = 45 / total["minutes"]
    lines = [
        f"{total['minutes']:.0f} minutes, {total['wrong']} wrong words",
        "",
        (
            "| cut-off | marks | per 45 min | on a wrong word | wrong words covered | proposals | Apple right "
            "| spelling only | wrong words cleared per 45 min |"
        ),
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for t in CUTOFFS:
        s = total[t]
        for name in ["plain", "second"]:
            n = s[name]
            extra = (
                f"{s['proposals'] * per:.0f} | {100 * s['right'] / max(s['proposals'], 1):.0f} % "
                f"| {100 * s['spelling'] / max(s['proposals'], 1):.0f} % | {s['cleared'] * per:.1f}"
                if name == "second"
                else "| | |"
            )
            lines.append(
                f"| {t} | {'with Apple' if name == 'second' else 'alone'} | {n * per:.0f} "
                f"| {100 * s[name + '_hit'] / max(n, 1):.0f} % | {100 * s[name + '_found'] / max(total['wrong'], 1):.0f} % "
                f"| {extra} |"
            )
    return "\n".join(lines)


def proposals(rows, cutoff=0.6):
    """Apple's proposals that change the text: margin, confidence, whether a word is below the cut-off, whether Apple
    is right, and whether our words are."""
    out = []
    for transcript, ref in rows:
        words = transcript["words"]
        wrong, refs = reference_of(words, ref)
        for a in transcript["alternatives"]:
            span = range(*a["words"])
            if not a["text"] or squash(a["text"]) == squash(" ".join(words[i]["text"] for i in span)):
                continue
            said = " ".join(ref[r] for r in sorted({r for i in span for r in refs[i]}))
            right = squash(a["text"]) == said.replace(" ", "")
            marked = any(words[i]["confidence"] < cutoff for i in span)
            out.append((a["margin"], a["confidence"], marked, right, not any(wrong[i] for i in span)))
    return out


def arbitration(rows):
    per = 45 * 60 / sum(transcript["duration"] for transcript, _ in rows)
    found = proposals(rows)
    rules = [(f"margin > {m}", lambda p, m=m: p[0] > m) for m in MARGINS]
    rules += [(f"Apple's confidence > {c}", lambda p, c=c: p[1] > c) for c in CONFIDENCES]
    lines = [
        (
            "| applied where | all per 45 min | Apple right | fixed − broken per 45 min "
            "| marked per 45 min | Apple right | fixed − broken per 45 min |"
        ),
        "|---|---|---|---|---|---|---|",
    ]
    for name, rule in rules:
        cells = []
        for pool in (found, [p for p in found if p[2]]):
            chosen = [p for p in pool if rule(p)]
            right = sum(p[3] for p in chosen)
            broken = sum(p[4] and not p[3] for p in chosen)
            cells.append(
                f"{len(chosen) * per:.0f} | {100 * right / max(len(chosen), 1):.0f} % | {(right - broken) * per:+.1f}"
            )
        lines.append(f"| {name} | " + " | ".join(cells) + " |")
    return "\n".join(lines)


def results(set_name, system):
    folder = RESULTS / set_name / system
    manifest = {r["id"]: r for r in map(json.loads, (SETS / set_name / "manifest.jsonl").read_text().splitlines())}
    return [
        (json.loads(path.read_text()), normalize(manifest[path.stem]["text"], "de").split())
        for path in sorted(folder.glob("*.json"))
    ]


def main():
    for set_name in CONV_SETS + PUBLIC_SAMPLE:
        if (RESULTS / set_name / "app+second").exists():
            rows = results(set_name, "app+second")
            print(f"## {set_name}\n\n{table(score(rows))}\n\nApplying Apple's proposals:\n\n{arbitration(rows)}\n")
