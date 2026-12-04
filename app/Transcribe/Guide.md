# Rigo: a guide for agents

Rigo is a Mac app that turns recorded interviews into transcripts on the Mac itself, so nothing is uploaded, and in which the user codes them. Most of its users are researchers with German one-on-one interviews. The user works in the app's windows. This command line lets you read what they work on, tell them where to look, add recordings to transcribe, correct transcripts as the user would, code them when the user asks, and export them.

Interviews are private research data. Do not send their text anywhere unless the user asks you to.

The app's interface is in English or German, following the Mac's language. This guide names what the user sees in English, with the German in parentheses.

## Projects and interviews

A project holds the interviews of one study. It is a `.rigo` file, which is a folder underneath; projects from before the app was called Rigo end in `.transcribe`, and keep their name. Each interview is a recording and, once transcribed, its transcript. Recordings stay where the user keeps them, and the project finds them again even when they move. Old single transcripts (`.transcript` files) open as a project with one interview. The command line reads them but does not change them, because the app saves changes only in projects.

Commands address things like this:

- A project: its path.
- An interview: its id, the first characters of its id (at least four), or its title.
- A paragraph: `p` and the numbers of its first and last words, such as `p40-59`. A change refuses this address when the paragraph no longer ends there; `p40` alone names whichever paragraph starts at word 40 now.
- Words: `w` and their numbers, such as `w24` or `w24-26`. `rigo transcript show --words` gives each word's number.
- A mark: a letter for its kind and the numbers of the words it is on, such as `u24` or `h18-19`. `c47+` names words added after word 47, and `c+48` words added at the start of the paragraph that begins with word 48. Corrections on the same words, as words typed over some of a smoothing change's, are numbered in reading order, `c24-26.1`, `c24-26.2`, and `c24-26` then names none of them. A smoothing change is `r` and the words it replaced, such as `r40-42`.
- Laughter: `l` and the second it starts at, to a tenth, such as `l9.0`. Laughs that start at the same moment are `l9.0-1`, `l9.0-2` and so on, and `l9.0` then names none of them. `transcript show` lists laughter under its paragraph.
- A speaker: their number, from 1, or their name as the app shows it, unless two speakers have that name. A speaker without a name goes by their role or "Speaker 2" in the app's language ("Befragte Person", "Person 2" in German), as `transcript show` prints it.
- A code: its name, unless another code has it; its path from its main code, with `>` between the names, such as `"Arbeit > Belastung"`; or its id, or the first characters of its id (at least four). A fact: its name or its id.
- A passage: its words, such as `w24-80`, or a paragraph's address when it is on a whole paragraph. Only one passage is on any stretch of words.

Word numbers count the words as the speech recognizer wrote them, from 0. They stay the same while the user corrects the text around them, so addresses stay valid.

## What the user sees

### The start window (Welcome to Rigo; Willkommen bei Rigo)

The start window shows when the app starts without a project and when the user closes the last project. It has a field with a dashed outline, "Drop recordings here" (Aufnahmen hier ablegen), with "choose files…" (Dateien auswählen …); recordings dropped or chosen there start a new project. Below are the projects the user closed that are still transcribing (Still transcribing; Wird noch transkribiert). Each shows the recording it transcribes, how far it has got, and "Stop" (Stoppen). Then come the last three other projects (Recent projects; Zuletzt geöffnet) and "Open Project…" (Projekt öffnen …).

### A project window

