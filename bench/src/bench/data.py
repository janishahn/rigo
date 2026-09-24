import csv
import io
import json
import subprocess
import tarfile
import tempfile
import urllib.request
from collections import defaultdict
from pathlib import Path

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf
from huggingface_hub import hf_hub_download
from remotezip import RemoteZip
from scipy.signal import butter, lfilter, oaconvolve, sosfilt

SR = 16000
DATA = Path(__file__).resolve().parents[2] / "data"
RAW = DATA / "raw"
SETS = DATA / "sets"

VOXCONVERSE_ZIP = "https://www.robots.ox.ac.uk/~vgg/data/voxconverse/data/voxconverse_test_wav.zip"
VOXCONVERSE_LABELS = "https://github.com/joonson/voxconverse.git"
AMI_AUDIO = "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/{m}/audio/{m}.{channel}.wav"
AMI_RTTM = "https://raw.githubusercontent.com/nttcslab-sp/diar-forced-alignment/master/AMI/test/{m}.rttm"
AMI_MEETINGS = ["ES2004a", "IS1009a", "TS3003a", "EN2002a"]


def set_level(x, db):
    rms = np.sqrt(np.mean(x**2)) + 1e-9
    return (x * 10 ** ((db - 20 * np.log10(rms)) / 20)).astype(np.float32)


