# Rigo

Interview recordings are sensitive material, and uploading them to a cloud service is often out of the question in
research, oral history and journalism. Rigo transcribes them on your Mac. It was made for German one-on-one
interviews and handles English as well, and its speech models run on the Mac, so recordings and transcripts stay on it.

Drop a recording into a project and Rigo writes the transcript, tells the speakers apart and names them Interviewer and
Participant when it can tell who asks the questions. Words that may be wrong are underlined, and Rigo plays each one in
context so you can confirm or correct it on the spot. Because automatic marks catch only part of the mistakes, the
sidebar also tracks how much of each recording you have listened to. Playback follows the words as you read; a
correction made once carries forward to the same misheard word later in the interview, and names used elsewhere in the
recording are suggested where they were misheard. German transcripts are cleaned up for reading: fillers, repeated words
and restarted sentences are left out, while Show Original Transcript brings back every spoken word.

![A Rigo project window: the sidebar lists the project's interviews, the transcript shows each turn with its speaker
and time with uncertain words underlined, and the player at the bottom draws the recording's waveform.](docs/screenshot.png)

An interview from Christian Günther and Nadine Cremer's appendix to "Virtual Reality in Gedenkstätten"
([Zenodo](https://zenodo.org/records/11081324), CC BY 4.0), as Rigo transcribed it, with its first paragraph corrected
by hand.

Finished transcripts export as Word, plain text or subtitles, optionally in the layout of Dresing & Pehl's or Kuckartz &
Rädiker's transcription rules. AI agents can work with projects too, through the `rigo` command; the app explains it to
them in its own guide.

## Working in Rigo

1. **Start a project and add recordings.** Drop recordings onto "Drop recordings here" in the start window (or click
   "choose files…") to open a new project, and save it with File › Save wherever you keep your research. Add more
   interviews later by dropping them onto the project or clicking Add Recording… in the sidebar (File › Add Recording…,
   ⇧⌘I).
2. **Let Rigo transcribe.** Recordings run one after another, with each step and its progress shown in the sidebar. You
   can switch to another app (Rigo sends a notification when a recording is done) or close the project window;
   transcription keeps running in the background and shows its progress under Still Transcribing in the start window.
3. **Read along and check the marks.** Press Escape or ⌘K to play and pause, ⌘↩ to play from the caret or Option-click
   any word to play from there; playback follows the text as it goes. Open Review in the toolbar, step through flagged
   words with Edit › Next Word to Check (⌘U), or click one. Each mark plays in context with a popover: Return says the
   words are right, Tab takes a suggestion, and typing corrects them. For names or technical terms, add them in the Dictionary tab (or select a
   word and press ⌘D for Add to Dictionary) so Rigo searches the recording for them.
4. **Fix speakers and track listening.** Click a speaker's name in the margin to rename them, pick a colour or toggle
   the Interviewer role. When words landed with the wrong speaker, select them and choose Speaker of Selection from
   the context menu; for a whole paragraph, Control-click in it and choose Speaker of Paragraph. The sidebar shows how
   much of each recording has played (up to "all played"), and Show Original Transcript in the Review panel's ⋯ menu
   brings back every spoken word whenever you need the verbatim text.
5. **Export.** Click Export in the toolbar (or File › Export…, ⇧⌘E), choose Word, plain text or subtitles, and pick
   Dresing & Pehl or Kuckartz & Rädiker rules or your preferred timestamp placement. When a project holds several
   transcribed interviews, one checkbox exports all of them into a folder at once.

## Install

Rigo needs a Mac with Apple Silicon and macOS 26 or later.

1. Download `Rigo.zip` from the [latest release](https://github.com/janishahn/rigo/releases/latest) and open it. It
   unpacks to a folder; move the Rigo app in it to the Applications folder.
2. Open it. macOS refuses the first time, because Rigo is not signed by a registered Apple developer: open System
   Settings › Privacy & Security, scroll down to the message about Rigo and choose Open Anyway. macOS asks again after
   each update.
3. The first transcription downloads the speech models once, about 870 MB. On Macs with more than 8 GB of memory the
   second model adds 2.4 GB, and German transcripts add 580 MB for the cleanup; Settings can switch both off, which
   deletes their models.

To remove Rigo, delete the app and its models' folder, `~/Library/Application Support/Rigo`.

When Rigo starts, and once a day while it runs, it asks GitHub whether there is a newer version and downloads it; a
notice in the corner of the window offers Update and Relaunch, which replaces the app and opens it again. Settings ›
Updates can leave the download until you ask for it. Apart from that and the model downloads from Hugging Face (and
macOS fetching its own recognizer's language model once), Rigo stays offline.

Projects are `.rigo` files that you keep wherever you keep your research. A project holds its interviews' transcripts
and a link to each recording, not the recording itself.

## How it works

Parakeet Ultra recognizes the words and NVIDIA Nemotron 3 tells the speakers apart, both running locally on the Neural
Engine and GPU through FluidAudio. While a recording is transcribed, Apple's on-device recognizer listens as a second
opinion, and where it heard the words differently, a second, larger model (Cohere Transcribe, running on the GPU through
MLX) transcribes the passage again.

Words where the models still disagree or confidence is low are marked for review, and Apple's sound classifier marks
laughter. On German transcripts, a local word tagger (mmBERT-small with a fine-tuned adapter) leaves out fillers,
repeated words and restarted sentences without adding or rewording anything; the recognized words stay underneath so
playback and Show Original Transcript keep working. See [`app/README.md`](app/README.md) for the full pipeline
details and benchmark measurements.

## This repository

- `app/` is the app and its transcription pipeline (Swift). `app/README.md` explains how the pipeline works, what each
  step measured on the benchmark and how to build and run it.
- `bench/` is the benchmark the pipeline's choices were measured on, with its own `bench/README.md`.
- `TESTING.md` says what the tests protect and what every change must pass; `AGENTS.md` is for coding agents working
  on the code.

Bug reports and ideas are welcome as [issues](https://github.com/janishahn/rigo/issues), or from the app with
Help › Report an Issue….

## Licence

Rigo is licensed under the [Apache License 2.0](LICENSE). The cleanup's adapter weights
(`app/TranscribeKit/Sources/TranscribeKit/Cleanup.safetensors`) are licensed under CC BY-SA 4.0, as they were trained
on transcripts published under that licence. The speech models are not part of this repository: Rigo downloads them
from their authors under their own licences, which [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) lists along with
the libraries the app is built on.