- **Sidebar, left:** the project's name at the top, which shows its overview, then Codes and Table (Tabelle), the views of the project's coding (below), then its interviews (Interviews). Each interview has a line under its name. It shows "Waiting" (Wartet); the step of a transcription under way, with its progress; a problem such as "Recording not found" (Aufnahme nicht gefunden); or the length, the number of speakers and how much of the recording has played in the app, such as "4:14 · 2 speakers · 1:30 played" (1:30 angehört), with hours from an hour on ("1:01:12"), or "all played" (vollständig angehört) once all its speech has. Played says the user heard it, not that they checked it. "Add Recording…" (Aufnahme hinzufügen …) is at the bottom. Above it all is a search field, "Find in Project" (Im Projekt suchen). With two characters or more, the sidebar lists, in place of the interviews, each place where their transcripts have the text, ignoring case, by interview, with its time and speaker. Choosing one shows it in its transcript, briefly highlighted, while the keyboard stays in the list; Play from Caret (⌘↩) plays from there.
- **Middle:** the project overview, with a field to drop recordings on ("Drop a recording here"; Aufnahme hier ablegen); or, while an interview is transcribed, its steps: Loading models (Laden der Modelle), Transcribing (Transkription), Comparing with Apple’s recognizer (Abgleich mit Apples Erkennung), Transcribing unclear passages again (Neue Transkription unklarer Stellen), Finding speakers (Personenerkennung), Cleaning up (Bereinigung), Done (Fertig); or the transcript.
- **The transcript:** one paragraph per turn, and a new one after a long pause. Left of each paragraph are its speaker's name in their colour and the time the paragraph starts. In an interview of one person, the speaker who asks is "Interviewer" and the other "Participant" (Befragte Person) until they have names. The app gives these roles only when two speakers talk and one asks clearly more. The speaker's popover opens from their name, here or in the header. It renames them, picks their colour, and has an "Interviewer" box that gives them the role, or takes the roles away. The user edits the text like any text. Below is the player: back and forward 3 seconds, play, the time, the recording's waveform, and the speed.
- **Toolbar, top right:** Export (Exportieren) and Review (Prüfen; a checklist icon with the number of words to check).
- **Panel, right,** when open: Review (Prüfen) lists the marks; Dictionary (Wörterbuch) holds the names and terms of the interview, which the app then looks for in the recording.

A project opens on the interview the user had open last, and an interview opens with the caret and the playhead where the user left them.

### Marks

Marks are where the transcript may be wrong, and where the user changed it.

- **Uncertain** (`u`), a wavy amber line: the recognizer was unsure of the word. The user says it is right with "Looks Right" (Stimmt), or corrects it.
- **Heard differently** (`h`, "Anders gehört"), a dotted amber line: Apple's speech recognizer, which listens a second time, heard something else. The user replaces the words with what it heard, or keeps them.
- **Suggestion** (`s`), a dotted grey line: a dictionary term, or a name that occurs elsewhere in the interview ("Name used elsewhere in this interview"), may be meant here. The user accepts (Übernehmen) or dismisses (Verwerfen) it.
- **Correction** (`c`), a thin pencil line: words changed by the user or by an accepted dictionary term. The original stays, so a correction can be reverted (Zurücknehmen).
- **Smoothed** (`r`, "Geglättet"), a fainter pencil line under reworded words: a change the smoothing made (below). Changes of case or punctuation and left-out words have no line; Review lists them all under "Smoothing" (Glättungen), and each can be reverted.

Every mark but a correction or a smoothing change counts as left to check. With none left, Review says "Nothing left to check." (Nichts mehr zu prüfen.) and how much has played. Review shows all marks, and "Show" picks uncertain words (Unsichere Wörter), suggestions (Vorschläge), words heard differently (Anders gehört), corrections (Korrekturen), the smoothing's changes (Glättungen), which "All marks" leaves out, or one dictionary term's. Edit > Next Word to Check (Nächstes Wort prüfen, ⌘U) steps through them. Clicking a mark opens a small popover with its choices; so does the context menu.

### Menus and keys

- File: New (⌘N), Open… (⌘O), Add Recording… (⇧⌘I), Locate Recording… (Aufnahme suchen …) for a recording that moved out of reach, Export… (⇧⌘E).
- Edit: Undo and Redo (⌘Z, ⇧⌘Z), which name the change, such as "Undo Accept Suggestion"; Find… (⌘F), Find in Project… (Im Projekt suchen …, ⇧⌘F), Next and Previous Word to Check (⌘U, ⇧⌘U), Add to Dictionary (⌘D) for the selected words, Rename Speaker… (Person umbenennen …), Code Selection… (Auswahl codieren …, ⌘R), Note… (Notiz …).
- Playback (Wiedergabe): Play or Pause (⌘K), Play from Caret (⌘↩), back and forward 3 seconds (⌘J, ⌘L), Slower and Faster.
- View: the sidebar, and the panel on the right (⌃⌘I).

