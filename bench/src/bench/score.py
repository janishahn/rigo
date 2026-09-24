import json
import re
import unicodedata
from collections import defaultdict

import jiwer
from pyannote.core import Annotation, Segment
from pyannote.metrics.diarization import DiarizationErrorRate

from bench.run import RESULTS, SETS

FILLERS = {"äh", "ähm", "öh", "öhm", "hm", "hmm", "mhm", "uh", "um", "uhm", "er", "erm", "ah"}


def normalize(text):
    text = unicodedata.normalize("NFKC", text).lower().replace("ß", "ss")
    text = re.sub(r"[-‐–—/]", " ", text)
    text = re.sub(r"[^\w\s]|_", "", text)
    return " ".join(w for w in text.split() if w not in FILLERS)


def annotation(segments):
    a = Annotation()
    for i, s in enumerate(segments):
        if s["end"] > s["start"]:
            a[Segment(s["start"], s["end"]), i] = s["speaker"]
    return a


def main():
    manifests = {
        p.parent.name: {r["id"]: r for r in map(json.loads, p.read_text().splitlines())}
        for p in SETS.glob("*/manifest.jsonl")
    }
    asr, diar = defaultdict(lambda: defaultdict(float)), defaultdict(lambda: defaultdict(float))
    der0, der25 = DiarizationErrorRate(collar=0.0), DiarizationErrorRate(collar=0.5)
    for path in sorted(RESULTS.glob("*/*/*.json")):
        set_name, system = path.parent.parent.name, path.parent.name
        ref = manifests[set_name][path.stem]
        res = json.loads(path.read_text())
        acc = (asr if "words" in res else diar)[(set_name, system)]
        acc["files"] += 1
        acc["audio_s"] += res["duration"]
        acc["wall_s"] += res["wall_s"]
        acc["footprint_mb"] = max(acc["footprint_mb"], res["footprint_mb"])
        if "words" in res:
            out = jiwer.process_words(normalize(ref["text"]), normalize(" ".join(w["text"] for w in res["words"])))
            acc["ref_words"] += sum(len(r) for r in out.references)
            acc["sub"] += out.substitutions
            acc["del"] += out.deletions
            acc["ins"] += out.insertions
            acc["gap_s"] += sum(e - s - 2 for s, e in ref["gaps"])
            acc["gap_words"] += sum(
                1 for w in res["words"] for s, e in ref["gaps"] if s + 1 <= (w["start"] + w["end"]) / 2 <= e - 1
            )
        else:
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

    lines = [
        "## ASR",
        "",
        "| set | system | files | WER % | sub | del | ins | words in silence /10 min | speed ×RT | peak MB |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]
    for (s, sy), a in sorted(asr.items()):
        n = a["ref_words"]
        wer = 100 * (a["sub"] + a["del"] + a["ins"]) / n
        gap = f"{a['gap_words'] / a['gap_s'] * 600:.1f}" if a["gap_s"] else "–"
        lines.append(
            f"| {s} | {sy} | {a['files']:.0f} | {wer:.1f} | {100 * a['sub'] / n:.1f} | {100 * a['del'] / n:.1f} | "
            f"{100 * a['ins'] / n:.1f} | {gap} | {a['audio_s'] / a['wall_s']:.0f} | {a['footprint_mb']:.0f} |"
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
    report = "\n".join(lines)
    (RESULTS / "summary.md").write_text(report + "\n")
    print(report)
