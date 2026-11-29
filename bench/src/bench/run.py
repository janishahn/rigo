import argparse
import json
import re
import subprocess
import sys
import tempfile
import time
from bisect import bisect_right
from pathlib import Path

import numpy as np
import soundfile as sf

BENCH = Path(__file__).resolve().parents[2]
SETS = BENCH / "data" / "sets"
RESULTS = BENCH / "results"
SWIFT = BENCH / "swift"
SWIFT_BIN = SWIFT / ".build/release/bench-swift"
APP_KIT = BENCH.parent / "app" / "TranscribeKit"
APP_BIN = APP_KIT / ".build/release/transcribe"
HEAD_MODEL = BENCH / "data" / "models" / "joint-head.mlmodelc"  # made by bench.export_head
# The commit of the app's speech model, `ModelFiles.parakeet`.
ULTRA = ("FluidInference/parakeet-ultra-coreml", "95eaa59a39d4394f047a4dc5cce480388a60d1b6")

ASR_SETS = [
    "de-read",
    "de-read-phone",
    "en-read",
    "de-events-phone",
    "de-conv-phone",
    "de-long-phone",
    "de-long-conv-phone",
    "de-terms",
    "de-terms-tts-phone",
    "de-interviews",
]
VAD_SETS = ["de-read-phone", "de-conv-phone", "de-events-phone"]
VOCAB_SETS = ["de-terms", "de-terms-tts-phone", "de-interviews"]
DIAR_SETS = ["de-conv", "de-conv-phone", "de-long-conv-phone", "de-interviews", "voxconverse", "ami-sdm", "ami-mhm"]
CONV_SETS = ["de-conv-phone", "de-long-conv-phone", "de-interviews"]
# Real interviews from openly licensed recordings and transcripts (bench.public_interviews): 36 hours, so only fast
# systems run on them.
PUBLIC_SETS = ["de-zenodo-vr", "de-wismut", "de-forschergeist"]
# One excerpt of each of their recordings, 3.3 hours, so that slow systems can be compared with them (`bench-compare`).
PUBLIC_SAMPLE = ["de-public-sample"]
# Sets with laughter tags (scored by bench-laughter), and the largest of them through a simulated phone.
LAUGH_SETS = ["de-interviews", "de-zenodo-vr", "de-wismut", "de-wismut-phone"]
SYSTEMS = {
    "parakeet-v3": ASR_SETS + PUBLIC_SETS + PUBLIC_SAMPLE,
    # Moondream's further training of v3, the app's speech model, from FluidInference's Core ML conversion at the
    # app's commit (`ModelFiles.parakeet`).
    "parakeet-ultra": ASR_SETS + PUBLIC_SETS + PUBLIC_SAMPLE,
    "apple": ASR_SETS + PUBLIC_SETS + PUBLIC_SAMPLE,
    "whisper-turbo": ASR_SETS + PUBLIC_SAMPLE,
    "qwen3-asr-1.7b": ASR_SETS,
    "canary-1b-v2": ASR_SETS,
    "whisper-turbo-german": ASR_SETS,
    "cohere-transcribe": ASR_SETS + PUBLIC_SAMPLE,
    # The same model through FluidAudio's Core ML port, as the app could run it, on pieces of at most 20 seconds.
    "cohere-coreml-20": PUBLIC_SAMPLE,
    "parakeet-v3+vad": VAD_SETS,
    "parakeet-v3+judge": VOCAB_SETS,
    "parakeet-v3+judge-absent": VOCAB_SETS,
    "whisper-turbo+vad": VAD_SETS,
    "qwen3-asr-1.7b+vad": VAD_SETS,
    "nemotron3-fast128": DIAR_SETS,
    "nemotron3-offline": DIAR_SETS,
    "community1": DIAR_SETS,
    # The app's pipeline end to end: its words should match parakeet-v3, its speakers nemotron3-offline.
    "app": CONV_SETS + PUBLIC_SETS + PUBLIC_SAMPLE,
    # The app's pipeline with the names it suggests (`Pipeline.recurringNames`) as candidates for bench-thresholds: it
    # never applies them, so its words are `app`'s.
    "app+names": CONV_SETS + PUBLIC_SETS + PUBLIC_SAMPLE,
    # The app's pipeline with each file's dictionary: its judge should match parakeet-v3+judge.
    "app+judge": VOCAB_SETS,
    "app+judge-absent": VOCAB_SETS,
    # The app's pipeline with Apple's recognizer as a second opinion, as the app runs it: its words are `app`'s with
    # Apple's in place of stretches where Parakeet left German, and each of Apple's alternatives has the judge's margin;
    # bench-second-opinion scores the marks.
    "app+second": CONV_SETS + PUBLIC_SETS + PUBLIC_SAMPLE + ["de-terms", "de-terms-tts-phone"],
    # The app as it runs with Cohere on (the default with more than 8 GB of memory): app+second, with Cohere
    # Transcribe's words in the stretches Parakeet is least sure of.
    "app+cohere": CONV_SETS + PUBLIC_SAMPLE,
    # The confidence of laughter in each window, from the app's classifier and from Gillick et al.'s detector.
    "apple-laughter": LAUGH_SETS,
    "gillick": LAUGH_SETS,
}
# Margins above which the app applies a match (Judge.auto) and lists it (Judge.review).
AUTO, REVIEW = 0.0, -5.0
SWIFT_SYSTEMS = {
    "parakeet-v3",
    "parakeet-ultra",
    "parakeet-v3+judge",
    "parakeet-v3+judge-absent",
    "apple",
    "nemotron3-fast128",
    "nemotron3-offline",
    "community1",
    "vad",
    "apple-laughter",
    "cohere-coreml-20",
}


