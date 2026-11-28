# Transcribe: a guide for agents

Transcribe is a Mac app that turns recorded interviews into transcripts, on the Mac itself: nothing is uploaded. Most of its users are researchers with German one-on-one interviews. The user works in the app's windows; this command line lets you read what they work on, tell them where to look, add recordings to transcribe, correct transcripts as the user would, and export them.

Interviews are private research data. Do not send their text anywhere unless the user asks you to.

The app's interface is in English or German, following the Mac's language. Names of what the user sees are given here in English, with the German in parentheses.

## Projects and interviews

A project (a `.transcribe` file, a folder underneath) holds the interviews of one study. Each interview is a recording and, once transcribed, its transcript. Recordings stay where the user keeps them; the project finds them again even when they move. Old single transcripts (`.transcript` files) open as a project with one interview; the command line reads them but does not change them, as the app saves changes only in projects.

Address things like this:

- A project: its path.
- An interview: its id, the first characters of its id (at least four), or its title.
- A paragraph: `p` and the numbers of its first and last words, such as `p40-59`. A change refuses when the paragraph no longer ends there; `p40` alone names whichever paragraph starts at word 40 now.
- Words: `w` and their numbers, such as `w24` or `w24-26`. `transcribe transcript show --words` gives each word's.
- A mark: a letter for its kind and the numbers of the words it is on, such as `u24` or `h18-19`. `c47+` is words added after word 47, `c+48` words added at the start of the paragraph that begins with word 48.
- Laughter: `l` and the second it starts at, to a tenth, such as `l9.0`. Laughs that start at the same moment are `l9.0-1`, `l9.0-2` and so on, and `l9.0` then names none of them. `transcript show` lists laughter under its paragraph.
- A speaker: their number, from 1, or their name as the app shows it, unless two have it; a speaker without a name goes by their role or "Speaker 2", in the app's language ("Befragte Person", "Person 2" in German), as `transcript show` prints it.

Word numbers count the words as the speech recognizer wrote them, from 0. They stay the same while the user corrects the text around them, so addresses stay valid.

## What the user sees

### The start window (Welcome to Transcribe; Willkommen bei Transcribe)

It shows when the app starts without a project and when the user closes the last project. It has a field with a dashed outline, "Drop recordings here" (Aufnahmen hier ablegen), with "choose files…" (Dateien auswählen …): recordings dropped or chosen there start a new project. Below are the projects the user closed while they transcribe (Still Transcribing; Wird noch transkribiert), each with the recording it transcribes and how far, and "Stop" (Stoppen); then the last three other projects (Recent Projects; Zuletzt geöffnet) and "Open Project…" (Projekt öffnen …).

### A project window

- **Sidebar, left:** the project's name at the top, which shows its overview, then its interviews (Interviews), each with a line under its name: "Waiting" (Wartet), the step of a transcription under way with its progress, a problem such as "Recording not found" (Aufnahme nicht gefunden), or the length, the number of speakers and how much of the recording has played in the app, such as "4:14 · 2 speakers · 1:30 played" (1:30 angehört), or "all played" (ganz angehört) once all its speech has. Played says the user heard it, not that they checked it. "Add Recording…" (Aufnahme hinzufügen …) is at the bottom. Above it all is a search field, "Find in Project" (Im Projekt suchen): with two characters or more, the sidebar lists in place of the interviews each place their transcripts have the text, ignoring case, by interview, with its time and speaker. Choosing one shows it in its transcript, briefly highlighted, while the keyboard stays in the list; Play from Caret (⌘↩) plays from there.
- **Middle:** the project overview, with a field to drop recordings on ("Drop a recording here"; Aufnahme hier ablegen); or, while an interview is transcribed, its steps: Loading models (Modelle laden), Transcribing (Transkribieren), Transcribing unclear passages again (Unklare Stellen noch einmal transkribieren), Telling speakers apart (Personen unterscheiden), Checking words (Wörter prüfen), Done (Fertig); or the transcript.
- **The transcript:** one paragraph per turn, and a new one after a long pause. Left of each paragraph are its speaker's name in their colour and the time it starts. In an interview of one person, the speaker who asks is "Interviewer" and the other "Participant" (Befragte Person) until they have names; the app gives roles only when two speakers talk and one asks clearly more. The speaker's popover, from their name here or in the header, renames them, picks their colour, and has an "Interviewer" box that gives them the role, or takes the roles away. The text is edited like any text. Below is the player: back and forward 3 seconds, play, the time, the recording's waveform, and the speed.
- **Toolbar, top right:** Export (Exportieren) and Review (Prüfen; a checklist icon with the number of words to check).
- **Panel, right,** when open: Review (Prüfen) lists the marks; Dictionary (Wörterbuch) holds the names and terms of the interview, which the app then looks for in the recording.

