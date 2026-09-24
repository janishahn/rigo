# Model benchmarks

Compares on-device speech recognition (ASR) and speaker diarization models on Apple Silicon.
The sets are built from public corpora. Data and results are not committed.

## Requirements

- An Apple Silicon Mac with macOS 26 or later
- Xcode 26 or later, selected with `sudo xcode-select -s /Applications/Xcode.app`
  (the Command Line Tools cannot build the Foundation Models code)
- [uv](https://docs.astral.sh/uv/), `ffmpeg` and `git`
- Apple Intelligence turned on, for the Foundation Models judge

## Run

```bash
uv sync
uv run bench-data           # download the corpora and build data/sets
uv run bench-run            # run all systems; add names to run only some
uv run bench-score          # print the tables and write results/summary.md
uv run bench-judge          # run the dictionary-judge cases on small LLMs
```

`bench-run` skips files that already have a result, so you can stop it and run it again.
To run a changed system again, delete its folders in `results/`.
A full run is 5.4 hours of audio for each ASR system and 8.2 hours for each diarization system.

## Systems

| Name | Model | Runtime |
|---|---|---|
| `parakeet-v3` | NVIDIA Parakeet TDT 0.6B v3 | FluidAudio (Core ML) |
| `apple` | Apple `SpeechTranscriber` | Speech framework |
| `whisper-turbo` | Whisper large-v3-turbo | mlx-whisper |
| `qwen3-asr-1.7b` | Qwen3-ASR 1.7B with Qwen3-ForcedAligner | mlx-qwen3-asr |
| `nemotron3` | NVIDIA Nemotron 3 diarization (Sortformer), `fast128` preset | FluidAudio (Core ML) |
| `community1` | pyannote community-1 | FluidAudio (Core ML) |

The Swift systems are in `swift/Sources/main.swift` and the Python systems are in `src/bench/workers.py`.
To add a system, add a function there and an entry in `SYSTEMS` in `src/bench/run.py`.
FluidAudio is pinned to a commit that fixes Nemotron 3 on macOS 27
([FluidAudio#952](https://github.com/FluidInference/FluidAudio/pull/952)).
Move the pin to a release when that fix is released.

## Sets

| Set | Source | Tests |
|---|---|---|
| `de-read`, `en-read` | FLEURS test sentences, read one after another, with a 10–25 s silence every few minutes | ASR accuracy, words invented in silence |
| `de-read-phone` | `de-read` through a simulated phone on a table: room reverb, 120–7000 Hz band, level drift, noise at 20 dB SNR, AAC 48 kbps | ASR in a realistic recording |
| `de-long-phone` | 103 min of repeated FLEURS German recordings, phone-simulated | Long files: drift, memory, speed |
| `de-conv`, `de-conv-phone` | Simulated German conversations from VoxPopuli speakers, with 2, 4 and 6 speakers; about 15% of turns overlap | Diarization, ASR with several speakers |
| `voxconverse` | 10 VoxConverse test recordings with 5–14 speakers, mostly English | Diarization with many speakers |
| `ami-sdm`, `ami-mhm` | 4 AMI test meetings, far-field microphone and headset mix, forced-alignment labels from [diar-forced-alignment](https://github.com/nttcslab-sp/diar-forced-alignment) | Diarization in real meetings; `ami-mhm` is comparable to published numbers |

## Metrics

- WER after normalization: lowercase, no punctuation, ß→ss, fillers removed.
  Numbers are not normalized, so "20" and "zwanzig" do not match.
- Words in silence: words whose midpoint is inside an inserted silence, not counting 1 s at each edge.
- DER without a collar and with a ±0.25 s collar, and the error in the number of speakers.
- Speed as a multiple of real time, and the peak memory footprint of the process.
  Apple's speech service runs in a separate process, so its memory is not counted.
- The judge cases in `judge-cases.json` test if a model picks the correct dictionary replacement,
  or keeps the original words.

## Limits

- The simulated conversations do not have real turn-taking, backchannels or laughter.
- Some VoxPopuli clips start or stop in the middle of a word, which increases the WER of all systems.
