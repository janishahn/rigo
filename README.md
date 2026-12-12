# Rigo

Interview recordings are sensitive material, and uploading them to a cloud service is often out of the question in
research, oral history and journalism. Rigo transcribes them on your Mac. It was made for German one-on-one
interviews and handles English as well, and its speech models run on the Mac, so recordings and transcripts stay on it.

Drop a recording into a project and Rigo writes the transcript, tells the speakers apart and names them Interviewer and
Participant when it can tell who asks the questions. Playback follows the words as you read, and Review tracks how
much of each recording you have listened to. A correction made once carries forward to the same misheard word later in
the interview. Names used elsewhere in the recording and terms from the interview's dictionary are suggested where they
were misheard: Rigo underlines them and plays each one in context so you can accept or dismiss it on the spot. German
transcripts are cleaned up for reading. Rigo leaves out fillers, repeated words and restarted sentences. You can
compare the result with the words Rigo first recognized.

![Rigo shows four interviews in the sidebar. In the German transcript, each turn has a speaker and timestamp.
Playback highlights “Perspektive” at 0:30 above the colour-coded waveform.](docs/screenshot.png)

An interview from Christian Günther and Nadine Cremer's appendix to "Virtual Reality in Gedenkstätten"
([Zenodo](https://zenodo.org/records/11081324), CC BY 4.0), as Rigo transcribed it.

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
   transcription keeps running in the background and shows its progress under Still transcribing in the start window.
3. **Read along and check the marks.** Press Escape or ⌘K to play and pause, ⌘↩ to play from the caret or Option-click
   any word to play from there; playback follows the text as it goes. Open Review in the toolbar, step through flagged
   words with Edit › Next Word to Check (⌘U), or click one. Each mark plays in context with a popover: Return dismisses
   the suggestion, Tab accepts it, and typing corrects the words. For names or technical terms, add them in the
   Dictionary tab (or select a word and press ⌘D for Add to Dictionary) so Rigo searches the recording for them.
4. **Fix speakers and track listening.** Click a speaker's name in the margin to rename them, pick a colour or toggle
   the Interviewer role. When words landed with the wrong speaker, select them and choose Speaker of Selection from
   the context menu; for a whole paragraph, Control-click in it and choose Speaker of Paragraph. Review shows how much
   of the recording has played. Choose Changes in Review to see corrections, including deletions, and undo them
   individually. Compare with Original Transcript in the ⋯ menu shows the words Rigo first recognized. Exports
   always use your edited text.
5. **Export.** Click Export in the toolbar (or File › Export…, ⇧⌘E), choose Word, plain text or subtitles, and pick
   Dresing & Pehl or Kuckartz & Rädiker rules or your preferred timestamp placement. When a project holds several
   transcribed interviews, one checkbox exports all of them into a folder at once.

## Install

Rigo needs a Mac with Apple Silicon and macOS 26 or later.

1. Download `Rigo.zip` from the [latest release](https://github.com/janishahn/rigo/releases/latest) and open it. It
   unpacks to a folder; move the Rigo app in it to the Applications folder.
2. Open it. macOS refuses the first time, because Rigo is not signed by a registered Apple developer: open System
   Settings › Privacy & Security, scroll down to the message about Rigo and choose Open Anyway.
3. Rigo detects the language and downloads the speech model it needs. For German and English, the first download
   totals about 2.6 GB (1.2 GB on a Mac with 8 GB of memory). For languages that use Parakeet it totals about 910 MB.
   German cleanup adds 580 MB. Switching it off in Settings deletes its model. Choosing Smooth above a finished
   German transcript downloads another 5.2 GB on first use. Smoothing can change the meaning of a sentence.
   You can check and revert its edits in Review.

To remove Rigo, delete the app and its models' folder, `~/Library/Application Support/Rigo` (and, if no other app uses
FluidAudio, the speaker model in `~/Library/Application Support/FluidAudio/Models`).

When Rigo starts, and once a day while it runs, it asks GitHub whether there is a newer version and downloads it; a
notice in the corner of the window offers Update and Relaunch, which replaces the app and opens it again. Settings ›
Updates can leave the download until you ask for it. Apart from that and the model downloads from Hugging Face, Rigo
stays offline.

Projects are `.rigo` files that you keep wherever you keep your research. A project holds its interviews' transcripts
and a link to each recording, not the recording itself.

## How it works

Whisper base detects the recording's language. Cohere Transcribe 2 recognizes the words in the 14 languages it knows
(the 2B on Macs with more than 8 GB of memory, Nano on 8 GB or less), Parakeet Ultra handles the others, and NVIDIA Nemotron 3
tells the speakers apart, all running locally on the Neural Engine and GPU.

Apple's sound classifier marks laughter. On German transcripts, a local word tagger (mmBERT-small with a fine-tuned
adapter) leaves out fillers, repeated words and restarted sentences without adding or rewording anything; the recognized
words stay underneath so you can play the audio and compare the two versions. See [`app/README.md`](app/README.md) for
the full pipeline details and benchmark measurements.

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
on transcripts published under that licence. The models themselves are not part of this repository; Rigo downloads them
from Hugging Face under their own licences. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) lists those licences along
with the libraries the app is built on.
