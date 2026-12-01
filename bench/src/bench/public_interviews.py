"""Builds sets from openly licensed German interviews and their transcripts, for `bench-data`:

- `de-zenodo-vr`: 16 visitor interviews and 2 developer interviews (one a Zoom call with three speakers) about two VR
  applications in memorial sites, by Christian Günther and Nadine Cremer, CC BY 4.0, Zenodo record 11081324. Whisper
  drafts corrected by hand in a simplified style (no fillers), with tags such as [lacht].
- `de-wismut`, `de-wismut-phone`: the 10 Wismut-Erbe oral-history interviews whose recording and transcript are
  CC BY-SA (Sächsische Akademie der Wissenschaften zu Leipzig), with tags such as (lacht); the phone version is the
  same through `data.phone`.
- `de-forschergeist`: three episodes of the Forschergeist podcast (Metaebene, CC BY-SA 4.0), a host and a researcher,
  with their WebVTT transcripts.
- `de-public-sample`: one excerpt of whole turns from each recording of the three, 3.3 hours, for the slow systems.
  Delete it after building one of the three again.

The transcripts have speakers and text but no word times. A Parakeet draft of each recording anchors the transcript
to the audio: the recording is cut in pauses between two words that the transcript and the draft share, and each
piece is aligned with Qwen3-ForcedAligner, as in `bench.interviews`. Each recording is cut to 1 s before the first and
after the last word of the transcript. Tags are kept as `events`."""

import html
import json
import re
import shutil
import subprocess
import urllib.parse
import urllib.request
from difflib import SequenceMatcher

import mlx.core as mx
import soundfile as sf
from mlx_qwen3_asr.forced_aligner import ForcedAligner

from bench.data import RAW, SETS, SR, missing, phone, write_item
from bench.interviews import MAX_CHUNK, MIN_CHUNK, norm, quietest, tokens, turns_and_tags
from bench.run import build_swift, command

ZENODO = "https://zenodo.org/api/records/11081324/files/{}/content"
# Visitor interviews with a recording and a transcript; K0L1 and xx2y have no recording, I8N5 no transcript and ZF9G's
# transcript no speakers.
ZENODO_VISITORS = ["1H7L", "3Y3Y", "4BGH", "6NL9", "A3F8", "B6H2", "C9R7", "D1K4", "E5Q6", "F2W9", "G7Y3", "H4T1"]
ZENODO_VISITORS += ["J5U2", "TP4M", "XD6E", "ZZ4A"]
# id: recording, transcript, speakers to rename.
ZENODO_FILES = {
    **{v: (f"{v}.mp3", f"{v}_finished.txt", {}) for v in ZENODO_VISITORS},
    "D1K4": ("D1K4.mp3", "D1K4_Finished.txt", {}),
    # The interviewer is "I", later "CG" and once "CH".
    "pratschke-hamos": (
        "Pratschke_Hamos_Interview.mp3",
        "KatjaPratschke_GustavHamos_Interview.txt",
        {"CG": "I", "CH": "I"},
    ),
    "griess": ("Interview_Griess.m4a", "Phillip Grieß Transcript.txt", {}),
}
WISMUT = "https://wismut.saw-leipzig.de/api/de/bestaende/zeitzeugen-interviews/"
WISMUT_ITEMS = [
    "interview-mit-baumann-regina-und-baumann-rommy/2020-12-16-rommy-und-regina-baumann-480p.mp4",
    "interview-mit-daenecke-rudolf/2021-01-21-daenecke-rudolf.mp4",
    "interview-mit-fischer-hans-georg/2020-09-09-hans-georg-fischer-480p.mp4",
    "interview-mit-gruendel-gisela/2020-09-10-gisela-gruendel-480p.mp4",
    "interview-mit-jutta-bergholz/2020-09-24-jutta-bergholz-480p.mp4",
    "interview-mit-karl-heinz-gruendel/2020-09-10-karlheinz-gruendel-480p.mp4",
    "interview-mit-meinel-hermann/2020-09-30-hermann-meinel-480p.mp4",
    "interview-mit-schneider-gerd/2020-09-16-schneider-gerd-1080p.mp4",
    "interview-mit-titzmann-oliver/2021-01-04-titzmann-oliver.mp4",
    "interview-mit-troeger-achim/2021-01-20-interview-mit-dr-achim-troeger-480p.mp4",
]
FORSCHERGEIST_VTT = "https://forschergeist.de/podcast/{}/?podlove_transcript=webvtt"
FORSCHERGEIST_AUDIO = "https://media.metaebene.me/media/forschergeist/episodes/{}.mp3"
# Two guests who are women and one who is a man; each episode has a few laughs tagged.
FORSCHERGEIST = ["fg085-coronavirus-structural-task-force", "fg086-klugscheissen-im-fernsehen", "fg097-hacker-school"]


