import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import soundfile as sf

BENCH = Path(__file__).resolve().parents[2]
SETS = BENCH / "data" / "sets"
RESULTS = BENCH / "results"
SWIFT = BENCH / "swift"
SWIFT_BIN = SWIFT / ".build/release/bench-swift"

ASR_SETS = ["de-read", "de-read-phone", "en-read", "de-conv-phone", "de-long-phone"]
DIAR_SETS = ["de-conv", "de-conv-phone", "voxconverse", "ami-sdm", "ami-mhm"]
SYSTEMS = {
    "parakeet-v3": ("swift", ASR_SETS),
    "apple": ("swift", ASR_SETS),
    "whisper-turbo": ("python", ASR_SETS),
    "qwen3-asr-1.7b": ("python", ASR_SETS),
    "nemotron3": ("swift", DIAR_SETS),
    "community1": ("swift", DIAR_SETS),
}


def command(system, audio, lang, out):
    if SYSTEMS[system][0] == "swift":
        argv = [SWIFT_BIN, system, audio, lang, out]
    else:
        argv = [sys.executable, "-m", "bench.workers", system, audio, lang, out]
    return [str(a) for a in argv]


def build_swift():
    subprocess.run(["swift", "build", "-c", "release", "--package-path", SWIFT], check=True)


def run(system, set_name):
    rows = [json.loads(line) for line in (SETS / set_name / "manifest.jsonl").read_text().splitlines()]
    out_dir = RESULTS / set_name / system
    out_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d) / "out.json"
        warmup = Path(d) / "warmup.wav"
        x, sr = sf.read(SETS / set_name / rows[0]["audio"], frames=20 * 16000)
        sf.write(warmup, x, sr)
        subprocess.run(command(system, warmup, rows[0]["lang"], tmp), capture_output=True, check=False)

        for row in rows:
            result_path = out_dir / f"{row['id']}.json"
            if result_path.exists():
                continue
            tmp.unlink(missing_ok=True)
            argv = command(system, SETS / set_name / row["audio"], row["lang"], tmp)
            proc = subprocess.run(["/usr/bin/time", "-l", *argv], capture_output=True, text=True, check=False)
            if proc.returncode != 0:
                (out_dir / f"{row['id']}.log").write_text(proc.stdout + proc.stderr)
                print(f"{set_name}/{system}/{row['id']}: failed, see .log")
                continue
            wall = float(re.search(r"([\d.]+) real", proc.stderr)[1])
            footprint_mb = int(re.search(r"(\d+)\s+peak memory footprint", proc.stderr)[1]) // 2**20
            result = json.loads(tmp.read_text()) | {
                "wall_s": wall,
                "footprint_mb": footprint_mb,
                "duration": row["duration"],
            }
            result_path.write_text(json.dumps(result, ensure_ascii=False))
            print(f"{set_name}/{system}/{row['id']}: {row['duration'] / wall:.0f}x real time, {footprint_mb} MB")


def main():
    parser = argparse.ArgumentParser(description="Run systems over their sets. Finished files are skipped.")
    parser.add_argument("systems", nargs="*", choices=list(SYSTEMS), default=list(SYSTEMS))
    systems = parser.parse_args().systems
    if any(SYSTEMS[s][0] == "swift" for s in systems):
        build_swift()
    for system in systems:
        for set_name in SYSTEMS[system][1]:
            run(system, set_name)
