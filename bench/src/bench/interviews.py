"""Builds the private `de-interviews` set from hand-corrected references of interview excerpts in
data/interviews/: `references.json` (lines with speaker and text, and the model that drafted them),
`dictionary.json` (the terms an interviewer would enter per excerpt), `excerpts/<id>.wav` (16 kHz mono) and
`drafts/<id>.<model>.json` (the drafting models' outputs, whose word times guide the alignment)."""

import json
import re
import shutil
from difflib import SequenceMatcher
from itertools import pairwise

import numpy as np
import soundfile as sf
from mlx_qwen3_asr.forced_aligner import ForcedAligner, ForcedAlignTextProcessor

from bench.run import BENCH, SETS

DIR = BENCH / "data" / "interviews"
# The draft model alternated between excerpts, so the reference does not lean towards one model.
DRAFTERS = ["whisper-turbo", "parakeet-v3"]
SET = SETS / "de-interviews"
TAG = re.compile(r"\(([^)]*)\)|\[\?\]")  # (lacht), (seufzt) and [?] from the transcription rules
MIN_CHUNK, MAX_CHUNK = 60, 240  # seconds of audio per alignment call; the aligner handles up to 5 minutes


def load_words(path):
    return [w for w in json.loads(path.read_text())["words"] if w["text"].strip()]


def norm(text):
    return re.sub(r"[^\w]", "", text.lower())


def tokens(text):
    return ForcedAlignTextProcessor.tokenize_text(TAG.sub(" ", text), "German")


def quietest(audio, sr, start, end):
    frame = int(0.02 * sr)
    a, b = int(start * sr), int(end * sr)
    if b - a < 2 * frame:
        return (start + end) / 2
    energy = (audio[a:b][: (b - a) // frame * frame].reshape(-1, frame) ** 2).mean(1)
    return start + (np.argmin(energy) + 0.5) * frame / sr


def chunk_bounds(lines, draft, audio, sr):
    """Cuts between lines, at the quietest point of a pause whose edges come from real word times."""
    starts, ends = np.array([w["start"] for w in draft]), np.array([w["end"] for w in draft])
    # Lines that were split or inserted during correction have estimated times; only draft word times are reliable.
    exact_start = [np.abs(starts - line["start"]).min() < 0.006 for line in lines]
    exact_end = [np.abs(ends - line["end"]).min() < 0.006 for line in lines]
    cuts, times, latest = [0], [0.0], 0.0
    for i in range(len(lines) - 1):
        latest = max(latest, lines[i]["end"])
        pause = lines[i + 1]["start"] - latest
        length = latest - times[-1]
        good = exact_end[i] and exact_start[i + 1] and pause >= 0.3
        if (good and length >= MIN_CHUNK) or (pause > 0 and length >= MAX_CHUNK - 30):
            cuts.append(i + 1)
            times.append(quietest(audio, sr, latest, lines[i + 1]["start"]))
    return list(zip(cuts, cuts[1:] + [len(lines)])), list(pairwise(times + [len(audio) / sr]))


def turns_and_tags(lines, words):
    """The speaker turns and the tags of (speaker, text) lines, timed by the (start, end) of their tokens."""
    segments, events, k = [], [], 0
    for speaker, text in lines:
        n = len(tokens(text))
        timed = words[k : k + n]
        if timed:
            clean = re.sub(r"\s+", " ", TAG.sub(" ", text)).strip()
            segments.append({"speaker": speaker, "start": timed[0][0], "end": timed[-1][1], "text": clean})
        for m in TAG.finditer(text):
            if m[1] is None:
                continue
            j = len(tokens(text[: m.start()]))
            if j < n:
                time = timed[j][0]
            elif timed:
                time = timed[-1][1]
            else:
                # A tag in a line without words sits between the neighbouring lines.
                time = (words[max(k - 1, 0)][1] + words[min(k, len(words) - 1)][0]) / 2
            events.append({"speaker": speaker, "time": round(time, 3), "label": m[1]})
        k += n
    return segments, events


def build_set():
    """Aligns the corrected interview references to their audio and writes the de-interviews set."""
    aligner = ForcedAligner()
    SET.mkdir(parents=True, exist_ok=True)
    rows = []
    # Words the interviewer would enter before transcribing: names, places, products and jargon.
    dictionary = json.loads((DIR / "dictionary.json").read_text())
    for iv in json.loads((DIR / "references.json").read_text())["interviews"]:
        id, lines = iv["id"], iv["lines"]
        audio, sr = sf.read(DIR / "excerpts" / f"{id}.wav", dtype="float32")
        words = []
        for (i0, i1), (t0, t1) in zip(
            *chunk_bounds(lines, load_words(DIR / "drafts" / f"{id}.{iv['drafter']}.json"), audio, sr)
        ):
            text = " ".join(t for line in lines[i0:i1] for t in tokens(line["text"]))
            aligned = aligner.align(audio[int(t0 * sr) : int(t1 * sr)], text, "German")
            assert len(aligned) == len(text.split()), (id, i0)
            words += [(w.start_time + t0, w.end_time + t0) for w in aligned]
        segments, events = turns_and_tags([(line["speaker"], line["text"]) for line in lines], words)
        shutil.copyfile(DIR / "excerpts" / f"{id}.wav", SET / f"{id}.wav")
        segments = [s | {"start": round(s["start"], 3), "end": round(s["end"], 3)} for s in segments]
        rows.append(
            {
                "id": id,
                "audio": f"{id}.wav",
                "duration": round(len(audio) / sr, 3),
                "lang": "de",
                "text": " ".join(s["text"] for s in segments),
                "segments": segments,
                "gaps": [],
                "events": events,
                "vocabulary": dictionary[id],
            }
        )
        check_alignment(id, lines, words, [DIR / "drafts" / f"{id}.{m}.json" for m in DRAFTERS])
    (SET / "manifest.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print(f"wrote {SET / 'manifest.jsonl'}")


def check_alignment(id, lines, words, drafts):
    """Prints how far the aligned word starts are from both models' word starts for the same words."""
    ref = [t for line in lines for t in tokens(line["text"])]
    for path in drafts:
        hyp = load_words(path)
        matcher = SequenceMatcher(None, [norm(t) for t in ref], [norm(w["text"]) for w in hyp], autojunk=False)
        diffs = np.array(
            [
                abs(words[b.a + i][0] - hyp[b.b + i]["start"])
                for b in matcher.get_matching_blocks()
                for i in range(b.size)
            ]
        )
        print(
            f"{id} vs {path.stem.split('.')[1]}: {len(diffs)} matched words, start difference median "
            f"{np.median(diffs):.2f} s, 95th percentile {np.percentile(diffs, 95):.2f} s, over 1 s: {(diffs > 1).sum()}"
        )
