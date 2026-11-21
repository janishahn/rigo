"""Scores laughter detection against the laughter tags of the sets that have them (`bench-laughter`).

A tag such as (lacht) has one time, where it sits between the aligned words of the transcript, not the start and end
of the laugh. A tag counts as found if a detected laugh is within TOLERANCE seconds of it, and a detected laugh with no
tag that close counts as false. Transcribers do not tag every laugh, so false laughs per hour are an upper bound.
Detections are the windows from a threshold on, joined where they overlap, as the app joins its windows."""

import json
import re
from collections import defaultdict

from bench.run import LAUGH_SETS, RESULTS, SETS

LAUGH = re.compile(r"lach|kicher", re.IGNORECASE)
TOLERANCE = 2.0
THRESHOLDS = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]


def detections(windows, threshold):
    out = []
    for start, end, confidence in windows:
        if confidence >= threshold:
            if out and start <= out[-1][1]:
                out[-1][1] = max(out[-1][1], end)
            else:
                out.append([start, end])
    return out


def main():
    totals = defaultdict(lambda: defaultdict(float))
    for set_name in LAUGH_SETS:
        manifest = SETS / set_name / "manifest.jsonl"
        if not manifest.exists():
            continue
        for row in map(json.loads, manifest.read_text().splitlines()):
            tags = [e["time"] for e in row["events"] if LAUGH.search(e["label"])]
            runs = {}
            for path in RESULTS.glob(f"{set_name}/*/{row['id']}.json"):
                result = json.loads(path.read_text())
                if "laughter" in result:
                    runs |= {(path.parent.name, t): detections(result["laughter"], t) for t in THRESHOLDS}
                elif "laughs" in result:
                    runs[(path.parent.name, None)] = [[laugh["start"], laugh["end"]] for laugh in result["laughs"]]
            for key, found in runs.items():
                acc = totals[(set_name, *key)]
                acc["hours"] += row["duration"] / 3600
                acc["tags"] += len(tags)
                acc["found"] += sum(any(s - TOLERANCE <= t <= e + TOLERANCE for s, e in found) for t in tags)
                acc["detections"] += len(found)
                acc["false"] += sum(not any(s - TOLERANCE <= t <= e + TOLERANCE for t in tags) for s, e in found)
    lines = [
        f"Tags found within {TOLERANCE:g} s, and detected laughs with no tag that close.",
        "",
        "| set | system | threshold | hours | tags | found % | detected | false | false per hour |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for (set_name, system, threshold), a in sorted(totals.items(), key=lambda kv: (kv[0][0], kv[0][1], kv[0][2] or 0)):
        found = f"{100 * a['found'] / a['tags']:.0f}" if a["tags"] else "–"
        lines.append(
            f"| {set_name} | {system} | {'app' if threshold is None else threshold} | {a['hours']:.1f} | {a['tags']:.0f} "
            f"| {found} | {a['detections']:.0f} | {a['false']:.0f} | {a['false'] / a['hours']:.1f} |"
        )
    report = "\n".join(lines)
    (RESULTS / "laughter.md").write_text(report + "\n")
    print(report)