Export (⇧⌘E) opens a sheet with these choices: the format (Word, plain text or subtitles); for Word and text, the transcription rules (Regeln: none, Dresing & Pehl, Kuckartz & Rädiker) and, without rules, which paragraphs get their time (each, each turn's first, or none); and whether to export all transcribed interviews. Rules lay each turn out as one paragraph opened by I: or B: (P: in English) instead of names. Dresing & Pehl's rules also number the turns to cite them by, and Kuckartz & Rädiker's put the time at each turn's end, [0:09:46-6]; either addition can be switched off. A speaker without a role keeps their name, so without an interviewer the speakers keep theirs. In a project with codes, the sheet also offers the coding as Word files (Codierung): Passages by Code (Textstellen nach Codes), Codebook (Codebuch) and Table (Tabelle); in Codes and Table, Export offers only these.

### Settings (Einstellungen; Rigo > Settings…, ⌘,)

A sidebar lists three panes: Transcription (Transkription) with the first three switches, AI Agents (KI-Agenten) with the command, and Updates.

- "Remove fillers and repetitions" (Füllwörter und Wiederholungen entfernen), a switch, on by default: German transcripts leave out fillers, repeated words and restarted sentences.
- "Smooth the wording with a language model" (Formulierungen mit einem Sprachmodell glätten), a switch, off by default: a language model on the Mac smooths German transcripts and leaves out fillers too, also with the cleanup off (below).
- "Transcribe unclear passages again with a larger model" (Unklare Stellen mit einem größeren Modell noch einmal transkribieren), a switch: Cohere Transcribe.
- "“rigo” command for AI agents" (Befehl „rigo“ für KI-Agenten) with "Install" (Installieren): it puts `rigo` on the PATH, and the row then reads "Installed" (Installiert) with "Remove" (Entfernen). Install is greyed out while another program has the name `rigo`, and while the app runs from where it was downloaded; the user first moves it to the Applications folder (Programme). When it was installed for another copy of the app, the row names that copy, and Install switches to this one.
- "Download updates automatically" (Updates automatisch laden), a switch, on by default: a newer version downloads in the background. It is installed only when the user chooses "Update and Relaunch".

### What only the user can do

These moments need the user; tell them what to expect:

- Starting the app for the first time, and after every update: macOS blocks it because it comes from the internet without an Apple-signed developer. The user opens System Settings > Privacy & Security and clicks Open Anyway. Until then, this command line is stopped too.
- The first time the app reads a recording in Documents, Desktop or Downloads, macOS asks whether Rigo may.
- At the first transcription, macOS asks whether Rigo may send notifications, which it sends when a transcription ends.
- The first transcription downloads the models, about 870 MB, so it needs a connection. Cohere Transcribe, an option in Settings for unclear passages, downloads another 2.4 GB. The cleanup, on by default, downloads 580 MB with the first German transcript, and the smoothing 5.2 GB the first time it runs. `rigo models` tells which are on this Mac.
- When a newer version is out, the app downloads it in the background, unless "Download updates automatically" (Updates automatisch laden) in Settings is off, and a notice in the corner of its window offers "Update and Relaunch" (Aktualisieren und neu starten): the user installs it there, and the app opens again with the projects that were open. `rigo version --check` asks GitHub too.
- Removing an interview with a transcript asks first: it cannot be undone.
- Installing the app for agents in Settings: macOS may ask for the user's password when the folder for commands (/usr/local/bin) is protected.
- A new project is "Untitled" (Ohne Titel) until the user saves it with File > Save and picks a place. Once saved, a project saves itself shortly after each change, as in other Mac apps.

## How the command line reads

When a project is open in the app, commands read it from its window, including what the user typed a moment ago; otherwise they read its file. Every result says which in `"source"`: `app`, `file`, or `file-unverified`. The last means the app could not be asked (a warning says why), so the window may show changes the file lacks.

`rigo status` tells what the app shows right now: which windows are open, whether each shows Codes, Table or an interview, and an interview as transcript or progress, whether the Review or Dictionary panel is open, the line under each interview in the sidebar, and any dialog or sheet waiting for the user. Use it before you tell the user where to look.

`rigo search` finds text in all of a project's transcripts as they read, ignoring case, as the search in the sidebar does. Each place comes with an address for `project open --at`: the address of its words (`w24-26`), or of its paragraph when the user typed all of its words in.

## How the command line changes projects

`project create` writes a new, empty project. `project open`, `add`, `retry`, `smooth` and `interview remove` work through the app. When the app does not run, they start it in the background with the project; its icon appears in the Dock, without the start window or news of an update. While the user works in another app, the project's window opens behind it and nothing takes their keyboard; while they work in Rigo, the window may come to the front. Tell the user about the window when they should look at it.

`add` hands recordings to the app, which adds each as an interview and transcribes them one after another, the first added first. The user sees them in the sidebar as "Waiting" (Wartet), then the steps of the transcription with their progress, and macOS notifies them when one ends. A file macOS cannot play is left out, and the command says so. `retry` transcribes again an interview whose transcription failed, as its "Try Again" (Erneut versuchen) does.

The project's window does the transcribing, one recording at a time across projects, so a project waits while another transcribes. When the user closes the window, it only hides until the last recording is done. Then it closes, or it shows again if a recording failed. A project never saved is first saved or deleted, as closing asks whether to keep it. `status` then says the window is closed (`"closed": true`), and `project open` shows it again. "Stop" in the start window closes it for good, and so does quitting the app, which asks first; the interviews left wait until `rigo project open` resumes them.

`add --wait` and `wait` wait until the interviews are transcribed, reporting on standard error how far each is. With `--timeout`, a wait that runs out ends with exit code 5 while the app goes on transcribing; `rigo wait` waits again.

`interview remove` removes an interview as the sidebar's "Remove" (Entfernen) does; an interview being transcribed or waiting stops. It removes an interview with a transcript only with `--force`, because the window asks the user first: ask them too. It puts a copy of the transcript in the Trash, a file the app opens.

`project open --interview` shows the user an interview, and with `--at` a place in its transcript: a paragraph, words, or a mark from `review list`. The window comes to the front with the caret there, briefly highlighted. Use it when the user asks where something is, or when they should look at something.

`rigo settings` reads the app's settings, and `settings set` changes them. `cohere`, `cleanup` and `smooth` are the switches in Settings. `rewind` sets how many seconds the player goes back when it resumes: "Rewind on Resume" (Beim Fortsetzen zurückspringen) in the player's speed menu.

When a project or recording lies in Documents, Desktop or Downloads, macOS may first ask the user whether Rigo may read that folder, and `status` cannot see the question. Commands wait for the answer: 20 seconds for a project's window to open and five minutes for a recording. After that, once the user has answered, the app may still do what the command asked, so check with `rigo project show` before running the command again.

## Correcting transcripts

These commands change an interview through the app, as the user would in its window, and start the app as `add` does:

- `edit` writes a paragraph (`p40-59`) or words (`w24-26`) anew. Give the text without laughter tags: "(lacht)", "(Lachen)" or "(laughs)" in `transcript show` are laughter, which stays where it is; the `laugh` commands change it. Words that a correction replaced together are changed together; the error names them.
- `review confirm`, `accept`, `dismiss` and `revert` do what a mark offers, by its address from `review list`. `confirm` says uncertain words (`u`) are right, as "Looks Right" (Stimmt) does. `accept` puts in what a suggestion (`s`) or the second opinion (`h`) proposes, and `dismiss` keeps the words. `revert` puts back what a correction (`c`) or a smoothing change (`r`) replaced, and `accept` applies a smoothing change that was held back or reverted. `review revert-all` puts back the recognized text everywhere, and with `--smoothing` takes back every smoothing change instead.
- `speaker set` names a speaker or gives them another colour. With `--interviewer yes` it makes them the interviewer and the others who talk participants; `no`, for the interviewer, takes the roles away. `transcript show` lists the roles.
- `speaker assign` gives a paragraph or words to another speaker, or to a new one (`new`); words a correction or a smoothing change replaced together go together. Paragraphs then split or join, so their addresses change: read the transcript again.
- `laugh add` puts laughter after a word, by its paragraph's speaker unless `--who` says otherwise; `laugh set --who` says who laughed; `laugh remove` removes it.
- `dictionary add` and `remove` change an interview's dictionary. The app then looks for the new terms in the recording, which takes a few seconds per ten minutes. Clear matches replace the words at once, as corrections that `revert` puts back; `review list --kind suggestions` lists the likely ones.
- `interview rename` renames an interview.

Every change prints the paragraphs it changed, before and after, as they read with their laughter tags. It also says whether the user sees the change now, which is only while the window shows that interview's transcript. `--dry-run` prints the same and makes no change. Like a change, though, it opens the project in the app, which goes on transcribing any interviews waiting there.

`edit --fix-later` does what the window does when the user leaves a paragraph they corrected. Where they replaced a made-up word, one the spell checker knows in neither the transcript's language nor English, with a name or another word, the same made-up word further on is corrected the same way, unless someone changed it or said it is right. The command lists the words it corrects, and with `--dry-run` it lists them before anything changes.

A change refuses when its address no longer fits, because the user or another change altered the transcript in between. Read the transcript again, then make the change again.

`clip` writes the recording of a paragraph, words or a mark to an .m4a or .wav file, with half a second before and after (`--context`). Use it to listen to a passage with another tool, or to hand the passage to the user.

`export` writes an interview's transcript as the app's Export does: Word (the default), plain text or subtitles (`--format word|text|subtitles`), optionally in the layout of Dresing & Pehl's or Kuckartz & Rädiker's transcription rules (`--rules`), with the time on each paragraph, each turn or nowhere (`--timestamps`). A file of `-` writes text or subtitles to standard output.

### Cleaning up a transcript

With the cleanup on (`rigo settings`), the app cleans up German transcripts for reading: it leaves out fillers, repeated words and restarted sentences, and rewords nothing. `transcript show` reads the cleaned-up text, and word numbers skip the words the cleanup left out; "Show original transcript" (Ursprüngliches Transkript zeigen) shows those words to the user.

Researchers differ in how far a transcript should be smoothed beyond that, by rewording colloquial speech into written language. When the user asks you to do it:

- Ask which rules they follow, unless they said: a rule set such as Dresing & Pehl's or Kuckartz & Rädiker's, their own, or an example of a transcript they cleaned by hand.
- Say first that your model reads the interview, and that it leaves the Mac if your model runs elsewhere.
- Rewrite one paragraph at a time with `edit`. Show the user the first few with `--dry-run`, and go on once they agree with the style.
- Keep every piece of content: short answers ("Ja, fünf"), names, numbers, negations, hedges and degree words ("eigentlich", "trotzdem", "noch einiges teurer"), and each speaker's perspective. Add nothing, summarize nothing, and move nothing to another paragraph.

Each paragraph you rewrite is a correction, which the user sees, plays along with the recording, and can revert.

### Smoothing

The app can smooth German transcripts itself, with Gemma 4 on the Mac, so nothing leaves it: with the `smooth` setting on, after each new transcription (and after its cleanup when that is on); or for one interview with `rigo smooth` (`--wait` to wait for it), as "Smooth" (Glätten) above its transcript does. When it fails, such as when the download fails, the transcript stays as cleaned up, `rigo smooth --wait` ends with the reason, as it does when the user stops the smoothing, and `status` gives it as the interview's `smoothingFailed` until it is smoothed again. It takes about 20 minutes per hour of recording, and the model downloads once, 5.2 GB. It fixes misrecognized words, punctuation and capitals and smooths spoken sentences, close to what was said. Paragraphs with a correction stay as they are.

Every change is recorded on its own: `review list --kind smoothing` lists each with its address (`r40-42`), the text before and after, its kind (form, omission or wording) and state. A guard holds back changes that may change what was said, with the reason: a content word taken from the paragraph before (`ctx`), another negation (`neg`), number (`num`) or degree word or hedge (`deg`), a new content word (`new`), a changed word with a capital inside, as "KollegInnen" (`case`), a word cut to its start (`cut`), or words marked to check (`marked`) or said to be right (`confirmed`); with each change held back, the others in its sentence are held back too (`sentence`). Still, about 3 to 5 of 1,000 words read differently from what was said, so tell the user the text is a reading version. `transcript show` reads the smoothed text, and with `--words` each word a change wrote has the numbers of the words it replaced, `w24-26` for each of them, which change together; corrections you or the user make go on top of it, and "Show original transcript" shows every spoken word.

### Undo and history

Each interview has one history of changes, the user's and yours, which the project's window keeps while it is open; so does the project, for the changes of its codes, facts and guide. Edit > Undo (⌘Z) takes back the newest change of the interview the window shows or of the project, whoever made it; in Codes and Table, the newest of every interview's and the project's. It names yours with "(Agent)", such as "Undo Edit Text (Agent)". `rigo history` lists an interview's changes, the newest first, with who made each, and `rigo project history` the project's. `rigo undo` takes back an interview's newest change if you made it, and `rigo project undo` the project's; if the user made it, the command refuses, and the user decides. The fix-later corrections are a step of their own.

The transcript itself does not record who changed what, apart from the smoothing's changes. When the window closes, its history goes, but the changes stay.

## Coding

Rigo has the user code interviews, as in Kuckartz & Rädiker's qualitative content analysis: they give passages codes, write what each code means, compare the interviews in a table, and summarize them. Rigo never codes or summarizes by itself. Code only when the user asks you to, with the codes they name or agree to, and say first that your model reads the interviews, as for cleaning up.

### What the user sees

- **Codes** (Codes), in the sidebar: the project's codes as an outline, each with its number of passages, its subcodes' included. A code under another is a subcode (Subcode); a code under none is a main code. The selected code shows its definition (Definition), what it means; its example (Ankerbeispiel), a passage chosen to show it; and its passages, by interview, each with its paragraph's number ("para. 42", „Abs. 42“: its turn's number in the export numbered for citation), its time and note, and a play button. A code with subcodes gives each passage a pop-up of them, where the user moves it from the code to a subcode.
- **Passages** (Textstellen), in the transcript: a stretch of words with codes and a note (Notiz), drawn as a pencil bracket in a margin right of the text, with its codes' names and the first two lines of its note; clicking a bracket shows its codes, note and Remove. A passage with a note and no code is a note in the margin. Code Selection… (Auswahl codieren …, ⌘R) opens a popover from the selected words, which codes them with the code chosen there, the codes given last first, or with a new one from its last row, New Code “x” (Neuer Code „x“); with nothing selected, it codes the turn under the caret. Note… (Notiz …) writes a passage's note.
- **Table** (Tabelle), in the sidebar: a row for each interview and a column for each main code, after the facts and the case summary. A cell shows how many of the interview's passages have the code or one of its subcodes, and the start of the summary (Zusammenfassung) the user wrote of them; "–" where there are none. Selecting a cell opens a pane under the table with its passages, each with its paragraph number ("para. 4"; Abs. 4), a play button and its note, and its summary to write; a case summary's pane lists the interview's facts and its codes' summaries beside it. A fact (Merkmal) is a value each interview has, such as Group or Age; the project says which facts there are, and the user adds them with New Fact… (Neues Merkmal …), renames or deletes them from their column's heading, and writes their values in their cells. Group By (Gruppieren nach) groups the rows by a fact, with "No Group" (Keine Gruppe) for interviews without a value. The case summary (Fallzusammenfassung) is the user's text about the whole interview.
- **The guide** (Leitfaden): the interview guide's questions, which the user pastes once for the project (Add Guide… in Codes, „Leitfaden hinzufügen …“), and which can make a main code of each top-level question, named and defined by it. With a guide, Questions (Fragen) at the right of each transcript's header lists the questions with the time each is asked there; one not asked is dimmed, and choosing one goes to it. Rigo finds a question where the interviewer asks it, so only in transcripts with an interviewer, and it never files the answers under the questions.

