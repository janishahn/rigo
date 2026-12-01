# Rigo

Rigo transcribes recorded interviews on your Mac. It was made for German one-on-one interviews in research, oral
history and journalism, and it handles English as well. The speech models run on the Mac, so recordings and
transcripts stay on it.

Drop a recording into a project and Rigo writes the transcript, tells the speakers apart and names them Interviewer and
Participant when it can tell who asks the questions. Apple's recognizer listens as a second opinion, and where it heard
the words differently, a second, larger model transcribes the passage again. Words that may be wrong are marked, and
Rigo plays each one in context so you can confirm or correct it. The marks catch only part of the mistakes, so Rigo also
shows how much of each recording you have listened to. Playback follows the words as you read, a correction made once
carries to the same misheard word later on, and names used elsewhere in the interview are suggested where they were
misheard. German transcripts are also cleaned up for reading: fillers, repeated words and restarted sentences are left
out, and "Show original transcript" brings back every word.

![A Rigo project window: the sidebar lists the project's interviews, the transcript shows each turn with its speaker
and time, uncertain words underlined and a corrected paragraph marked, and the player at the bottom draws the
recording's waveform.](docs/screenshot.png)

An interview from Christian Günther and Nadine Cremer's appendix to "Virtual Reality in Gedenkstätten"
([Zenodo](https://zenodo.org/records/11081324), CC BY 4.0), as Rigo transcribed it, with its first paragraph corrected
by hand.

Transcripts export as Word, plain text or subtitles, optionally in the layout of Dresing & Pehl's or Kuckartz &
Rädiker's transcription rules. AI agents can work with projects too, through the `rigo` command; the app explains it
to them in its own guide.

## Install

Rigo needs a Mac with Apple Silicon and macOS 26 or later.

1. Download `Rigo.zip` from the [latest release](https://github.com/janishahn/rigo/releases/latest) and open it. It
   unpacks to a folder; move the Rigo app in it to the Applications folder.
2. Open it. macOS refuses the first time, because Rigo is not signed by a registered Apple developer: open System
   Settings › Privacy & Security, scroll down to the message about Rigo, and choose Open Anyway. macOS asks again
   after each update.
3. The first transcription downloads the speech models once, about 870 MB. On Macs with more than 8 GB of memory the
   second model adds 2.4 GB, and German transcripts add 580 MB for the cleanup; Settings can switch both off.

When Rigo starts, it asks GitHub whether there is a newer version and tells you once. Apart from that and the model
downloads from Hugging Face (and macOS fetching its own recognizer's language model once), Rigo stays offline.

Projects are `.rigo` files that you keep wherever you keep your research. A project holds its interviews' transcripts
and a link to each recording, not the recording itself.

## This repository

- `app/` is the app and its transcription pipeline (Swift). `app/README.md` explains how the pipeline works, what each
  step measured on the benchmark, and how to build and run it.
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