def command(system, audio, lang, out, *extra):
    if system in SWIFT_SYSTEMS:
        argv = [SWIFT_BIN, system, audio, lang, out, *extra]
    elif system.startswith("app"):
        argv = [APP_BIN, audio, out] + (["--terms", *extra] if extra else [])
        if system in ("app+second", "app+cohere"):
            argv.append("--second-opinion")
        if system == "app+cohere":
            argv.append("--cohere")
    else:
        argv = [sys.executable, "-m", "bench.workers", system, audio, lang, out, *extra]
    return [str(a) for a in argv]


def vocabulary(row):
    """The words a user would enter for this file: the set's dictionary, or the terms marked in its segments."""
    return row.get("vocabulary") or sorted({t for s in row["segments"] for t in s.get("terms", [])})


def absent_vocabulary(set_name, row):
    """Terms that are not in the file: the other interviews' terms, or the other term set's terms. Every change
    a dictionary system makes with them is a false replacement."""
    from bench.score import normalize, occurrences  # bench.score imports this module

    if set_name == "de-interviews":
        rows = [json.loads(line) for line in (SETS / set_name / "manifest.jsonl").read_text().splitlines()]
        pool = {t for r in rows if r["id"] != row["id"] for t in vocabulary(r)}
    else:
        other = "de-terms" if set_name == "de-terms-tts-phone" else "de-terms-tts-phone"
        rows = [json.loads(line) for line in (SETS / other / "manifest.jsonl").read_text().splitlines()]
        pool = {t for r in rows for t in vocabulary(r)}
    ref = normalize(row["text"], "de")
    return sorted(t for t in pool if not occurrences(normalize(t, "de"), ref))


def candidates(transcript, source):
    """The app's matches of terms from `source`, "dictionary" or "name", as candidates for bench.thresholds, in the
    order of their words."""
    words = transcript["words"]
    return [
        {"i": i, "j": j, "span": " ".join(w["text"] for w in words[i:j]), "term": m["term"], "best": m["text"]}
        | {"kind": "judge" if "margin" in m else "respell", "margin": m.get("margin")}
        for m in sorted(transcript["matches"], key=lambda m: m["words"][0])
        if m["source"] == source
        for i, j in [m["words"]]
    ]


