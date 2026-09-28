# Transcribe

A macOS app that transcribes interviews on the Mac: the words with NVIDIA Parakeet TDT 0.6B v3 and the speakers
with NVIDIA Nemotron 3, both through [FluidAudio](https://github.com/FluidInference/FluidAudio) on the Neural Engine
and GPU. Nothing is uploaded; the models download once, about 1 GB.

A transcript is a document (`.transcript`, JSON) that the user saves wherever they keep their research files.
It keeps a bookmark to its recording but does not contain it, and it keeps the recognized words unchanged: the
user's corrections and speaker names are stored on top of them.

## Editing

- Correct the text in place; speaker labels and the breaks between paragraphs stay as they are. Words recognized
  with low confidence have a dotted underline (View > Uncertain Words).
- Click a speaker's name to rename them everywhere (also Edit > Rename Speaker…).
- ⌘↩ plays from the word at the caret, or resumes 2 s before where it paused; ⌥⌘← and ⌥⌘→ skip 5 s; the
  keyboard's play/pause key works too. ⌥-click a word, or click a time, to play from there.
- If the recording has moved, File > Locate Recording… (or Locate… in the bar) finds it again.

## Requirements

- An Apple Silicon Mac with macOS 26 or later
- Xcode 26 or later

## Build and run

```bash
../vendor/fluidaudio.sh   # once: clone FluidAudio at the pinned commit and apply our patch
open Transcribe.xcodeproj
```

- `TranscribeKit/` is the pipeline, a Swift package. Its `transcribe` command writes a transcript document for a
  recording: `swift run -c release --package-path TranscribeKit transcribe <audio> <out.transcript>`.
- `Transcribe/` is the SwiftUI app.

## Tests

Both tests run the real pipeline end to end:

- `TranscribeUITests` drives the app's windows with a short synthetic interview (`interview.m4a`, two macOS voices):
  it transcribes it, plays it, renames a speaker, corrects and undoes, saves, reopens it after quitting the app,
  plays from an Option-clicked word, copies and pastes, locates the recording when the bookmark is gone, and it
  cancels a 10-minute version and transcribes again.
  `xcodebuild -project Transcribe.xcodeproj -scheme Transcribe test`; macOS asks once for permission to let the
  test control the app, and the tests take over the keyboard for about two minutes.
- The benchmark's `app` system runs the `transcribe` command on the benchmark's conversation and interview sets;
  its scores must match `parakeet-v3` and `nemotron3-offline`: `uv run bench-run app` in `../bench`.
