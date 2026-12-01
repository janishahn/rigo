"""The app's marks on uncertain words, with and without Apple's recognizer as a second opinion (`app+second` in
`bench-run`). Without one, each word below a confidence cut-off; for each cut-off, the marks per 45 minutes, the share
of them on a wrong word, and the share of all wrong words they cover. With one, as the app shows them: each difference
Apple heard that needs a check (`needs_check`, Marks.swift's `needsCheck`), as one mark, with Apple's words as the
proposal where it heard some, the judge does not reject them (margin below REJECTED_BELOW) and Cohere did not write
the words; also how often Apple's proposal is the reference's text, the proposals that differ from the recognized words
only in spelling after the benchmark's normalization (numbers, compounds), and the wrong words where Apple heard the
same, which are never marked. Recordings without a second opinion are counted apart and left out.

Then what applying Apple's proposals would do where the judge's margin, or Apple's own confidence, is above a
threshold: of the proposals that change the text, how many, how often Apple is right, and the alternatives fixed minus
those broken (ours right, Apple not), for all differences and for the marked ones."""

import argparse
import json
import math

import jiwer

from bench.run import CONV_SETS, PUBLIC_SAMPLE, RESULTS, SETS
from bench.score import normalize

CUTOFFS = [0.5, 0.6, 0.7, 0.8]
MARGINS = [-5, -2, 0, 2, 5]
# Transcript.Alternative.rejectedBelow: the app does not offer Apple's words below this margin.
REJECTED_BELOW = -10
CONFIDENCES = [0.5, 0.7, 0.9]


def needs_check(alternative, conf):
    """Marks.swift's `needsCheck`: a score for the words of a difference, a logistic regression without regularization
    fit on `app+second`'s de-public-sample, above which they are marked; without the judge's margin, a cut-off at 0.6."""
    lowest = min(conf[i] for i in range(*alternative["words"]))
    if alternative.get("margin") is None:
        return lowest < 0.6
    p = min(max(lowest, 0.001), 0.999)
    score = (
        1.478
        - 0.378 * math.log(p / (1 - p))
        + 0.080 * min(max(alternative["margin"], -15), 5)
        - (0.615 if not alternative["text"] else 0)
        + 1.118 * math.log(alternative["words"][1] - alternative["words"][0])
        + (1.212 if alternative.get("misspelled") else 0)
    )
    return score >= 2.2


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
    """Totals over files: minutes, wrong words, wrong words where Apple heard the same, and the counts of the marks
    without a second opinion per cut-off and with one."""
    total = {"minutes": 0.0, "wrong": 0, "agreed": 0}
    for key in CUTOFFS + ["app"]:
        total[key] = dict.fromkeys(["marks", "hit", "found", "proposals", "right", "spelling"], 0)
    for transcript, ref in rows:
        words, alts = transcript["words"], transcript["alternatives"]
        wrong, refs = reference_of(words, ref)
        conf = [w["confidence"] for w in words]
        covered = {i for a in alts for i in range(*a["words"])}
        total["minutes"] += transcript["duration"] / 60
        total["wrong"] += sum(wrong)
        total["agreed"] += sum(1 for i in range(len(words)) if wrong[i] and i not in covered)
        marked = {t: [[i] for i in range(len(words)) if conf[i] < t] for t in CUTOFFS}
        marked["app"] = []
        s = total["app"]
        for a in alts:
            if not needs_check(a, conf):
                continue
            span = list(range(*a["words"]))
            marked["app"].append(span)
            if (
                a["text"]
                and (a.get("margin") or 0) >= REJECTED_BELOW
                and not any(words[i].get("retranscribed") for i in span)
            ):
                s["proposals"] += 1
                said = " ".join(ref[r] for r in sorted({r for i in span for r in refs[i]}))
                s["right"] += squash(a["text"]) == said.replace(" ", "")
                s["spelling"] += squash(a["text"]) == squash(" ".join(words[i]["text"] for i in span))
        for key, marks in marked.items():
            total[key]["marks"] += len(marks)
            total[key]["hit"] += sum(any(wrong[i] for i in m) for m in marks)
            total[key]["found"] += len({i for m in marks for i in m if wrong[i]})
    return total


def table(total):
    per = 45 / total["minutes"]
    lines = [
        (
            f"{total['minutes']:.0f} minutes, {total['wrong']} wrong words; with Apple, {total['agreed'] * per:.0f} "
            "wrong words per 45 min are where it heard the same, never marked"
        ),
        "",
        "| marks | per 45 min | on a wrong word | wrong words covered | proposals per 45 min | Apple right | spelling only |",
        "|---|---|---|---|---|---|---|",
    ]
    for key in CUTOFFS + ["app"]:
        s = total[key]
        name = f"alone, below {key}" if key != "app" else "with Apple, as the app"
        extra = (
            f"{s['proposals'] * per:.0f} | {100 * s['right'] / max(s['proposals'], 1):.0f} % "
            f"| {100 * s['spelling'] / max(s['proposals'], 1):.0f} %"
            if key == "app"
            else "| |"
        )
        lines.append(
            f"| {name} | {s['marks'] * per:.0f} | {100 * s['hit'] / max(s['marks'], 1):.0f} % "
            f"| {100 * s['found'] / max(total['wrong'], 1):.0f} % | {extra} |"
        )
    return "\n".join(lines)


def proposals(rows):
    """Apple's proposals that change the text: margin, confidence, whether the app marks them, whether Apple is right,
    and whether our words are."""
    out = []
    for transcript, ref in rows:
        words = transcript["words"]
        wrong, refs = reference_of(words, ref)
        conf = [w["confidence"] for w in words]
        for a in transcript["alternatives"]:
            span = range(*a["words"])
            if not a["text"] or squash(a["text"]) == squash(" ".join(words[i]["text"] for i in span)):
                continue
            said = " ".join(ref[r] for r in sorted({r for i in span for r in refs[i]}))
            right = squash(a["text"]) == said.replace(" ", "")
            marked = needs_check(a, conf)
            out.append((a.get("margin"), a["confidence"], marked, right, not any(wrong[i] for i in span)))
    return out


def arbitration(rows):
    per = 45 * 60 / sum(transcript["duration"] for transcript, _ in rows)
    found = proposals(rows)
    # Alternatives the judge did not score have no margin and stay out of the margin rules.
    rules = [(f"margin > {m}", lambda p, m=m: p[0] is not None and p[0] > m) for m in MARGINS]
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--system", default="app+second", choices=["app+second", "app+cohere"])
    system = parser.parse_args().system
    for set_name in CONV_SETS + PUBLIC_SAMPLE:
        if (RESULTS / set_name / system).exists():
            rows = results(set_name, system)
            # A transcript has no alternatives where Apple did not listen, as where it does not know the language.
            heard = [row for row in rows if row[0].get("alternatives") is not None]
            print(f"## {set_name}\n")
            if len(heard) < len(rows):
                print(f"{len(rows) - len(heard)} of {len(rows)} recordings have no second opinion and are left out.\n")
            if heard:
                print(f"{table(score(heard))}\n\nApplying Apple's proposals:\n\n{arbitration(heard)}\n")