def fetch(url, path):
    """Downloads url, a string or a request, to path once."""
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        part = path.with_name(path.name + ".part")
        with urllib.request.urlopen(url) as r, open(part, "wb") as f:
            shutil.copyfileobj(r, f, 1 << 20)
            assert r.headers["Content-Length"] in (None, str(f.tell())), f"{path.name}: download incomplete"
        part.rename(path)
    return path


def recording(url, path):
    """The recording at url as 16 kHz mono WAV at path, downloaded and decoded once."""
    if not path.exists():
        download = fetch(url, path.with_suffix(".download"))
        decoded = path.with_name(path.stem + ".part.wav")
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-i", download, "-vn", "-ac", "1", "-ar", str(SR), decoded], check=True
        )
        decoded.rename(path)
        download.unlink()
    return path


def draft(audio_path):
    """Parakeet's words for the recording, made once."""
    out = audio_path.with_suffix(".parakeet.json")
    if not out.exists():
        subprocess.run(command("parakeet-v3", audio_path, "de", out), check=True, capture_output=True)
    return [w for w in json.loads(out.read_text())["words"] if norm(w["text"])]


def pieces(toks, words, audio):
    """Token and time ranges of at most 5 minutes for the aligner, cut in pauses between two words in runs of at
    least three that the transcript and the draft share."""
    matcher = SequenceMatcher(None, [norm(t) for t in toks], [norm(w["text"]) for w in words], autojunk=False)
    blocks = [b for b in matcher.get_matching_blocks() if b.size >= 3]
    first, last = blocks[0], blocks[-1]
    # Tokens before the first and after the last shared run get half a second each.
    start = max(0.0, words[first.b]["start"] - 1 - 0.5 * first.a)
    end = min(len(audio) / SR, words[last.b + last.size - 1]["end"] + 1 + 0.5 * (len(toks) - last.a - last.size))
    cuts, times = [0], [start]
    for b in blocks:
        for k in range(b.size - 1):
            left, right = words[b.b + k], words[b.b + k + 1]
            length, pause = left["end"] - times[-1], right["start"] - left["end"]
            if (pause >= 0.3 and length >= MIN_CHUNK) or (pause > 0 and length >= MAX_CHUNK - 30):
                cuts.append(b.a + k + 1)
                times.append(quietest(audio, SR, left["end"], right["start"]))
    out = list(zip(zip(cuts, cuts[1:] + [len(toks)]), zip(times, times[1:] + [end])))
    for (i0, i1), (t0, t1) in out:
        assert t1 - t0 <= 300, f"{t1 - t0:.0f} s from {t0:.0f} s without a cut"
        if (i1 - i0) / (t1 - t0) < 0.8:
            print(f"  {t0:.0f}-{t1:.0f} s has {i1 - i0} words: is some of it not transcribed?")
    return out