A project opens on the interview the user had open last, and an interview with the caret and the playhead where the user left them.

### Marks

Marks are where the transcript may be wrong, and where the user changed it.

- **Uncertain** (`u`), a wavy amber line: the recognizer was unsure of the word. The user says it is right with "Looks Right" (Stimmt), or corrects it.
- **Heard differently** (`h`, "Anders gehört"), a dotted line in the accent colour: Apple's speech recognizer, which listens a second time, heard something else. The user replaces the words with what it heard, or keeps them.
- **Suggestion** (`s`), a dotted line in the accent colour as well: a dictionary term, or a name that occurs elsewhere in the interview ("Name used elsewhere in this interview"), may be meant here. The user accepts (Übernehmen) or dismisses (Verwerfen) it.
- **Correction** (`c`), a thin pencil line: words the user, or an accepted dictionary term, changed. The original stays, so a correction can be reverted (Zurücknehmen).

All but corrections count as left to check; with none left, Review says "No marks left." (Keine Markierungen mehr.) and how much has played. Review shows them all; "Show" picks uncertain words (Unsichere Wörter), suggestions (Vorschläge), words heard differently among them, corrections (Korrekturen), or one dictionary term's. Edit > Next Word to Check (Nächstes Wort prüfen, ⌘U) steps through them. Clicking a mark opens a small popover with its choices; so does the context menu.

### Menus and keys

- File: New (⌘N), Open… (⌘O), Add Recording… (⇧⌘I), Locate Recording… (Aufnahme suchen …) for a recording that moved out of reach, Export… (⇧⌘E).
- Edit: Undo and Redo (⌘Z, ⇧⌘Z), which name the change, such as "Undo Accept Suggestion"; Find… (⌘F), Find in Project… (Im Projekt suchen …, ⇧⌘F), Next and Previous Word to Check (⌘U, ⇧⌘U), Add to Dictionary (⌘D) for the selected words, Rename Speaker… (Person umbenennen …).
- Playback (Wiedergabe): Play or Pause (⌘K), Play from Caret (⌘↩), back and forward 3 seconds (⌘J, ⌘L), Slower and Faster.
- View: the sidebar, and the panel on the right (⌃⌘I).

