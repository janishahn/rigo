# Transcribe: a guide for agents

Transcribe is a Mac app that turns recorded interviews into transcripts, on the Mac itself: nothing is uploaded. Most of its users are researchers with German one-on-one interviews. The user works in the app's windows; this command line lets you read what they work on, tell them where to look, add recordings to transcribe, and export transcripts.

Interviews are private research data. Do not send their text anywhere unless the user asks you to.

The app's interface is in English or German, following the Mac's language. Names of what the user sees are given here in English, with the German in parentheses.

## Projects and interviews

A project (a `.transcribe` file, a folder underneath) holds the interviews of one study. Each interview is a recording and, once transcribed, its transcript. Recordings stay where the user keeps them; the project finds them again even when they move. Old single transcripts (`.transcript` files) open as a project with one interview.

Address things like this:

- A project: its path.
- An interview: its id, the first characters of its id (at least four), or its title.
- A paragraph: `p` and the number of its first word, such as `p40`.
- A mark: a letter for its kind and the numbers of the words it is on, such as `u24` or `h18-19`. `c47+` is words added after word 47, `c+48` words added at the start of the paragraph that begins with word 48.

Word numbers count the words as the speech recognizer wrote them, from 0. They stay the same while the user corrects the text around them, so addresses stay valid.

## What the user sees

### The start window (Welcome to Transcribe; Willkommen bei Transcribe)

It shows when the app starts without a project and when the user closes the last project. It has a field with a dashed outline, "Drop recordings here" (Aufnahmen hier ablegen), with "choose files…" (Dateien auswählen …): recordings dropped or chosen there start a new project. Below are the last three projects (Recent Projects; Zuletzt geöffnet) and "Open Project…" (Projekt öffnen …).

### A project window

- **Sidebar, left:** the project's name at the top, which shows its overview, then its interviews (Interviews), each with a line under its name: "Waiting" (Wartet), the step of a transcription under way with its progress, a problem such as "Recording not found" (Aufnahme nicht gefunden), or the length, the number of speakers and how many words are left to check, such as "0:21 · 2 speakers · 3 to check". "Add Recording…" (Aufnahme hinzufügen …) is at the bottom.
- **Middle:** the project overview, with a field to drop recordings on ("Drop a recording here"; Aufnahme hier ablegen); or, while an interview is transcribed, its steps: Loading models (Modelle laden), Transcribing (Transkribieren), Transcribing unclear passages again (Unklare Stellen noch einmal transkribieren), Telling speakers apart (Personen unterscheiden), Checking words (Wörter prüfen), Done (Fertig); or the transcript.
- **The transcript:** one paragraph per turn, and a new one after a long pause. Left of each paragraph are its speaker's name in their colour and the time it starts. The text is edited like any text. Below is the player: back and forward 3 seconds, play, the time, the recording's waveform, and the speed.
- **Toolbar, top right:** Export (Exportieren) and Review (Prüfen; a checklist icon with the number of words to check).
- **Panel, right,** when open: Review (Prüfen) lists the marks; Dictionary (Wörterbuch) holds the names and terms of the interview, which the app then looks for in the recording.

### Marks

Marks are where the transcript may be wrong, and where the user changed it.

- **Uncertain** (`u`), a wavy amber line: the recognizer was unsure of the word. The user says it is right with "Looks Right" (Stimmt), or corrects it.
- **Heard differently** (`h`, "Anders gehört"), a dotted line in the accent colour: Apple's speech recognizer, which listens a second time, heard something else. The user replaces the words with what it heard, or keeps them.
- **Suggestion** (`s`), a dotted line in the accent colour as well: a dictionary term, or a name that occurs elsewhere in the interview ("Name used elsewhere in this interview"), may be meant here. The user accepts (Übernehmen) or dismisses (Verwerfen) it.
- **Correction** (`c`), a thin pencil line: words the user, or an accepted dictionary term, changed. The original stays, so a correction can be reverted (Zurücknehmen).

All but corrections count as left to check. Review shows them all; "Show" picks one kind, such as "Uncertain words" (Unsichere Wörter). Edit > Next Word to Check (Nächstes Wort prüfen, ⌘U) steps through them. Clicking a mark opens a small popover with its choices; so does the context menu.

### Menus and keys

- File: New (⌘N), Open… (⌘O), Add Recording… (⇧⌘I), Locate Recording… (Aufnahme suchen …) for a recording that moved out of reach, Export… (⇧⌘E).
- Edit: Find… (⌘F), Next and Previous Word to Check (⌘U, ⇧⌘U), Add to Dictionary (⌘D) for the selected words, Rename Speaker… (Person umbenennen …).
- Playback (Wiedergabe): Play or Pause (⌘K), Play from Caret (⌘↩), back and forward 3 seconds (⌘J, ⌘L), Slower and Faster.
- View: the sidebar, and the panel on the right (⌃⌘I).

