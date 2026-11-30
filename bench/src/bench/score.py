import argparse
import json
import re
import unicodedata
from collections import defaultdict

import jiwer
import numpy as np
from pyannote.core import Annotation, Segment
from pyannote.metrics.diarization import DiarizationErrorRate
from scipy.optimize import linear_sum_assignment

from bench.run import RESULTS, SETS, SYSTEMS, vocabulary

ENGLISH = {"the", "and", "of", "is", "that", "this", "with", "for", "are", "be", "it", "you", "they", "we", "to", "a"}
FILLERS = {"äh", "ähm", "öh", "öhm", "hm", "hmm", "mhm", "uh", "uhm", "erm", "ah"}
# "er" (he) and "um" (around) are German words, so they only count as fillers in English.
ENGLISH_FILLERS = FILLERS | {"er", "um"}


def normalize(text, lang):
    text = unicodedata.normalize("NFKC", text).lower().replace("ß", "ss")
    text = re.sub(r"[-‐–—/]", " ", text)
    text = re.sub(r"[^\w\s]|_", "", text)
    fillers = ENGLISH_FILLERS if lang == "en" else FILLERS
    return " ".join(w for w in text.split() if w not in fillers)


def annotation(segments):
    a = Annotation()
    for i, s in enumerate(segments):
        if s["end"] > s["start"]:
            a[Segment(s["start"], s["end"]), i] = s["speaker"]
    return a


def errors(ref, hyp):
    if not ref or not hyp:
        return len(ref.split()) + len(hyp.split())
    out = jiwer.process_words(ref, hyp)
    return out.substitutions + out.deletions + out.insertions


def speaker_errors(refs, hyps):
    r, h = list(refs.values()), list(hyps.values())
    n = max(len(r), len(h))
    cost = np.array([[errors(a, b) for b in h + [""] * (n - len(h))] for a in r + [""] * (n - len(r))])
    return cost[linear_sum_assignment(cost)].sum()


def words_by_speaker(words, turns, lang):
    if not turns:
        return {"unassigned": normalize(" ".join(w["text"] for w in words), lang)}
    starts, ends = np.array([t["start"] for t in turns]), np.array([t["end"] for t in turns])
    out = defaultdict(list)
    for w in words:
        out[turns[np.argmax(np.minimum(ends, w["end"]) - np.maximum(starts, w["start"]))]["speaker"]].append(w["text"])
    return {s: normalize(" ".join(ws), lang) for s, ws in out.items()}


def occurrences(term, text):
    return len(re.findall(rf"(?<!\S){re.escape(term)}(?!\S)", text))