A passage is on recognized words, as an address is, so corrections, the smoothing and changes of speakers never move it. Its text is the transcript's text over those words as it reads now, with its corrections and laughter.

### Reading and changing the coding

- `code list` lists the codes in the order Codes shows them, each with its number of passages (its subcodes' included, as Codes counts them), definition and example. `code add` adds one, a subcode with `--parent`; `code rename`, `code define` and `code move` rename, define and move one; `code example` makes a passage its example, and `code example remove` removes it.
- `code delete` deletes a code with its subcodes: every passage loses them, a passage left without codes and note goes, and so do their summaries. The command says how many passages it takes the code off; the user takes all of it back with one Undo.
- `passage code` codes a paragraph (`p40-59`) or words (`w24-80`) with one or more codes, as Code Selection… does: the passage on exactly those words gets them, or a new one does. `passage uncode` takes codes off, `passage note` writes the note, and `passage remove` removes the passage.
- `passage list` lists the passages by interview, each with its place, paragraph, time, codes, note and text; `--code` keeps those with a code or one of its subcodes, and `--interview` one interview's. Quote passages from there: they read as the transcript does.
- `fact add`, `rename` and `delete` change the facts, and `fact set` an interview's value of one. `summary set` writes an interview's summary under a main code, and `case-summary set` its case summary. `table show` reads the table: each interview's facts and case summary, and under each main code its number of passages and its summary.
- `export coding` writes the coding as a Word file, as Export does: the passages under each code (`--part passages`, the default), each after its source, the interview and its turn's number in the transcript's export with Dresing & Pehl's numbers, as Codes shows it ("Zeitzeugin, Abs. 4"), and with its note; the codebook (`--part codebook`), each code numbered by its place in the outline ("1.2") with its definition and example; or the table (`--part table`), each interview with its facts, case summary, and its number of passages and summary under each main code. Headings are in German where at least half of the transcripts are German, in English otherwise.
- `guide set` sets the guide from a text file, a question a line, with its number (`3.1`) where it has one. `guide show` lists the questions and where each transcript asks them; it finds none in a transcript without an interviewer, which `speaker set --interviewer yes` gives. A guide can give starting codes when the user wants them: a main code for each part of it, which you add with `code add`.

Changes of the codes, facts and guide are steps of the project's history; changes of passages, summaries, values and case summaries are steps of their interview's. Each change says where the user sees it (`"place"`): `codes` and `table` are Codes and Table in the sidebar, `questions` the Questions pop-up of each transcript, and `transcript` the transcript with its passages. `--dry-run` says what a change would do without making it.

## Commands

`rigo help` lists the commands; `rigo help --json` adds their options and the exit codes. Every command but `guide` takes `--json`, and JSON results carry `"schema": 1`. Errors go to standard error, with an exit code:

- 0: done.
- 1: failed; the message says why.
- 2: used wrongly, or a name fits more than one interview or speaker.
- 3: not found.
- 4: the app could not be reached or started. Most likely an agent's sandbox blocks the app's socket; the message names the socket and what to allow. In Claude Code, add it to `sandbox.network.allowUnixSockets`; in Codex, allow the Unix socket; or run the command outside the sandbox. Even a sandbox that allows the socket keeps the command from starting the app, so ask the user to open Rigo first.
- 5: the wait ended before the transcriptions did; they go on in the app.

The user puts `rigo` on the PATH in the app's Settings (Einstellungen; Rigo > Settings…, ⌘,) with "“rigo” command for AI agents" (Befehl „rigo“ für KI-Agenten); macOS may ask for their password. Until then, run the app's executable, `Rigo.app/Contents/MacOS/Rigo`.
