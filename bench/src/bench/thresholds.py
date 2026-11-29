"""Margin thresholds of the dictionary judge (`parakeet-v3+judge` in `bench-run`, or the app's, `app+judge`), from
the candidates stored in its results: for each threshold, the WER, the dictionary terms found, extra term
occurrences, and how many replacements change the text, each on its own making it better or worse. With --absent,
the control, where every change is a false replacement. With `--system app+names`, the names the app suggests, as if
they were applied."""

import argparse
import json

import numpy as np

from bench.run import RESULTS, SETS, SYSTEMS, vocabulary
from bench.score import errors, normalize, occurrences


def select(cands, threshold):
    """Non-overlapping candidates above the threshold, larger margins first; respellings always."""
    chosen, used = [], set()
    pool = [c for c in cands if c["kind"] == "respell" or c["margin"] > threshold]
    for c in sorted(pool, key=lambda c: -c["margin"] if c["kind"] == "judge" else -np.inf):
        span = set(range(c["i"], c["j"]))
        if not span & used:
            chosen.append(c)
            used |= span
    return chosen


def apply(words, accepted):
    """Words with the accepted replacements."""
    out, k = [], 0
    for c in sorted(accepted, key=lambda c: c["i"]):
        out += words[k : c["i"]] + [{"text": w} for w in c["best"].split()]
        k = c["j"]
    return out + words[k:]


def text(words):
    return normalize(" ".join(w["text"] for w in words), "de")


def sweep(set_name, system):
    rows = {r["id"]: r for r in map(json.loads, (SETS / set_name / "manifest.jsonl").read_text().splitlines())}
    files = []
    for path in sorted((RESULTS / set_name / system).glob("*.json")):
        result = json.loads(path.read_text())
        # Candidates index the words before replacement: those of the same speech model, file and settings.
        asr = "parakeet-v3" if system.startswith("parakeet-v3") else "parakeet-ultra"
        words = json.loads((RESULTS / set_name / asr / path.name).read_text())["words"]
        for c in result["candidates"]:
            assert " ".join(w["text"] for w in words[c["i"] : c["j"]]) == c["span"], (path, c)
        files.append((rows[path.stem], words, result))
    print(f"\n{set_name} {system}\n")
    print("| threshold | WER % | terms found % | extra | changed | better | worse |")
    print("|---|---|---|---|---|---|---|")
    # The app keeps only the candidates above its review threshold, so lower thresholds cannot be computed.
    floor = max((result.get("candidates_above", -np.inf) for _, _, result in files), default=-np.inf)
    for threshold in [None, 5, 2, 0, -2, -3, -5, -8]:
        if threshold is not None and threshold < floor:
            continue
        err = n = found = total = extra = changed = better = worse = 0
        for row, words, result in files:
            accepted = [] if threshold is None else select(result["candidates"], threshold)
            ref, base = normalize(row["text"], "de"), text(words)
            base_errors = errors(ref, base)
            for c in accepted:
                alone = text(apply(words, [c]))
                if alone != base:
                    delta = errors(ref, alone) - base_errors
                    changed, better, worse = changed + 1, better + (delta < 0), worse + (delta > 0)
            hyp = text(apply(words, accepted))
            err, n = err + errors(ref, hyp), n + len(ref.split())
            for term in {normalize(t, "de") for t in vocabulary(row) + result["terms"]}:
                r, h = occurrences(term, ref), occurrences(term, hyp)
                total, found, extra = total + r, found + min(r, h), extra + max(0, h - r)
        name = "none" if threshold is None else f"> {threshold}"
        found_pct = f"{100 * found / total:.1f}" if total else "–"
        print(f"| {name} | {100 * err / n:.2f} | {found_pct} | {extra} | {changed} | {better} | {worse} |")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sets", nargs="+", help="default: the system's sets")
    parser.add_argument("--absent", action="store_true", help="the control: terms that are not in the file")
    parser.add_argument(
        "--system", default="parakeet-v3+judge", choices=["parakeet-v3+judge", "app+judge", "app+names"]
    )
    args = parser.parse_args()
    system = args.system + ("-absent" if args.absent else "")
    for set_name in args.sets or SYSTEMS[args.system]:
        if (RESULTS / set_name / system).exists():
            sweep(set_name, system)