Export (⇧⌘E) opens a sheet: the format (Word, plain text or subtitles), which paragraphs get their time (each, each turn's first, or none), speakers by name or as Speaker 1, 2, and whether to export all transcribed interviews.

### Settings (Einstellungen; Transcribe > Settings…, ⌘,)

- "Transcribe unclear passages again with Cohere Transcribe" (Unklare Stellen mit Cohere Transcribe noch einmal transkribieren), a switch.
- "Install the app for your agents" (Installiere die App für deine Agenten) with "Install" (Installieren): it puts `transcribe` on the PATH, and then reads "Installed" (Installiert) with "Remove" (Entfernen). Install is greyed out while another program has the name `transcribe`, and while the app runs from where it was downloaded: the user first moves it to the Applications folder (Programme). When it was installed for another copy of the app, the row names that copy, and Install switches to this one.

### What only the user can do

macOS asks the user, not you, at these moments; tell them what to expect:

- Starting the app for the first time, and after every update: macOS blocks it because it comes from the internet without an Apple-signed developer. The user opens System Settings > Privacy & Security and clicks Open Anyway. Until then, this command line is stopped too.
- The first time the app reads a recording in Documents, Desktop or Downloads, macOS asks whether Transcribe may.
- At the first transcription, macOS asks whether Transcribe may send notifications; it says so when a transcription ends.
- The first transcription downloads the speech models, about 1 GB, and needs a connection; Cohere Transcribe, an option in Settings for unclear passages, another 2.4 GB.
- When a newer version is out, the app says so once when it starts.
- Removing an interview asks first: it cannot be undone.
- Installing the app for agents in Settings: macOS may ask for their password, when the folder for commands (/usr/local/bin) is protected.
- A new project is "Untitled" (Ohne Titel) until the user saves it with File > Save and picks a place. Saved projects are saved by themselves shortly after each change, as in other Mac apps.

## How the command line reads

When a project is open in the app, commands read it from its window, including what the user typed a moment ago; otherwise they read its file. Every result says which: `"source"` is `app`, `file`, or `file-unverified` when the app could not be asked (a warning says why), so the window may show changes the file lacks.

`transcribe status` tells what the app shows right now: which windows are open, which interview each shows and whether as transcript or progress, whether the Review or Dictionary panel is open, the line under each interview in the sidebar, and any dialog or sheet waiting for the user. Use it before you tell the user where to look.

## How the command line changes projects

`project create` writes a new, empty project. `project open`, `add` and `retry` work through the app: when it does not run, they start it with the project, in the background. Its icon appears in the Dock, without the start window or news of an update. While the user works in another app, the project's window opens behind it and nothing takes their keyboard; while they work in Transcribe, it may come to the front. Tell the user about the window when they should look at it.

`add` hands recordings to the app, which adds each as an interview and transcribes them one after another, the first added first. The user sees them in the sidebar: "Waiting" (Wartet), then the steps of the transcription with their progress; macOS notifies them when one ends. A file macOS cannot play is left out, and the command says so. `retry` transcribes again an interview whose transcription failed, as its "Try Again" (Erneut versuchen) does.

Only the project's window transcribes. When the user closes it or quits the app, its interviews wait until `transcribe project open` resumes them.

`add --wait` and `wait` wait until the interviews are transcribed, telling on standard error how far each is. With `--timeout`, a wait that runs out ends with exit code 5 while the app goes on; `transcribe wait` waits again.

When a project or recording lies in Documents, Desktop or Downloads, macOS may first ask the user whether Transcribe may read that folder; `status` cannot see the question. Commands wait for the answer, 20 seconds for a project's window to open and five minutes for a recording; after that, run the command again once the user answered.

Other changes, such as corrections, marks, speakers and the dictionary, the command line does not make yet. Tell the user what to do and where, in the words above.

## Commands

`transcribe help` lists the commands; `transcribe help --json` also their options and the exit codes. Every command but `guide` takes `--json`; JSON results carry `"schema": 1`. Errors go to standard error, with an exit code:

- 0: done.
- 1: failed; the message says why.
- 2: used wrongly, or a name fits more than one interview.
- 3: not found.
- 4: the app could not be reached or started. An agent's sandbox blocks its socket, most likely; the message names the socket and what to allow. In Claude Code, add it to `sandbox.network.allowUnixSockets`; in Codex, allow the Unix socket; or run the command outside the sandbox. A sandbox that allows the socket still keeps the command from starting the app: ask the user to open Transcribe first.
- 5: the wait ended before the transcriptions did; they go on in the app.

The user puts `transcribe` on the PATH in the app's Settings (Einstellungen; Transcribe > Settings…, ⌘,) with "Install the app for your agents" (Installiere die App für deine Agenten); macOS may ask for their password. Until then, run the app's executable, `Transcribe.app/Contents/MacOS/Transcribe`.