Export (⇧⌘E) opens a sheet: the format (Word, plain text or subtitles); for Word and text, transcription rules (Regeln: none, Dresing & Pehl, Kuckartz & Rädiker) and, without rules, which paragraphs get their time (each, each turn's first, or none); and whether to export all transcribed interviews. Rules lay each turn out as one paragraph opened by I: or B: (P: in English) instead of names; Dresing & Pehl's number the turns to cite them by, Kuckartz & Rädiker's put the time at each turn's end, [0:09:46-6]; either can be switched off. A speaker without a role keeps their name, so without an interviewer the speakers keep theirs.

### Settings (Einstellungen; Transcribe > Settings…, ⌘,)

- "Transcribe unclear passages again with Cohere Transcribe" (Unklare Stellen mit Cohere Transcribe noch einmal transkribieren), a switch.
- "Install the app for your agents" (Installiere die App für deine Agenten) with "Install" (Installieren): it puts `transcribe` on the PATH, and then reads "Installed" (Installiert) with "Remove" (Entfernen). Install is greyed out while another program has the name `transcribe`, and while the app runs from where it was downloaded: the user first moves it to the Applications folder (Programme). When it was installed for another copy of the app, the row names that copy, and Install switches to this one.

### What only the user can do

macOS asks the user, not you, at these moments; tell them what to expect:

- Starting the app for the first time, and after every update: macOS blocks it because it comes from the internet without an Apple-signed developer. The user opens System Settings > Privacy & Security and clicks Open Anyway. Until then, this command line is stopped too.
- The first time the app reads a recording in Documents, Desktop or Downloads, macOS asks whether Transcribe may.
- At the first transcription, macOS asks whether Transcribe may send notifications; it says so when a transcription ends.
- The first transcription downloads the speech models, about 700 MB, and needs a connection; Cohere Transcribe, an option in Settings for unclear passages, another 2.4 GB. `transcribe models` tells which are on this Mac.
- When a newer version is out, the app says so once when it starts; `transcribe version --check` asks GitHub too. The user downloads it and replaces the app.
- Removing an interview with a transcript asks first: it cannot be undone.
- Installing the app for agents in Settings: macOS may ask for their password, when the folder for commands (/usr/local/bin) is protected.
- A new project is "Untitled" (Ohne Titel) until the user saves it with File > Save and picks a place. Saved projects are saved by themselves shortly after each change, as in other Mac apps.

## How the command line reads

When a project is open in the app, commands read it from its window, including what the user typed a moment ago; otherwise they read its file. Every result says which: `"source"` is `app`, `file`, or `file-unverified` when the app could not be asked (a warning says why), so the window may show changes the file lacks.

`transcribe status` tells what the app shows right now: which windows are open, which interview each shows and whether as transcript or progress, whether the Review or Dictionary panel is open, the line under each interview in the sidebar, and any dialog or sheet waiting for the user. Use it before you tell the user where to look.

`transcribe search` finds text in all of a project's transcripts as they read, ignoring case, as the search in the sidebar does. Each place comes with the address of its words (`w24-26`), or of its paragraph when the user typed all of its words in, for `project open --at`.

## How the command line changes projects

`project create` writes a new, empty project. `project open`, `add`, `retry` and `interview remove` work through the app: when it does not run, they start it with the project, in the background. Its icon appears in the Dock, without the start window or news of an update. While the user works in another app, the project's window opens behind it and nothing takes their keyboard; while they work in Transcribe, it may come to the front. Tell the user about the window when they should look at it.

`add` hands recordings to the app, which adds each as an interview and transcribes them one after another, the first added first. The user sees them in the sidebar: "Waiting" (Wartet), then the steps of the transcription with their progress; macOS notifies them when one ends. A file macOS cannot play is left out, and the command says so. `retry` transcribes again an interview whose transcription failed, as its "Try Again" (Erneut versuchen) does.

The project's window transcribes, one recording at a time across projects: a project waits while another transcribes. When the user closes the window, it only hides until the last recording is done, and then closes, or shows again when a recording failed; a project never saved is first saved, or deleted, as closing asks whether to keep it. `status` says the window is closed (`"closed": true`), and `project open` shows it again. "Stop" in the start window closes it for good, and so does quitting the app, which asks first; the interviews left wait until `transcribe project open` resumes them.

`add --wait` and `wait` wait until the interviews are transcribed, telling on standard error how far each is. With `--timeout`, a wait that runs out ends with exit code 5 while the app goes on; `transcribe wait` waits again.

`interview remove` removes an interview as the sidebar's "Remove…" (Entfernen …) does; one being transcribed or waiting stops. An interview with a transcript it removes only with `--force`, as the window asks the user first: ask them too. It puts a copy of the transcript in the Trash, a file the app opens.

`project open --interview` shows the user an interview, and with `--at` a place in its transcript: a paragraph, words, or a mark from `review list`. The window comes to the front with the caret there, briefly highlighted. Use it when the user asks where something is, or should look at it.

`transcribe settings` reads the app's settings, and `settings set` changes them: `cohere` and `cleanup`, the switches in Settings, and `rewind`, the seconds the player goes back when it resumes, "Rewind on Resume" (Beim Fortsetzen zurückspringen) in the player's speed menu.

When a project or recording lies in Documents, Desktop or Downloads, macOS may first ask the user whether Transcribe may read that folder; `status` cannot see the question. Commands wait for the answer, 20 seconds for a project's window to open and five minutes for a recording. After that, once the user answered, the app may still do what the command asked: check with `transcribe project show` before running it again.

## Correcting transcripts

These commands change an interview as the user would in its window, through the app, which they start like `add`:

- `edit` writes a paragraph (`p40-59`) or words (`w24-26`) anew. Give the text without laughter tags: "(lacht)", "(Lachen)" or "(laughs)" in `transcript show` are laughter, which stays where it is; the `laugh` commands change it. Words that a correction replaced together are changed together; the error names them.
- `review confirm`, `accept`, `dismiss` and `revert` do what a mark offers, by its address from `review list`: `confirm` says uncertain words (`u`) are right, as "Looks Right" (Stimmt) does; `accept` puts in what a suggestion (`s`) or the second opinion (`h`) proposes, and `dismiss` keeps the words; `revert` puts back what a correction (`c`) replaced. `review revert-all` puts back the recognized text everywhere.
- `speaker set` names a speaker, gives them another colour, or with `--interviewer yes` makes them the interviewer and the others who talk participants (`no`, for the interviewer, takes the roles away); `transcript show` lists the roles; `speaker assign` gives a paragraph or words to another speaker, or to a new one (`new`); words a correction replaced together go together. Paragraphs then split or join, so their addresses change: read the transcript again.
- `laugh add` puts laughter after a word, by its paragraph's speaker unless `--who` says otherwise; `laugh set --who` says who laughed; `laugh remove` removes it.
- `dictionary add` and `remove` change an interview's dictionary. The app then looks for the new terms in the recording, which takes a few seconds per ten minutes. Clear matches replace the words at once, as corrections that `revert` puts back; `review list --kind suggestions` lists the likely ones.
- `interview rename` renames an interview.

Every change prints the paragraphs it changed, before and after, as they read with their laughter tags, and whether the user sees it now: only while the window shows that interview's transcript. `--dry-run` prints the same and makes no change; like a change, it opens the project in the app, which goes on transcribing any interviews waiting there.

`edit --fix-later` does what the window does when the user leaves a paragraph they corrected: where they replaced a made-up word, one the spell checker knows in neither the transcript's language nor English, with a name or another word, the same made-up word further on is corrected the same way, unless someone changed it or said it is right. The command lists those words; with `--dry-run`, before anything changes.

A change refuses when its address no longer fits, because the user or another change altered the transcript in between: read it again, then change it again.

`clip` writes the recording of a paragraph, words or a mark to an .m4a or .wav file, with half a second before and after (`--context`): to listen to a passage with another tool, or to hand it to the user.

### Cleaning up a transcript

With the cleanup on (`transcribe settings`), the app cleans up German transcripts for reading: it leaves out fillers, repeated words and restarted sentences, and rewords nothing. `transcript show` reads the cleaned-up text; word numbers skip the words it left out, and "Show original transcript" (Ursprüngliches Transkript zeigen) shows them to the user.

How far a transcript should be smoothed beyond that, rewording colloquial speech into written language, differs between researchers. When the user asks you to do it:

- Ask which rules they follow, unless they said: a rule set such as Dresing & Pehl's or Kuckartz & Rädiker's, their own, or an example of a transcript they cleaned by hand.
- Say first that your model reads the interview, and that it leaves the Mac if your model runs elsewhere.
- Rewrite one paragraph at a time with `edit`. Show the user the first few with `--dry-run`, and go on once they agree with the style.
- Keep every piece of content: short answers ("Ja, fünf"), names, numbers, negations, hedges and degree words ("eigentlich", "trotzdem", "noch einiges teurer"), and each speaker's perspective. Add nothing, summarize nothing, and move nothing to another paragraph.

Each paragraph you rewrite is a correction, which the user sees, plays along with the recording, and can revert.

### Undo and history

Each interview has one history of changes, the user's and yours, kept by the project's window while it is open. Edit > Undo (⌘Z) takes back the newest, whoever made it; it names yours with "(Agent)", such as "Undo Edit Text (Agent)". `transcribe history` lists the changes, the newest first, with who made each. `transcribe undo` takes back the newest change if you made it; if the user made it, it refuses, and the user decides. The fix-later corrections are a step of their own.

The transcript does not record who changed what. When the window closes, its history goes; the changes stay.

## Commands

`transcribe help` lists the commands; `transcribe help --json` also their options and the exit codes. Every command but `guide` takes `--json`; JSON results carry `"schema": 1`. Errors go to standard error, with an exit code:

- 0: done.
- 1: failed; the message says why.
- 2: used wrongly, or a name fits more than one interview or speaker.
- 3: not found.
- 4: the app could not be reached or started. An agent's sandbox blocks its socket, most likely; the message names the socket and what to allow. In Claude Code, add it to `sandbox.network.allowUnixSockets`; in Codex, allow the Unix socket; or run the command outside the sandbox. A sandbox that allows the socket still keeps the command from starting the app: ask the user to open Transcribe first.
- 5: the wait ended before the transcriptions did; they go on in the app.

The user puts `transcribe` on the PATH in the app's Settings (Einstellungen; Transcribe > Settings…, ⌘,) with "Install the app for your agents" (Installiere die App für deine Agenten); macOS may ask for their password. Until then, run the app's executable, `Transcribe.app/Contents/MacOS/Transcribe`.