def align(aligner, audio_path, lines):
    """The (start, end) of each token of the lines, aligned once."""
    toks = [t for _, text in lines for t in tokens(text)]
    cache = audio_path.with_suffix(".aligned.json")
    if cache.exists() and (cached := json.loads(cache.read_text()))["tokens"] == toks:
        return cached["times"]
    audio, _ = sf.read(audio_path, dtype="float32")
    times = []
    for (i0, i1), (t0, t1) in pieces(toks, draft(audio_path), audio):
        aligned = aligner.align(audio[int(t0 * SR) : int(t1 * SR)], " ".join(toks[i0:i1]), "German")
        assert len(aligned) == i1 - i0, (audio_path.name, i0)
        times += [(w.start_time + t0, w.end_time + t0) for w in aligned]
    cache.write_text(json.dumps({"tokens": toks, "times": times}, ensure_ascii=False))
    return times


def build(set_names, file_id, audio_path, lines, aligner, rng):
    words = align(aligner, audio_path, lines)
    segments, events = turns_and_tags(lines, words)
    audio, _ = sf.read(audio_path, dtype="float32")
    t0, t1 = max(0.0, words[0][0] - 1), min(len(audio) / SR, words[-1][1] + 1)
    segments = [s | {"start": s["start"] - t0, "end": s["end"] - t0} for s in segments]
    events = [e | {"time": round(e["time"] - t0, 3)} for e in events]
    audio = audio[int(t0 * SR) : int(t1 * SR)]
    for set_name in set_names:
        out = phone(audio, rng) if set_name.endswith("-phone") else audio
        write_item(set_name, file_id, out, "de", segments, [], events=events)


def start():
    build_swift()
    # MLX keeps freed GPU buffers for reuse without limit, which swaps on a 16 GB Mac.
    mx.set_cache_limit(2**30)
    return ForcedAligner()


def zenodo_lines(text, speakers):
    """(speaker, text) per turn of `I: 00:00:00,000 --> 00:00:02,000` blocks, with [tags] as (tags). A speaker's
    words inside another's turn, such as `[I: Alle drei]` or `[Einwurf GH: …]`, are a turn of their own."""
    # Typed by hand: `00:0:53,000`, `00:09:16 --> 00:09:18,00`, `1H7L. 00:08:40.000`, `B6H2 00:09:48,000`.
    times = r"\d+:\d+:\d+(?:[.,]\d+)? ?--> ?\d+:\d+:\d+(?:[.,]\d+)?[^\n]*$"
    stamp = r"[:.]? ?" + times
    # A block without a speaker continues the turn before it.
    text = re.sub(r"^" + times, "", text, flags=re.MULTILINE)
    turns = re.findall(r"^(\S+?)" + stamp + r"\n(.*?)(?=^\S+?" + stamp + r"|\Z)", text, re.MULTILINE | re.DOTALL)
    inner = re.compile(r"\[(?:Einwurf )?(" + "|".join({re.escape(s) for s, _ in turns}) + r"): ?([^\]]*)\]")
    lines = []
    for speaker, turn in turns:
        parts = inner.split(turn)  # text, speaker, words, text, speaker, words, text, …
        lines.append((speaker, parts[0]))
        for i in range(1, len(parts), 3):
            lines += [(parts[i], parts[i + 1]), (speaker, parts[i + 2])]
    return [(speakers.get(s, s), re.sub(r"\[([^\]]*)\]", r"(\1)", t)) for s, t in lines if t.strip()]


def wismut_lines(data):
    """(speaker, text) per paragraph of the transcript's HTML; a paragraph without a speaker continues the last.
    Square brackets hold the editors' additions, such as [1989] after "89", which nobody says."""
    lines, speaker = [], None
    for p in re.findall(r"<p>(.*?)</p>", data, re.DOTALL):
        if m := re.match(r'\s*<a class="speaker"[^>]*>(.*?)</a>:', p, re.DOTALL):
            speaker, p = m[1].strip(), p[m.end() :]
        text = re.sub(r"#\d\d:\d\d:\d+(?:-\d)?#?|\[[^\]]*\]", " ", html.unescape(re.sub(r"<[^>]+>", " ", p)))
        if text.strip():
            assert speaker, text[:50]
            lines.append((speaker, text))
    return lines