def judged(transcript, terms):
    """The app's transcript as a judge result: the words with the dictionary matches above AUTO applied, each new word
    with the time of the words it replaces and their speaker, and the matches as `candidates` for bench.thresholds.
    The app keeps only the candidates above REVIEW, which are enough for any threshold above it: a threshold selects a
    prefix of the candidates in the order of their margins."""
    words, out, k = transcript["words"], [], 0
    found = candidates(transcript, "dictionary")
    for c in found:
        if c["kind"] == "respell" or c["margin"] > AUTO:
            i, j, new = c["i"], c["j"], c["best"].split()
            start, step = words[i]["start"], (words[j - 1]["end"] - words[i]["start"]) / len(new)
            out += words[k:i] + [
                {"text": w, "start": start + n * step, "end": start + (n + 1) * step, "speaker": words[i]["speaker"]}
                for n, w in enumerate(new)
            ]
            k = j
    return {"words": out + words[k:], "candidates": found, "candidates_above": REVIEW, "terms": terms}


def timed(argv):
    proc = subprocess.run(["/usr/bin/time", "-l", *argv], capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(proc.stdout + proc.stderr)
    wall = float(re.search(r"([\d.]+) real", proc.stderr)[1])
    return wall, int(re.search(r"(\d+)\s+peak memory footprint", proc.stderr)[1]) // 2**20


def swapped_out_mb():
    """Memory swapped out since boot. Swapping during a run makes its time and memory numbers unreliable."""
    stat = subprocess.run(["vm_stat"], capture_output=True, text=True, check=True).stdout
    return int(re.search(r"Swapouts:\s+(\d+)", stat)[1]) * int(re.search(r"page size of (\d+) bytes", stat)[1]) // 2**20


def speech_only(system, audio, lang, out, tmp):
    """Time of the whole pipeline; memory of the larger of the two workers."""
    started = time.perf_counter()
    _, vad_mb = timed(command("vad", audio, lang, out))
    speech = json.loads(out.read_text())["speech"]
    if not speech:
        out.write_text(json.dumps({"words": [], "speech": []}))
        return time.perf_counter() - started, vad_mb
    x, sr = sf.read(audio, dtype="float32")
    pieces = [x[int(s * sr) : int(e * sr)] for s, e in speech]
    starts = np.cumsum([0] + [len(p) / sr for p in pieces[:-1]])
    sf.write(tmp / "speech.wav", np.concatenate(pieces), sr)
    _, mb = timed(command(system, tmp / "speech.wav", lang, out))
    result = json.loads(out.read_text())
    for w in result["words"]:
        k = bisect_right(starts, (w["start"] + w["end"]) / 2) - 1
        shift = speech[k][0] - starts[k]
        w["start"], w["end"] = w["start"] + shift, w["end"] + shift
    out.write_text(json.dumps(result | {"speech": speech}, ensure_ascii=False))
    return time.perf_counter() - started, max(vad_mb, mb)


def build_swift():
    subprocess.run(["swift", "build", "-c", "release", "--package-path", SWIFT], check=True)
    subprocess.run(["swift", "build", "-c", "release", "--package-path", APP_KIT], check=True)


def run_together(system, set_name, rows, out_dir):
    """Runs a set's files in one process, for a system that takes minutes to start. Each file's time is measured in
    the process, its memory is the process's peak."""
    rows = [r for r in rows if not (out_dir / f"{r['id']}.json").exists()]
    if not rows:
        return
    with tempfile.TemporaryDirectory() as d:
        outs = [Path(d) / f"{r['id']}.json" for r in rows]
        files = [a for r, out in zip(rows, outs) for a in (SETS / set_name / r["audio"], r["lang"], out)]
        swap_before = swapped_out_mb()
        try:
            _, footprint_mb = timed([str(a) for a in [SWIFT_BIN, system, *files]])
        except RuntimeError as e:
            (out_dir / "run.log").write_text(str(e))
            print(f"{set_name}/{system}: failed, see run.log")
            footprint_mb = None
        swap_mb = swapped_out_mb() - swap_before
        for row, out in zip(rows, outs):
            if not out.exists():
                continue
            result = json.loads(out.read_text())
            result |= {"wall_s": result.pop("wall"), "footprint_mb": footprint_mb, "swap_mb": swap_mb}
            result["duration"] = row["duration"]
            (out_dir / f"{row['id']}.json").write_text(json.dumps(result, ensure_ascii=False))
            print(f"{set_name}/{system}/{row['id']}: {row['duration'] / result['wall_s']:.0f}x real time")


def run(system, set_name):
    manifest = SETS / set_name / "manifest.jsonl"
    # de-interviews is built from private recordings and is missing for everyone else.
    if not manifest.exists():
        print(f"{set_name}: no manifest, skipped")
        return
    rows = [json.loads(line) for line in manifest.read_text().splitlines()]
    out_dir = RESULTS / set_name / system
    out_dir.mkdir(parents=True, exist_ok=True)
    if system.startswith("cohere-coreml-"):
        run_together(system, set_name, rows, out_dir)
        return
    base = system.removesuffix("+vad")
    with tempfile.TemporaryDirectory() as d:
        d = Path(d)
        out = d / "out.json"
        vocab = d / "vocabulary.json"
        if system.startswith("app+judge"):
            extra = [vocab]
        elif "+judge" in system:
            extra = [vocab, HEAD_MODEL]
        elif system == "parakeet-ultra":
            from huggingface_hub import snapshot_download

            extra = [snapshot_download(ULTRA[0], revision=ULTRA[1])]
        else:
            extra = []
        vocab.write_text(json.dumps(vocabulary(rows[0]), ensure_ascii=False))
        x, sr = sf.read(SETS / set_name / rows[0]["audio"], frames=20 * 16000)
        sf.write(d / "warmup.wav", x, sr)
        subprocess.run(command(base, d / "warmup.wav", rows[0]["lang"], out, *extra), capture_output=True, check=False)

        for row in rows:
            result_path = out_dir / f"{row['id']}.json"
            if result_path.exists():
                continue
            out.unlink(missing_ok=True)
            audio = SETS / set_name / row["audio"]
            terms = absent_vocabulary(set_name, row) if system.endswith("-absent") else vocabulary(row)
            vocab.write_text(json.dumps(terms, ensure_ascii=False))
            swap_before = swapped_out_mb()
            try:
                if system.endswith("+vad"):
                    wall, footprint_mb = speech_only(base, audio, row["lang"], out, d)
                else:
                    wall, footprint_mb = timed(command(system, audio, row["lang"], out, *extra))
            except RuntimeError as e:
                (out_dir / f"{row['id']}.log").write_text(str(e))
                print(f"{set_name}/{system}/{row['id']}: failed, see .log")
                continue
            result = json.loads(out.read_text())
            if system == "app":
                # The app's transcript document has the speaker turns as turns.
                result["segments"] = result.pop("turns")
            elif system.startswith("app+judge"):
                # Its speakers are checked by `app`.
                result = judged(result, terms)
            elif system == "app+names":
                # The app keeps the names above AUTO.
                names = candidates(result, "name")
                terms = sorted({c["term"] for c in names})
                result = {"words": result["words"], "candidates": names, "candidates_above": AUTO, "terms": terms}
            elif system in ("app+second", "app+cohere"):
                del result["turns"]
            result = result | {
                "wall_s": wall,
                "footprint_mb": footprint_mb,
                "swap_mb": swapped_out_mb() - swap_before,
                "duration": row["duration"],
            }
            result_path.write_text(json.dumps(result, ensure_ascii=False))
            print(
                f"{set_name}/{system}/{row['id']}: {row['duration'] / wall:.0f}x real time, {footprint_mb} MB, "
                f"{result['swap_mb']} MB swapped out"
            )


def main():
    parser = argparse.ArgumentParser(description="Run systems over their sets. Finished files are skipped.")
    parser.add_argument("systems", nargs="*", choices=list(SYSTEMS), help="default: all")
    parser.add_argument("--sets", nargs="+", help="run only these sets")
    args = parser.parse_args()
    systems = args.systems or list(SYSTEMS)
    if any(s in SWIFT_SYSTEMS or s.endswith("+vad") or s.startswith("app") for s in systems):
        build_swift()
    if any(s.startswith("parakeet-v3+judge") for s in systems) and not HEAD_MODEL.exists():
        subprocess.run([sys.executable, "-m", "bench.export_head"], check=True)
    for system in systems:
        for set_name in SYSTEMS[system]:
            if not args.sets or set_name in args.sets:
                run(system, set_name)