def main():
    parser = argparse.ArgumentParser(description="Score the results and write results/summary.md.")
    parser.add_argument("--all", action="store_true", help="also results of systems or sets bench-run no longer runs")
    args = parser.parse_args()
    manifests = {
        p.parent.name: {r["id"]: r for r in map(json.loads, p.read_text().splitlines())}
        for p in SETS.glob("*/manifest.jsonl")
    }
    asr, diar = defaultdict(lambda: defaultdict(float)), defaultdict(lambda: defaultdict(float))
    der0, der25 = DiarizationErrorRate(collar=0.0), DiarizationErrorRate(collar=0.5)
    by_file = defaultdict(dict)
    for path in sorted(RESULTS.glob("*/*/*.json")):
        set_name, system = path.parent.parent.name, path.parent.name
        if not args.all and set_name not in SYSTEMS.get(system, []):
            continue
        ref = manifests[set_name][path.stem]
        res = json.loads(path.read_text())
        by_file[(set_name, path.stem)][system] = res
        # A system that writes words and segments, such as the app, counts in both tables.
        tables = []
        if "words" in res:
            tables.append(asr)
        if "segments" in res:
            tables.append(diar)
        for table in tables:
            acc = table[(set_name, system)]
            acc["files"] += 1
            acc["audio_s"] += res["duration"]
            acc["wall_s"] += res["wall_s"]
            acc["footprint_mb"] = max(acc["footprint_mb"], res["footprint_mb"])
        if "words" in res:
            acc = asr[(set_name, system)]
            ref_text, hyp_text = (
                normalize(ref["text"], ref["lang"]).split(),
                normalize(" ".join(w["text"] for w in res["words"]), ref["lang"]).split(),
            )
            out = jiwer.process_words(" ".join(ref_text), " ".join(hyp_text))
            acc["english"] += sum(w in ENGLISH for w in hyp_text) - sum(w in ENGLISH for w in ref_text)
            acc["ref_words"] += sum(len(r) for r in out.references)
            acc["sub"] += out.substitutions
            acc["del"] += out.deletions
            acc["ins"] += out.insertions
            acc["gap_s"] += sum(e - s - 2 for s, e in ref["gaps"])
            acc["gap_words"] += sum(
                1 for w in res["words"] for s, e in ref["gaps"] if s + 1 <= (w["start"] + w["end"]) / 2 <= e - 1
            )
        if "segments" in res:
            acc = diar[(set_name, system)]
            r, h = annotation(ref["segments"]), annotation(res["segments"])
            uem = Segment(0, ref["duration"])
            d0 = der0(r, h, uem=uem, detailed=True)
            d25 = der25(r, h, uem=uem, detailed=True)
            acc["miss"] += d0["missed detection"]
            acc["fa"] += d0["false alarm"]
            acc["conf"] += d0["confusion"]
            acc["total"] += d0["total"]
            acc["err25"] += d25["missed detection"] + d25["false alarm"] + d25["confusion"]
            acc["total25"] += d25["total"]
            count_err = len(set(h.labels())) - len(set(r.labels()))
            acc["count_exact"] += count_err == 0
            acc["count_abs_err"] += abs(count_err)

    who, terms = defaultdict(lambda: defaultdict(float)), defaultdict(lambda: defaultdict(float))
    for (set_name, file_id), results in by_file.items():
        row = manifests[set_name][file_id]
        segments, lang = row["segments"], row["lang"]
        ref_text = normalize(row["text"], lang)
        turns = {"reference": segments} | {sy: r["segments"] for sy, r in results.items() if "segments" in r}
        ref_by_speaker = defaultdict(list)
        for s in segments:
            ref_by_speaker[s["speaker"]].append(s["text"])
        refs = {spk: normalize(" ".join(t), lang) for spk, t in ref_by_speaker.items()}
        for system, res in results.items():
            if "words" not in res:
                continue
            # Each dictionary term is counted as a whole word or phrase in the file. Occurrences beyond the
            # reference count are wrong insertions, which is what a vocabulary rescorer risks. Judge results
            # store the dictionary they got, which for the absent control has only terms that are not in the file.
            hyp_text = normalize(" ".join(w["text"] for w in res["words"]), lang)
            for term in {normalize(t, lang) for t in vocabulary(row) + res.get("terms", [])}:
                in_ref, in_hyp = occurrences(term, ref_text), occurrences(term, hyp_text)
                terms[(set_name, system)]["total"] += in_ref
                terms[(set_name, system)]["found"] += min(in_ref, in_hyp)
                terms[(set_name, system)]["extra"] += max(0, in_hyp - in_ref)
            if len(refs) < 2 or not all(refs.values()):
                continue
            hyps = {diarizer: words_by_speaker(res["words"], t, lang) for diarizer, t in turns.items()}
            if res["words"] and "speaker" in res["words"][0]:
                # The speakers the system gave its words itself, such as the app.
                own = defaultdict(list)
                for w in res["words"]:
                    own[w["speaker"]].append(w["text"])
                hyps["own"] = {spk: normalize(" ".join(ws), lang) for spk, ws in own.items()}
            for diarizer, by_speaker in hyps.items():
                acc = who[(set_name, system, diarizer)]
                acc["files"] += 1
                acc["errors"] += speaker_errors(refs, by_speaker)
                acc["ref_words"] += sum(len(t.split()) for t in refs.values())

    lines = [
        "## ASR",
        "",
        "| set | system | files | WER % | sub | del | ins | words in silence /10 min | extra English words /1000 | speed ×RT | peak MB |",
        "|---|---|---|---|---|---|---|---|---|---|---|",
    ]
    for (s, sy), a in sorted(asr.items()):
        n = a["ref_words"]
        wer = 100 * (a["sub"] + a["del"] + a["ins"]) / n
        gap = f"{a['gap_words'] / a['gap_s'] * 600:.1f}" if a["gap_s"] else "–"
        lines.append(
            f"| {s} | {sy} | {a['files']:.0f} | {wer:.1f} | {100 * a['sub'] / n:.1f} | {100 * a['del'] / n:.1f} | "
            f"{100 * a['ins'] / n:.1f} | {gap} | {1000 * a['english'] / n:.1f} | {a['audio_s'] / a['wall_s']:.0f} | "
            f"{a['footprint_mb']:.0f} |"
        )
    lines += [
        "",
        "## Diarization",
        "",
        "| set | system | files | DER % (no collar) | miss | false alarm | confusion | DER % (±0.25 s) | exact speaker count | mean count error | speed ×RT | peak MB |",
        "|---|---|---|---|---|---|---|---|---|---|---|---|",
    ]
    for (s, sy), a in sorted(diar.items()):
        t = a["total"]
        der = 100 * (a["miss"] + a["fa"] + a["conf"]) / t
        lines.append(
            f"| {s} | {sy} | {a['files']:.0f} | {der:.1f} | {100 * a['miss'] / t:.1f} | "
            f"{100 * a['fa'] / t:.1f} | {100 * a['conf'] / t:.1f} | {100 * a['err25'] / a['total25']:.1f} | "
            f"{a['count_exact']:.0f}/{a['files']:.0f} | {a['count_abs_err'] / a['files']:.1f} | "
            f"{a['audio_s'] / a['wall_s']:.0f} | {a['footprint_mb']:.0f} |"
        )
    lines += [
        "",
        "## Who said what",
        "",
        "| set | ASR system | speakers from | files | cpWER % |",
        "|---|---|---|---|---|",
    ]
    for (s, sy, d), a in sorted(who.items()):
        lines.append(f"| {s} | {sy} | {d} | {a['files']:.0f} | {100 * a['errors'] / a['ref_words']:.1f} |")
    lines += [
        "",
        "## Dictionary terms",
        "",
        "| set | system | occurrences | found % | extra occurrences |",
        "|---|---|---|---|---|",
    ]
    for (s, sy), a in sorted(terms.items()):
        if a["total"]:
            lines.append(f"| {s} | {sy} | {a['total']:.0f} | {100 * a['found'] / a['total']:.1f} | {a['extra']:.0f} |")
    report = "\n".join(lines)
    (RESULTS / "summary.md").write_text(report + "\n")
    print(report)