def forschergeist_lines(vtt):
    """(speaker, text) per turn: consecutive cues of one speaker, with /tags/ as (tags)."""
    cues = re.findall(r"^<v ([^>]+)>(.*)$", vtt, re.MULTILINE)
    assert len(cues) == vtt.count("-->")
    lines = []
    for speaker, text in cues:
        text = re.sub(r"(?<!\w)/(\w[\w ]*)/(?!\w)", r"(\1)", text)
        if lines and lines[-1][0] == speaker:
            lines[-1] = (speaker, lines[-1][1] + " " + text)
        else:
            lines.append((speaker, text))
    return lines


def zenodo_vr(rng):
    if not missing("de-zenodo-vr"):
        return
    aligner, raw = start(), RAW / "zenodo-vr"
    for file_id, (audio, transcript, speakers) in ZENODO_FILES.items():
        audio_path = recording(ZENODO.format(urllib.parse.quote(audio)), raw / f"{file_id}.wav")
        text = fetch(ZENODO.format(urllib.parse.quote(transcript)), raw / f"{file_id}.txt").read_text("utf-8-sig")
        build(["de-zenodo-vr"], file_id, audio_path, zenodo_lines(text, speakers), aligner, rng)


def wismut(rng):
    if not missing("de-wismut", "de-wismut-phone"):
        return
    aligner, raw = start(), RAW / "wismut"
    for path in WISMUT_ITEMS:
        file_id = path.split("/")[0].removeprefix("interview-mit-")
        request = urllib.request.Request(WISMUT + path, headers={"Accept": "application/json"})
        item = json.loads(fetch(request, raw / f"{file_id}.json").read_text())
        assert item["license_short_title"]["title"] == "CC BY-SA", file_id
        audio_path = recording(item["video_file"]["download"], raw / f"{file_id}.wav")
        lines = wismut_lines(item["transcript"]["data"])
        build(["de-wismut", "de-wismut-phone"], file_id, audio_path, lines, aligner, rng)


def forschergeist(rng):
    if not missing("de-forschergeist"):
        return
    aligner, raw = start(), RAW / "forschergeist"
    for slug in FORSCHERGEIST:
        file_id = slug.split("-")[0]
        audio_path = recording(FORSCHERGEIST_AUDIO.format(slug), raw / f"{file_id}.wav")
        vtt = fetch(FORSCHERGEIST_VTT.format(slug), raw / f"{file_id}.vtt").read_text()
        build(["de-forschergeist"], file_id, audio_path, forschergeist_lines(vtt), aligner, rng)


def public_sample(rng):
    """Wismut 9 min from 40 % into each recording, Zenodo 3.5 min from 30 %, Forschergeist 10 min from 40 %. The
    excerpts are cut between turns, in the middle of the pause when there is one."""
    if not missing("de-public-sample"):
        return
    for set_name, (where, seconds) in {
        "de-wismut": (0.4, 540),
        "de-zenodo-vr": (0.3, 210),
        "de-forschergeist": (0.4, 600),
    }.items():
        for row in map(json.loads, (SETS / set_name / "manifest.jsonl").read_text().splitlines()):
            segs = row["segments"]
            a = next(i for i, s in enumerate(segs) if s["start"] >= where * row["duration"])
            b = a
            while b + 1 < len(segs) and segs[b]["end"] - segs[a]["start"] < seconds:
                b += 1
            before = segs[a - 1]["end"] if a > 0 else 0.0
            after = segs[b + 1]["start"] if b + 1 < len(segs) else row["duration"]
            t0 = segs[a]["start"] - min(0.3, max(0.0, (segs[a]["start"] - before) / 2))
            t1 = segs[b]["end"] + min(0.3, max(0.0, (after - segs[b]["end"]) / 2))
            audio, _ = sf.read(SETS / set_name / row["audio"], dtype="float32")
            segments = [s | {"start": s["start"] - t0, "end": s["end"] - t0} for s in segs[a : b + 1]]
            file_id = f"{set_name.removeprefix('de-')}--{row['id']}"
            write_item("de-public-sample", file_id, audio[int(t0 * SR) : int(t1 * SR)], "de", segments, [], offset=t0)
