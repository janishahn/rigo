# Model benchmarks

Compares on-device speech recognition (ASR) and speaker diarization models on Apple Silicon.
The sets are built from public corpora, except `de-interviews`, which is built from private recordings.
Data and results are not committed.

## Requirements

- An Apple Silicon Mac with macOS 26 or later
- Xcode 26 or later, selected with `sudo xcode-select -s /Applications/Xcode.app`
- [uv](https://docs.astral.sh/uv/), `ffmpeg` and `git`

## Run

```bash
uv sync
../vendor/fluidaudio.sh     # clone FluidAudio at the pinned commit and apply fluidaudio.patch
uv run bench-data           # download the corpora and build data/sets
uv run bench-run            # run all systems; add names to run only some, --sets to limit the sets
uv run bench-score          # print the tables and write results/summary.md
uv run bench-thresholds     # the dictionary judge's results at other margin thresholds; --absent for the control,
                            # --system app+judge for the app's judge
uv run bench-second-opinion # the app's marks on uncertain words with and without Apple's recognizer (app+second)
```

### Interview references

`de-interviews` is built from private recordings, so it exists only where they are. `uv run bench-interview-set`
builds it from `data/interviews/` (see `src/bench/interviews.py` for the files). It aligns the hand-corrected text
to the excerpt audio with Qwen3-ForcedAligner, in chunks cut at pauses. Tags such as `(lacht)` are removed from the
text and kept as `events` with a time. It prints how far the aligned word times are from the drafting models' word
times as a check.

`bench-run` skips files that already have a result, so you can stop it and run it again.
Each result records `swap_mb`, the memory swapped out during the run; time and memory numbers with swapping are unreliable.
To run a changed system again, delete its folders in `results/`.
A full run is 8 hours of audio for each ASR system, 2.7 hours for each `+vad` system and 9.6 hours
for each diarization system. `bench-data` downloads about 7 GB.

## Systems

| Name | Model | Runtime |
|---|---|---|
| `parakeet-v3` | NVIDIA Parakeet TDT 0.6B v3. The Parakeet systems transcribe 6 windows at a time instead of FluidAudio's 4: the same text, faster on the M3 | FluidAudio (Core ML) |
| `parakeet-v3+judge` | Parakeet v3, then Parakeet as the judge of dictionary terms: words that look or sound like a term are scored against the encoder output of the same transcription, with and without the term. A term replaces them when its log-likelihood is higher (margin > 0); margins down to −5 are listed as `suggestions` for review. The joint's output layer runs on the Neural Engine in fp16, and decisions near a threshold are computed again in fp32 on the CPU. `bench-run` exports that layer to `data/models/` with coremltools on first use | FluidAudio (Core ML), then Swift (Accelerate, Core ML) |
| `parakeet-v3+judge-absent` | The same with a dictionary of terms that are not in the file: the other interviews' terms, or the other term set's terms. Every change is a false replacement | FluidAudio (Core ML), then Swift |
| `apple` | Apple `SpeechTranscriber` | Speech framework |
| `whisper-turbo` | Whisper large-v3-turbo | mlx-whisper |
| `qwen3-asr-1.7b` | Qwen3-ASR 1.7B with Qwen3-ForcedAligner | mlx-qwen3-asr |
| `whisper-turbo-german` | Whisper large-v3-turbo fine-tuned on German (primeline) | mlx-whisper |
| `canary-1b-v2` | NVIDIA Canary 1B v2, source language forced; word times from Qwen3-ForcedAligner on 30 s pieces | mlx-audio |
| `cohere-transcribe` | Cohere Transcribe 03-2026 (2B); word times as for Canary. Gated: accept the terms on Hugging Face | mlx-audio |
| `nemotron3-fast128` | NVIDIA Nemotron 3 diarization (Sortformer), `fast128` preset | FluidAudio (Core ML, Neural Engine) |
| `nemotron3-offline` | The same model, `offline` preset: 27 s chunks and fewer speaker-cache updates | FluidAudio (Core ML, GPU) |
| `community1` | pyannote community-1 | FluidAudio (Core ML) |
| `app` | The app's pipeline end to end (`app/TranscribeKit`, its `transcribe` command): Parakeet v3 and Nemotron 3 offline at the same time, each word with the speaker whose turn overlaps it most. It should match `parakeet-v3` and `nemotron3-offline` | FluidAudio (Core ML) |
| `app+judge`, `app+judge-absent` | The app's pipeline with the dictionary of `parakeet-v3+judge` and `parakeet-v3+judge-absent`, `transcribe --terms`. Its judge is the same, with the joint's output layer in fp32 on the CPU for every decision; the words have its matches above margin 0 applied, and its matches are the candidates, which it keeps only above −5. It should match `parakeet-v3+judge` | FluidAudio (Core ML), then Swift (Accelerate) |
| `app+second` | The app's pipeline with Apple's recognizer as a second opinion on the words, `transcribe --second-opinion`: where Apple heard the recording differently, stored as `alternatives`. Its words should match `app`; `bench-second-opinion` scores the marks the app shows | FluidAudio (Core ML), then Speech framework |
| `<asr>+vad` | The ASR system on speech only: Silero VAD removes pauses of 2 s or more, and the words get their original times back | FluidAudio (Core ML) for the VAD |

To add a system, add it to `SYSTEMS` in `src/bench/run.py` with the sets it runs on, and then either add a
function to `WORKERS` in `src/bench/workers.py`, or add a case to `swift/Sources/main.swift` and the name to
`SWIFT_SYSTEMS`. A system writes `words` (text, start, end), `segments` (speaker, start, end) or both.
FluidAudio is a local clone in `vendor/`, shared with the app, pinned to a commit that fixes Nemotron 3 on macOS 27
([FluidAudio#952](https://github.com/FluidInference/FluidAudio/pull/952)), with `vendor/fluidaudio.patch`,
which gives the judge the encoder output, lets Nemotron 3 stop when its task is cancelled, and gives each parallel
window its own decoder and joint model: Core ML's synchronous prediction is not thread-safe, and FluidAudio shares
one instance between its windows.
Move the pin to a release when that fix is released, and update the patch.

## Sets

| Set | Source | Tests |
|---|---|---|
| `de-read`, `en-read` | FLEURS test sentences, read one after another, with a 10–25 s silence every few minutes | ASR accuracy, words invented in silence |
| `de-read-phone` | `de-read` through a simulated phone on a table: room reverb, 120–7000 Hz band, level drift, noise at 20 dB SNR, AAC 48 kbps | ASR in a realistic recording |
| `de-long-phone` | 103 min of repeated FLEURS German recordings, phone-simulated | Long files: drift, memory, speed |
| `de-events-phone` | `de-read` sentences with a cough, laugh, knock, siren or similar sound ([ESC-50](https://github.com/karolpiczak/ESC-50)) in every fourth pause, phone-simulated | Words invented during sounds that are not speech |
| `de-conv`, `de-conv-phone` | Simulated German conversations from VoxPopuli speakers, with 2, 4 and 6 speakers; about 15% of turns overlap | Diarization, ASR with several speakers |
| `de-long-conv-phone` | One 85-minute simulated German conversation with 6 VoxPopuli speakers; one speaker is absent for 51 minutes in the middle, phone-simulated | Diarization and ASR on long meetings |
| `de-terms` | VoxPopuli German utterances that contain English terms such as "Brexit", "Big Data" or "Due Diligence" | English terms in real German speech |
| `de-terms-tts-phone` | The sentences in `terms-sentences.json`, full of English business and tech terms, spoken twice by Qwen3-TTS with 6 cloned VoxPopuli voices, phone-simulated | English terms and product names in German speech (synthetic) |
| `voxconverse` | 10 VoxConverse test recordings with 5–14 speakers, mostly English | Diarization with many speakers |
| `de-interviews` | 4 excerpts of about 12 min from German podcast interviews with 2 speakers and real crosstalk; references corrected by hand; private, built from local files only | ASR, diarization and who said what in real German interviews |
| `ami-sdm`, `ami-mhm` | 4 AMI test meetings, far-field microphone and headset mix, forced-alignment labels from [diar-forced-alignment](https://github.com/nttcslab-sp/diar-forced-alignment) | Diarization in real meetings; `ami-mhm` is comparable to published numbers |

## Metrics

- WER after normalization: lowercase, no punctuation, ß→ss, fillers removed.
  "er" and "um" count as fillers only in English sets; in German they are words.
  Numbers are not normalized, so "20" and "zwanzig" do not match.
- Words in silence: words whose midpoint is inside an inserted silence, not counting 1 s at each edge.
- Extra English words: common English function words in the transcript minus those in the reference, per
  1000 reference words. A rough sign of a model switching into English in German speech.
- DER without a collar and with a ±0.25 s collar, and the error in the number of speakers.
- cpWER ("who said what"): each word gets the speaker whose turn overlaps it most, then the WER is
  calculated per speaker with the best speaker mapping. `reference` uses the true speaker turns, and `own` the
  speakers a system gave its words itself.
- Dictionary terms: how many occurrences of each dictionary term in the reference are also in the
  transcript, and how many extra occurrences the transcript has. Terms count as whole words after
  normalization. The dictionary is `dictionary.json` for `de-interviews` and the annotated terms for
  the `de-terms` sets.
- Speed as a multiple of real time, and the peak memory footprint of the process.
  Apple's speech service runs in a separate process, so its memory is not counted.

## Limits

- Speed and memory come from a MacBook Air M3 with 16 GB. It has no fan, so files late in a long `bench-run`
  are slower from heat; compare systems by runs close in time.
- The simulated conversations do not have real turn-taking, backchannels or laughter.
- Some VoxPopuli clips start or stop in the middle of a word, which increases the WER of all systems.
- Synthetic speech is clearer than real speech. Use `de-terms-tts-phone` to compare systems, not for
  absolute accuracy.
- The judge's thresholds were chosen on these sets with an earlier MLX prototype that ran the encoder again in
  fp32; the interviews have only 32 missed term occurrences. The judge scores with the transcription's own encoder
  output (6-bit weights, fp16, 15 s windows). Near the thresholds its margins are about 1 lower than the
  prototype's, with a spread of about 4, so it replaces fewer terms at margin > 0. Check the thresholds with
  `bench-thresholds` on more data before trusting them.
