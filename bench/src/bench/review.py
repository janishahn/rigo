"""Prepare and score blind editing and laughter trials on public interviews."""

import argparse
import csv
import json
import random
from pathlib import Path

import soundfile as sf

from bench.laughter import detections
from bench.run import PUBLIC_SETS, RESULTS, SETS


def editing(rng):
    sample = SETS / "de-public-sample"
    rows = list(map(json.loads, (sample / "manifest.jsonl").read_text().splitlines()))
    for name in PUBLIC_SETS:
        prefix = name.removeprefix("de-") + "--"
        choices = [r for r in rows if r["id"].startswith(prefix)]
        if not choices:
            raise SystemExit(f"No {name} interviews in {sample}.")
        row = rng.choice(choices)
        yield sample / row["audio"], 0, row["duration"], None


def laughter(rng):
    groups = {False: [], True: []}
    for name in ("de-zenodo-vr", "de-wismut"):
        for row in map(json.loads, (SETS / name / "manifest.jsonl").read_text().splitlines()):
            path = RESULTS / name / "apple-laughter" / f"{row['id']}.json"
            windows = json.loads(path.read_text())["laughter"]
            higher = detections(windows, 0.5)
            for start, end in detections(windows, 0.4):
                kept = any(start <= a and b <= end for a, b in higher)
                groups[kept].append((SETS / name / row["audio"], start, end, kept))
    for group in groups.values():
        if len(group) < 20:
            raise SystemExit("Need at least 20 retained and 20 dropped detections for the laughter trial.")
        yield from rng.sample(group, 20)


def prepare(folder, trial, seed):
    rng = random.Random(seed)
    clips = list(editing(rng) if trial == "edit" else laughter(rng))
    rng.shuffle(clips)
    folder.mkdir(parents=True)
    key = {}
    for i, (path, start, end, kept) in enumerate(clips, 1):
        name = f"{i:02}.wav"
        rate = sf.info(path).samplerate
        context = 2 if trial == "laughter" else 0
        left = max(0, start - context)
        audio, _ = sf.read(path, start=round(left * rate), stop=round((end + context) * rate), dtype="int16")
        sf.write(folder / name, audio, rate)
        key[name] = {"source": path.name, "start": start, "end": end, "kept": kept, "seconds": len(audio) / rate}
    (folder / "key.json").write_text(json.dumps(key, indent=2))
    with (folder / "ratings.csv").open("w", newline="") as file:
        writer = csv.writer(file)
        if trial == "edit":
            writer.writerow(["clip", "edit_seconds", "meaning_errors", "speaker_errors", "correct_quotes"])
            writer.writerows([name, "", "", "", ""] for name in key)
        else:
            writer.writerow(["clip", "start_s", "end_s", "laugh"])
            for name, item in key.items():
                start = min(2, item["start"])
                writer.writerow([name, start, round(start + item["end"] - item["start"], 3), ""])


def score(folder):
    key = json.loads((folder / "key.json").read_text())
    with (folder / "ratings.csv").open(newline="") as file:
        rows = list(csv.DictReader(file))
    if sorted(r.get("clip") or "" for r in rows) != sorted(key):
        raise SystemExit("Rate every clip exactly once.")

    def number(row, field, maximum=None):
        value = row.get(field)
        if not value or not value.isdecimal() or (maximum is not None and int(value) > maximum):
            raise SystemExit(f"{row['clip']}: invalid or missing {field}.")
        return int(value)

    if key[rows[0]["clip"]]["kept"] is None:
        hours = sum(item["seconds"] for item in key.values()) / 3600
        minutes = sum(number(r, "edit_seconds") for r in rows) / 60
        meaning = sum(number(r, "meaning_errors") for r in rows)
        speakers = sum(number(r, "speaker_errors") for r in rows)
        quotes = sum(number(r, "correct_quotes", 2) for r in rows)
        print(f"{minutes:.1f} editing minutes for {hours * 60:.1f} audio minutes ({minutes / hours:.1f} min/audio h)")
        print(f"{meaning} meaning errors, {speakers} speaker errors, {quotes}/{2 * len(rows)} correct quotes")
    else:
        for kept, group in [(False, "Dropped"), (True, "Retained")]:
            heard = [number(r, "laugh", 1) for r in rows if key[r["clip"]]["kept"] == kept]
            print(f"{group} at 0.5: {sum(heard)}/{len(heard)} contained laughter")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["edit", "laughter", "score"])
    parser.add_argument("folder", type=Path, help="new trial folder, or an existing one to score")
    parser.add_argument("--seed", type=int, default=7)
    args = parser.parse_args()
    try:
        if args.action == "score":
            score(args.folder)
        else:
            prepare(args.folder, args.action, args.seed)
    except (FileNotFoundError, FileExistsError) as error:
        parser.error(str(error))