def frame_energy(x):
    return (x[: len(x) // 320 * 320].reshape(-1, 320) ** 2).mean(1)


def trim(x):
    db = 10 * np.log10(frame_energy(x) + 1e-12)
    active = np.flatnonzero(db > db.max() - 35)
    return x[max(active[0] - 3, 0) * 320 : (active[-1] + 4) * 320]


def pink(n, rng):
    b = [0.049922035, -0.095993537, 0.050612699, -0.004408786]
    a = [1, -2.494956002, 2.017265875, -0.522189400]
    y = lfilter(b, a, rng.standard_normal(n).astype(np.float32))
    return (y / np.std(y)).astype(np.float32)


def mix(placements, total_s, rng):
    out = pink(int(total_s * SR) + 1, rng) * np.float32(10 ** (-70 / 20))
    for start, x in placements:
        i = int(start * SR)
        out[i : i + len(x)] += x
    return out


def phone(x, rng):
    n = int(rng.uniform(0.3, 0.6) * SR)
    tail = rng.standard_normal(n).astype(np.float32) * np.exp(-6.9 * np.arange(n) / n)
    tail[: int(0.005 * SR)] = 0
    tail *= 10 ** (-rng.uniform(0, 8) / 20) / np.sqrt((tail**2).sum())
    tail[0] = 1.0
    y = oaconvolve(x, tail.astype(np.float32))[: len(x)].astype(np.float32)
    y = sosfilt(butter(2, [120, 7000], "bandpass", fs=SR, output="sos"), y).astype(np.float32)
    t = np.arange(len(y), dtype=np.float32) / SR
    y *= 10 ** (4 * np.sin(2 * np.pi * t / rng.uniform(20, 60) + rng.uniform(0, 6.3)) / 20)
    energy = frame_energy(y)
    speech_rms = np.sqrt(energy[energy > energy.max() * 1e-4].mean())
    y = set_level(y + pink(len(y), rng) * speech_rms * np.float32(10 ** (-20 / 20)), -26)
    with tempfile.TemporaryDirectory() as d:
        src, enc, dst = Path(d) / "in.wav", Path(d) / "enc.m4a", Path(d) / "out.wav"
        sf.write(src, np.clip(y, -1, 1), SR, subtype="FLOAT")
        ffmpeg = ["ffmpeg", "-v", "error", "-y", "-i"]
        subprocess.run([*ffmpeg, src, "-c:a", "aac", "-b:a", "48k", enc], check=True)
        subprocess.run([*ffmpeg, enc, "-ar", str(SR), "-ac", "1", dst], check=True)
        z, _ = sf.read(dst, dtype="float32")
    return z[: len(x)]


def read_timeline(utts, rng):
    t, placements, segments, gaps = 0.5, [], [], []
    next_gap = rng.uniform(120, 240)
    for x, text in utts:
        if t > next_gap:
            g = rng.uniform(10, 25)
            gaps.append([round(t, 3), round(t + g, 3)])
            t += g
            next_gap = t + rng.uniform(180, 300)
        placements.append((t, x))
        segments.append({"speaker": None, "start": t, "end": t + len(x) / SR, "text": text})
        t += len(x) / SR + rng.uniform(0.3, 1.5)
    return placements, segments, gaps, t + 0.5


def conversation_timeline(speakers, rng):
    queues = {s: list(u) for s, u in speakers.items()}
    total = sum(len(x) for u in speakers.values() for x, _ in u) / SR
    t, current, placements, segments, gaps = 0.5, None, [], [], []
    while sum(1 for q in queues.values() if q) >= 2:
        choices = [s for s, q in queues.items() if q and s != current]
        weights = np.array([len(queues[s]) for s in choices], float)
        current = choices[rng.choice(len(choices), p=weights / weights.sum())]
        if segments and t - segments[-1]["end"] < 2 and rng.random() < 0.15:
            prev = segments[-1]
            t = max(prev["start"] + 0.5, prev["end"] - rng.uniform(0.3, 1.2))
        for _ in range(rng.integers(1, 4)):
            if not queues[current]:
                break
            x, text = queues[current].pop(0)
            placements.append((t, x))
            segments.append({"speaker": current, "start": t, "end": t + len(x) / SR, "text": text})
            t += len(x) / SR + rng.uniform(0.2, 0.6)
        t += rng.uniform(0.0, 0.6)
        if not gaps and t > total / 2:
            g = rng.uniform(12, 20)
            gaps.append([round(t, 3), round(t + g, 3)])
            t += g
    return placements, segments, gaps, t + 0.5


def write_item(set_name, file_id, audio, lang, segments, gaps):
    out = SETS / set_name
    out.mkdir(parents=True, exist_ok=True)
    sf.write(out / f"{file_id}.wav", np.clip(audio, -1, 1), SR, subtype="PCM_16")
    segments = sorted(segments, key=lambda s: s["start"])
    row = {
        "id": file_id,
        "audio": f"{file_id}.wav",
        "duration": round(len(audio) / SR, 3),
        "lang": lang,
        "text": " ".join(s["text"] for s in segments if s["text"]),
        "segments": [{**s, "start": round(s["start"], 3), "end": round(s["end"], 3)} for s in segments],
        "gaps": gaps,
    }
    with open(out / "manifest.jsonl", "a") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")
    print(f"{set_name}/{file_id}: {len(audio) / SR / 60:.1f} min")


def missing(*set_names):
    if all((SETS / n / "manifest.jsonl").exists() for n in set_names):
        return False
    for n in set_names:
        (SETS / n / "manifest.jsonl").unlink(missing_ok=True)
    return True


def chunks(utts, seconds):
    out, current, duration = [], [], 0.0
    for u in utts:
        current.append(u)
        duration += len(u[0]) / SR
        if duration >= seconds:
            out.append(current)
            current, duration = [], 0.0
    return out


def hf_file(repo, path):
    return hf_hub_download(repo, path, repo_type="dataset", local_dir=RAW / repo)


def fleurs_read(rng):
    if not missing("de-read", "de-read-phone", "de-long-phone", "en-read"):
        return
    for lang, code, files in [("de", "de_de", 2), ("en", "en_us", 1)]:
        with open(hf_file("google/fleurs", f"data/{code}/test.tsv")) as f:
            rows = list(csv.reader(f, delimiter="\t", quoting=csv.QUOTE_NONE))
        with tarfile.open(hf_file("google/fleurs", f"data/{code}/audio/test.tar.gz")) as tar:
            audio = {
                Path(m.name).name: sf.read(io.BytesIO(tar.extractfile(m).read()), dtype="float32")[0]
                for m in tar
                if m.isfile()
            }
        rng.shuffle(rows)
        seen, unique, repeats = set(), [], []
        for r in rows:
            clip = set_level(trim(audio[r[1]]), -26 + rng.uniform(-3, 3))
            (repeats if r[0] in seen else unique).append((clip, r[2]))
            seen.add(r[0])
        for i, utts in enumerate(chunks(unique, 25 * 60)[:files]):
            placements, segments, gaps, total = read_timeline(utts, rng)
            clean = mix(placements, total, rng)
            write_item(f"{lang}-read", f"{lang}-read-{i}", clean, lang, segments, gaps)
            if lang == "de":
                write_item("de-read-phone", f"de-read-{i}", phone(clean, rng), lang, segments, gaps)
        if lang == "de":
            placements, segments, gaps, total = read_timeline(chunks(repeats, 90 * 60)[0], rng)
            long = phone(mix(placements, total, rng), rng)
            write_item("de-long-phone", "de-long-0", long, lang, segments, gaps)


def voxpopuli_conversations(rng):
    if not missing("de-conv", "de-conv-phone"):
        return
    path = hf_file("facebook/voxpopuli", "de/test-00000-of-00001.parquet")
    by_speaker = defaultdict(list)
    for r in pq.read_table(path, columns=["audio", "raw_text", "speaker_id"]).to_pylist():
        if r["speaker_id"] != "None":
            by_speaker[r["speaker_id"]].append(r)
    ranked = sorted(by_speaker, key=lambda s: -len(by_speaker[s]))
    for pool in [ranked[0:2], ranked[2:6], ranked[6:12]]:
        speakers = {}
        for j, spk in enumerate(pool):
            gain = -26 + rng.uniform(-4, 4)
            speakers[f"spk{j}"] = [
                (set_level(trim(sf.read(io.BytesIO(r["audio"]["bytes"]))[0]), gain), r["raw_text"])
                for r in by_speaker[spk]
            ]
        placements, segments, gaps, total = conversation_timeline(speakers, rng)
        clean = mix(placements, total, rng)
        file_id = f"de-conv-{len(pool)}spk"
        write_item("de-conv", file_id, clean, "de", segments, gaps)
        write_item("de-conv-phone", file_id, phone(clean, rng), "de", segments, gaps)


def read_rttm(text):
    return [
        {"speaker": p[7], "start": float(p[3]), "end": float(p[3]) + float(p[4]), "text": ""}
        for p in map(str.split, text.splitlines())
    ]


def voxconverse(rng):
    if not missing("voxconverse"):
        return
    labels = RAW / "voxconverse-labels"
    if not labels.exists():
        subprocess.run(["git", "clone", "--depth", "1", VOXCONVERSE_LABELS, labels], check=True)
    files = []
    for p in sorted((labels / "test").glob("*.rttm")):
        segs = read_rttm(p.read_text())
        files.append((p.stem, len({s["speaker"] for s in segs}), max(s["end"] for s in segs), segs))
    picks = [f for f in files if 5 <= f[1] <= 8 and 240 <= f[2] <= 1500][:8]
    picks += [f for f in files if 9 <= f[1] <= 14 and 240 <= f[2] <= 1500][:2]
    with RemoteZip(VOXCONVERSE_ZIP) as z:
        for file_id, _, _, segs in picks:
            x, _ = sf.read(io.BytesIO(z.read(f"voxconverse_test_wav/{file_id}.wav")), dtype="float32")
            write_item("voxconverse", file_id, x, "en", segs, [])


def ami(rng):
    for set_name, channel in [("ami-sdm", "Array1-01"), ("ami-mhm", "Mix-Headset")]:
        if not missing(set_name):
            continue
        for m in AMI_MEETINGS:
            with urllib.request.urlopen(AMI_AUDIO.format(m=m, channel=channel)) as r:
                x, _ = sf.read(io.BytesIO(r.read()), dtype="float32")
            with urllib.request.urlopen(AMI_RTTM.format(m=m)) as r:
                segs = read_rttm(r.read().decode())
            write_item(set_name, m, x, "en", segs, [])


def main():
    for build in [fleurs_read, voxpopuli_conversations, voxconverse, ami]:
        build(np.random.default_rng(1234))
