# Model benchmarks

Compares on-device speech recognition (ASR) and speaker diarization models on Apple Silicon.
The sets are built from public corpora, except `de-interviews`, which is built from private recordings.
Data and results are not committed.

## Requirements

- An Apple Silicon Mac with macOS 26.2 or later
- Xcode 26.4 or later, as mlx-swift needs Swift 6.3, with its Metal Toolchain for MLX
  (`xcodebuild -downloadComponent MetalToolchain`), selected with `sudo xcode-select -s /Applications/Xcode.app`
- [uv](https://docs.astral.sh/uv/), `ffmpeg` and `git`

## Run

```bash
uv sync
../vendor/fluidaudio.sh     # clone FluidAudio at release 0.17.2 and apply fluidaudio.patch
uv run bench-data           # download the corpora and build data/sets
uv run bench-run            # run all systems; add names to run only some, --sets to limit the sets
uv run bench-score          # print the tables and write results/summary.md
uv run bench-thresholds     # the app's dictionary judge's results at other margin thresholds; --absent for the
                            # control, --system app+names for the names it suggests
uv run bench-second-opinion # the app's marks on uncertain words with and without Apple's recognizer (app+second),
                            # and what applying Apple's proposals by the judge's margin would do; --system app+cohere
                            # for the app with Cohere on
uv run bench-laughter       # laughter tags found and false laughs per hour, for the app and at other thresholds
uv run bench-compare de-public-sample  # systems on the same files: content WER and errors by kind, errors only
                            # one makes, errors all make, stretches where a system leaves German;
                            # --show N --kind KIND for examples of a kind
```

### Public interview references

`de-zenodo-vr`, `de-wismut` and `de-forschergeist` are real German interviews whose recordings and transcripts are
openly licensed (see Sets). Their transcripts have speakers and text but no word times. `bench-data` drafts each
recording with Parakeet, cuts it in pauses between words that the transcript and the draft share, and aligns each
piece with Qwen3-ForcedAligner (`src/bench/public_interviews.py`). Tags such as `(lacht)`, `[lacht]` or `/lacht/` are
removed from the text and kept as `events` with a time.

### Interview references

`de-interviews` is built from private recordings, so it exists only where they are. `uv run bench-interview-set`
builds it from `data/interviews/` (see `src/bench/interviews.py` for the files). It aligns the hand-corrected text
to the excerpt audio with Qwen3-ForcedAligner, in chunks cut at pauses. Tags such as `(lacht)` are removed from the
text and kept as `events` with a time. It prints how far the aligned word times are from the drafting models' word
times as a check.

`bench-run` skips files that already have a result, so you can stop it and run it again. Each result records
`swap_mb`, the memory swapped out during the run; time and memory numbers with swapping are unreliable. To run a
changed system again, delete its folders in `results/`.

Without the private `de-interviews`, a full run is 8 hours of audio for each ASR system, 2.7 hours for each `+vad`
system and 9.6 hours for each diarization system (`SYSTEMS` in `src/bench/run.py`). `parakeet-v3`, `parakeet-ultra`
and `apple` also run on the 36 hours of public interviews and on their 3.3-hour sample, `whisper-turbo` and
`cohere-transcribe` on the sample only. `app`, `app+names`, `app+second` and `app+cohere` run on the conversations
(`de-conv-phone`, `de-long-conv-phone`, `de-interviews`) instead of the ASR sets: the first three also on the public
interviews and the sample, `app+second` also on the `de-terms` sets, and `app+cohere` on the sample. `app+judge` and
`app+judge-absent` run on the `de-terms` sets and `de-interviews`, and `apple-laughter` on the 57 hours of sets with
laughter tags. `bench-data` downloads about 32 GB; 24 GB of it are the Wismut videos, which it
deletes once it has their audio.

## Systems

| Name | Model | Runtime |
|---|---|---|
| `parakeet-v3` | NVIDIA Parakeet TDT 0.6B v3. The Parakeet systems transcribe 6 windows at a time instead of FluidAudio's 4: the same text, faster on the M3 | FluidAudio (Core ML) |
| `parakeet-ultra` | Parakeet Ultra, Moondream's further training of v3 (CC BY 4.0) and the app's speech model, in FluidInference's Core ML conversion at the app's commit, which `bench-run` downloads to the Hugging Face cache | FluidAudio (Core ML) |
| `apple` | Apple `SpeechTranscriber` | Speech framework |
| `whisper-turbo` | Whisper large-v3-turbo | mlx-whisper |
| `qwen3-asr-1.7b` | Qwen3-ASR 1.7B with Qwen3-ForcedAligner | mlx-qwen3-asr |
| `whisper-turbo-german` | Whisper large-v3-turbo fine-tuned on German (primeline) | mlx-whisper |
| `canary-1b-v2` | NVIDIA Canary 1B v2, source language forced; word times from Qwen3-ForcedAligner on 30 s pieces | mlx-audio |
| `cohere-transcribe` | Cohere Transcribe 03-2026 (2B); word times as for Canary. Gated: accept the terms on Hugging Face. FluidAudio's Core ML port of the same model (int8 encoder, fp16 decoder), on pieces of at most 20 s cut in pauses, scored 16.5 % WER on `de-public-sample` against 14.6 % for this; its mel front end equals mlx-audio's, so the loss is in the converted model, and the app runs Cohere on MLX | mlx-audio |
| `nemotron3-fast128` | NVIDIA Nemotron 3 diarization (Sortformer), `fast128` preset | FluidAudio (Core ML, Neural Engine) |
| `nemotron3-offline` | The same model, `offline` preset: 27 s chunks and fewer speaker-cache updates | FluidAudio (Core ML, GPU) |
| `community1` | pyannote community-1 | FluidAudio (Core ML) |
| `app` | The app's pipeline end to end (`app/TranscribeKit`, its `transcribe` command): Parakeet Ultra and Nemotron 3 offline at the same time, each word with the speaker the speaker model's probabilities and the words' sentences give it (`Pipeline.speakers`). It should match `parakeet-ultra` and `nemotron3-offline` | FluidAudio (Core ML) |
| `app+judge`, `app+judge-absent` | The app's pipeline with a dictionary, `transcribe --terms`: each file's terms, or for `-absent` terms that are not in the file (the other interviews' terms, or the other term set's terms), so that every change is a false replacement. Parakeet judges the terms: words that look or sound like a term are scored against the encoder output of the same transcription with and without the term, on Parakeet Ultra's weights with the joint's output layer in fp32 on the CPU. The words have its matches above margin 2 applied, and its matches are the candidates, which it keeps only above −8 | FluidAudio (Core ML), then Swift (Accelerate) |
| `app+second` | The app's pipeline as the app runs it, with Apple's recognizer as a second opinion on the words, `transcribe --second-opinion`: where Apple heard the recording differently, stored as `alternatives`, each with Apple's confidence, the judge's `margin` (log P(Apple's text) − log P(ours) on the transcription's encoder output; the app does not offer Apple's text below −10) and whether the system spell checker rejects one of our words in it (`misspelled`). Its words are `app`'s; `bench-second-opinion` scores the marks the app shows | FluidAudio (Core ML), then Speech framework and Swift (Accelerate) |
| `app+cohere` | The app's pipeline as the app runs it with Cohere on (the default with more than 8 GB of memory), `transcribe --second-opinion --cohere`: `app+second` with Cohere Transcribe (speech-swift's 8-bit MLX conversion, at a fixed commit) transcribing again the stretches of up to 30 s where at least 0.09 of Apple's words per word of Parakeet's are missing from Parakeet's or different, not counting words Apple left out (without Apple's words, where they have a mean confidence below 0.9457); its words replace Parakeet's there, unless Cohere runs in a loop or writes fewer than nine in ten of Parakeet's words, before the speakers and Apple's alternatives. Its words where Parakeet heard other words or none have `retranscribed: true`; the app does not offer Apple's text on them | FluidAudio (Core ML), MLX, then Speech framework and Swift (Accelerate) |
| `app+names` | The app's pipeline as `app`, with the names it suggests: words of names the transcript has at least twice (NaturalLanguage's name tagger), judged as terms on the transcription's encoder output; it keeps the judged matches above margin 0 outside the dictionary's and never applies them, so its words are `app`'s and its matches are the candidates for `bench-thresholds --system app+names`. At margin 0, as the app keeps them, 35 suggestions in 40 hours: 26 make the text better, 1 worse; 30 are on `de-wismut` | FluidAudio (Core ML), then NaturalLanguage and Swift (Accelerate) |
| `apple-laughter` | The confidence of Apple's sound classifier (SoundAnalysis, version 1) in its laughter classes, for one-second windows every half second, as the app's `Laughter` runs it. The app keeps windows from 0.4: on `de-wismut` they find 45 % of the tags with 27.7 false laughs per hour. [Gillick et al.'s laughter detector](https://github.com/jrgillick/laughter-detection) (the ResNet trained on Switchboard phone calls), which the benchmark no longer runs, found 34 % with 40.2 at 0.6 and 22 % with 14.0 at 0.7 | SoundAnalysis |
| `<asr>+vad` | The ASR system on speech only: Silero VAD removes pauses of 2 s or more, and the words get their original times back | FluidAudio (Core ML) for the VAD |

To add a system, add it to `SYSTEMS` in `src/bench/run.py` with the sets it runs on, and then either add a
function to `WORKERS` in `src/bench/workers.py`, or add a case to `swift/Sources/main.swift` and the name to
`SWIFT_SYSTEMS`. A system writes `words` (text, start, end), `segments` (speaker, start, end) or both.
FluidAudio is a local clone in `vendor/`, shared with the app, pinned to release 0.17.2, the first with the fix for
Nemotron 3 on macOS 27 ([FluidAudio#952](https://github.com/FluidInference/FluidAudio/pull/952)), with
`vendor/fluidaudio.patch`, whose header lists what it changes.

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
| `de-zenodo-vr` | 16 visitor interviews and 2 developer interviews (one a Zoom call with 3 speakers) about VR applications in memorial sites; 5 h. Christian Günther and Nadine Cremer, [Zenodo 11081324](https://zenodo.org/records/11081324), CC BY 4.0. Whisper drafts corrected by hand, without fillers | ASR, diarization and laughter in real one-on-one interviews |
| `de-wismut`, `de-wismut-phone` | The 10 oral-history interviews of [Wismut-Erbe](https://wismut.saw-leipzig.de) whose recording and transcript are CC BY-SA (Sächsische Akademie der Wissenschaften zu Leipzig); 26 h, 1.5–3.5 h each, about 700 laughter tags. The phone version is simulated as for `de-read-phone` | Long interviews, laughter; the phone version only for laughter |
| `de-forschergeist` | Three episodes of the [Forschergeist](https://forschergeist.de) podcast (Metaebene, CC BY-SA 4.0), a host and a researcher, with the podcast's transcripts; 5 h | Long two-person conversations |
| `de-public-sample` | One excerpt of whole turns from each recording of the three public sets: 9 min of each Wismut interview, 3.5 min of each Zenodo interview, 10 min of each Forschergeist episode; 3.3 h. Built from those sets; delete it after building one of them again | Slow ASR systems on real interviews |
| `ami-sdm`, `ami-mhm` | 4 AMI test meetings, far-field microphone and headset mix, forced-alignment labels from [diar-forced-alignment](https://github.com/nttcslab-sp/diar-forced-alignment) | Diarization in real meetings; `ami-mhm` is comparable to published numbers |

The benchmark's code is under the repository's Apache License 2.0; its data is not part of the repository. `bench-data`
downloads each set from its source, under that source's licence: FLEURS CC BY 4.0, VoxPopuli CC0, ESC-50 CC BY-NC 3.0
(so `de-events-phone` is for non-commercial use only), VoxConverse CC BY 4.0, AMI and its forced-alignment labels CC BY
4.0, the Zenodo interviews CC BY 4.0, Wismut-Erbe CC BY-SA and Forschergeist CC BY-SA 4.0. `de-terms-tts-phone` clones
the voices of real VoxPopuli speakers, so keep its audio to yourself. `de-interviews` is private and cannot be built
from this repository.

## Metrics

- WER after normalization: lowercase, no punctuation, ß→ss, fillers removed.
  "er" and "um" count as fillers only in English sets; in German they are words.
  Numbers are not normalized, so "20" and "zwanzig" do not match.
- Errors by kind (`bench-compare`): each error is a particle put in, left out or swapped ("ja", "halt", "so"),
  a contraction or dialect form ("hab", "gabs", "des", "wüsst"), a spelling or compound ("noch mal",
  "Home Office"), a repetition or false start, a number in digits on one side and words on the other, or content.
  The content WER counts only content errors; the other kinds are what transcription conventions decide. A sample
  of 60 content errors on `de-wismut` had 2 dialect forms and 3 self-repairs among them.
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
- Laughter (`bench-laughter`): a tag counts as found if a detected laugh is within 2 s of it, and a detected
  laugh with no tag that close counts as false. A tag has one time, where it sits between the aligned words, not
  the laugh's start and end. Detections are the windows from a threshold on, joined where they overlap.
- Speed as a multiple of real time, and the peak memory footprint of the process.
  Apple's speech service runs in a separate process, so its memory is not counted.

## Limits

- Speed and memory come from a MacBook Air M3 with 16 GB. It has no fan, so files late in a long `bench-run`
  are slower from heat; compare systems by runs close in time.
- The simulated conversations do not have real turn-taking, backchannels or laughter.
- The public interview transcripts are simplified: they leave out fillers, which the WER ignores anyway, but also
  repetitions and false starts, and they keep some dialect. These conventions make 2.4–4.3 points of the app's WER:
  its content WER is 14.9 % on `de-wismut`, 10.0 % on `de-zenodo-vr` and 4.4 % on `de-forschergeist`, against a WER
  of 19.2 %, 12.4 % and 6.8 %. Compare systems on them, not with other sets. Transcribers do not tag every laugh, so
  false laughs per hour are an upper bound.
- Parakeet was trained on openly licensed YouTube audio (YODAS); if one of the public recordings is on YouTube, its
  WER there is too good.
- Some VoxPopuli clips start or stop in the middle of a word, which increases the WER of all systems.
- Synthetic speech is clearer than real speech. Use `de-terms-tts-phone` to compare systems, not for
  absolute accuracy.
- The judge's thresholds were chosen on these sets with an earlier MLX prototype that ran the encoder again in
  fp32; the interviews have only 32 missed term occurrences. The judge scores with the transcription's own encoder
  output (6-bit weights, fp16, 15 s windows). Near the thresholds its margins are about 1 lower than the
  prototype's, with a spread of about 4. The app applies a match only above margin 2: above 0, the controls with
  absent terms replace "Aber" with "Uber" twice (margins 1.2 and 0.2). With Parakeet Ultra, the review threshold went
  down from −5 to −8: the 13 matches there all made the text better, and the controls with absent terms had one.
  Check the thresholds with `bench-thresholds` on more data before trusting them.
