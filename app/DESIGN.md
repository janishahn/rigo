# Design

How Rigo's windows look and read: colour, type, spacing, the transcript's page, progress, keyboard, words and numbers.
When a window and a rule here disagree, the window is wrong and changes. What the app does is defined by the code and
its tests (`TESTING.md`); this file defines how it shows it and what it calls it. The Design section of `app/README.md`
gives the idea in a paragraph; this file holds the rules.

## Principles

1. **A typed page with pencil marks.** The transcript is the main thing on screen, set like a typed page on warm paper.
   What waits for the user's decision is drawn under the words as pencil marks, and the recording is a pencil waveform.
   What is decided leaves the page clean: corrections and smoothing changes are listed in Review and taken back there,
   in the context menu or with undo, never underlined.
2. **Quiet chrome.** Toolbars, lists and controls use the system's colours, so colour on screen always means something
   in the content: a speaker, or amber for words the recognizer may have wrong.
3. **The interface does not narrate itself.** A label, a value or a mark says what it is. Text that repeats it,
   explains the layout or reassures is left out (Copy), and a count or an action appears in one place, not again as a
   badge or a footer.
4. **Decide for the user.** Where a measured decision is right often enough, the app makes it and the user can take it
   back. Every mark, toggle and review step costs attention, so one is added only where the app cannot decide.
5. **One key, one meaning.** Controls that look alike behave alike: a key does the same in every popover, typing
   always edits the text, and every mark on the page answers a click.
6. **Native macOS first.** Standard controls, menus, shortcuts, sheets and popovers come before custom ones. What Rigo
   draws itself (the page, the margin, the marks, the waveform) behaves like the native controls around it: in light
   and dark, by keyboard and with VoiceOver.

## Surfaces and colour

- **Paper.** `Palette.paper`, a warm off-white and a warm near-black in Dark Mode, is behind the transcript, the
  progress screen and the export sheet's preview of the file. The sidebar, sheets, popovers and Settings keep the
  system's backgrounds.
- **`Palette`** (`Sketch.swift`) is the only place with literal colours. It holds the paper, the attention amber, the
  six speaker colours and the mark inks. A new colour role is added there with a comment saying what it is for.
- **Chrome** uses the system's semantic colours: the label colours for text, `separatorColor` for lines, the accent
  colour for selection, the playhead and progress. A failure is red in one form, `.red`.
- **Speakers** have six colours: terracotta, moss, plum, teal, rose and olive, each with a light and a dark value. Blue
  is left to the accent, so a speaker never looks like a control, and a new transcript's first speaker gets the colour
  farthest in hue from the system accent (`Palette.colors(for:)`). A speaker's name, 13 pt semibold in their colour,
  reaches 4.5:1 against the paper in both appearances; a new or changed speaker colour is measured before it goes in.
- **Attention amber** (`Palette.attention`) is for uncertain words and words heard differently, at full strength, and
  for nothing else: never for warnings, buttons or progress.
- **Mark inks** are defined once in `Palette.ink` and used by the transcript and the Review list alike. The Review list
  draws suggestions and words heard differently dotted, uncertain words dashed (SwiftUI draws no wave) and, in its
  Corrections and Smoothing lists, changes solid.
- **No shadows.** Surfaces are told apart by their background and by separators.
- **The update notice** is the one surface that floats over a window: a 320 pt panel of the regular material with a
  separator border, 16 pt from the bottom trailing corner of the active project window (above the player bar), and
  only there, so it never takes the window's place or the keyboard. The start window, whose bottom holds the recent
  projects, shows it as one line beside Open Project… instead. It names the update, links What’s New and offers Update and
  Relaunch, or shows the download's progress while that runs for it, with Cancel in Close's place, which stops the
  download and keeps the notice; at rest Close hides it for that version, and Settings › Updates still offers it.
- **Window size** is the user's: nothing else resizes a window. A project window's minimum width is one constant
  (`ProjectView`), the widest sidebar twice, as the detail lies under it and SwiftUI counts it once more, and the
  widest inspector. The detail sets no minimum of its own: what it shows truncates, gives way or scrolls (the progress
  page in a short window), so no state, column drag or content can need more than the window has.
- **Settings** is one grouped form, 500 pt wide and as tall as its rows: Transcription, Updates, and the `rigo`
  command. A window or panel is sized to the controls it holds; a sidebar of panes waits until one pane would not fit.

## Type

- Interface text uses the macOS text styles. Their sizes are fixed on macOS: `.body` 13 pt, `.headline` 13 bold,
  `.callout` 12, `.subheadline` 11, `.caption` 10, `.title3` 15, `.title2` 17. Choose the style of the size you mean;
  `.system(size:)` is not used for interface text.
- Fixed sizes appear in two places only: the reading page's `Style` in `TranscriptView.swift` (text 16 pt, speaker
  names 13 semibold, paragraph times 11 with monospaced digits) and files Rigo writes (the Word export's Arial).
- Weights: regular; semibold for window and section titles, section labels and speaker names; bold only for a word
  inside a sentence that has to stand out. No other weights.
- Every number that changes in place, such as a clock, a percent, the time left or a count, uses `.monospacedDigit()`,
  so the text around it does not move.

## Spacing

Padding and stack spacing come from `Space` in `Sketch.swift`, chosen by role:

| Name   | pt | For                                                                     |
| ------ | -- | ----------------------------------------------------------------------- |
| `xxs`  | 2  | between stacked lines of one item (a title and its caption); a list row's vertical padding |
| `xs`   | 4  | an icon and its label; a capsule's vertical padding                     |
| `s`    | 8  | between controls in a row and items in a small group                    |
| `row`  | 10 | a list row's horizontal padding, and the leading of a section label over the rows |
| `m`    | 12 | between rows of a form or steps of a list                               |
| `l`    | 16 | the inset of a panel or popover                                         |
| `xl`   | 20 | the inset of a sheet or window; between groups in it                    |
| `xxl`  | 24 | between sections                                                        |
| `page` | 40 | a page's outer margin, such as the transcript's top and the progress screen's sides |

Values that must move together, such as a section label and the rows under it, use the same name. The geometry of what
Rigo draws is not spacing: the waveform's heights and stroke pitch, the marks' offset, the margin and its offsets, the
reading column, the line pitch, corner radii, and control and icon sizes are named constants where they are drawn. A
value off the scale that only looks right in one place carries an ignore comment with its reason (Enforcement).

## The reading and editing surface

- **Column.** The text is a column 600 pt wide with the speakers' margin to its left, centred in the window, 40 pt
  below the top and at least 20 pt from the sides. The margin is 148 pt in every interview, room for the default names
  („Befragte Person 12“), so the text's edge stays put.
- **Text.** 16 pt system font in the label colour, lines 26 pt apart; the space under each line is where the marks go.
  A paragraph in the same turn starts 6 pt further down, a new turn 22 pt (`Style.body`).
- **Margin.** At a turn's start, the speaker's name in their colour, right-aligned to the text and cut off when long;
  clicking it renames the speaker and picks their colour. Each paragraph's time, in the secondary label colour with
  monospaced digits, under the name on a turn's first paragraph. Under the pointer a play button appears before the
  time. A pencil stroke 2 pt wide runs down each turn in the speaker's colour at 0.6; the turn playing is at full ink.
- **Marks.** The page marks only words to check, each kind with its own line and ink; the popover names the kind,
  and a click on the words opens it:

  | Mark               | Line                        | Ink                          | Means                                        |
  | ------------------ | --------------------------- | ---------------------------- | -------------------------------------------- |
  | Uncertain          | wavy                        | attention amber              | the recognizer may have it wrong             |
  | Heard differently  | dotted                      | attention amber              | Apple's recognizer heard other words         |
  | Suggestion         | dotted                      | graphite (secondary label)   | a dictionary term or a name from the interview fits here |

  Corrections and smoothing changes are marks too (`Marks.swift`), but have no line: they ask for nothing. Review lists
  them, their popover opens from there, and their context menu reverts them. Each word carries at most one mark, in
  the order smoothing change, correction, suggestion, heard differently, uncertain, so a changed word is never offered
  for a check. A new kind of mark that asks for a check gets a place in that order, and a line or an ink no other kind
  has. Marks sit 3.5 pt below the baseline. A long uncertain stretch is marked whole: marking only its least certain
  words leaves a third of its wrong words without a line on the benchmark's public sample.
- **Playhead.** The word being played has a pill behind it in the accent colour at 0.18, 2 pt wider than the word on
  each side, with a 4 pt radius.
- **Found text.** The words a Find in Project result points to keep the system's find highlight, with black text,
  while the result is selected; an edit takes it away.
- **Place.** When the text rewraps or is rebuilt (the inspector opens, the window resizes, the original transcript is
  shown, smoothing finishes), the paragraph at the top of the view stays there, and the caret and
  selection stay on their words. It is put back in the same layout pass, never only after a delay, and once more
  when the width has settled, as TextKit's estimates of the text above can still move it until then.
- **Where the user left off.** An interview opens with the caret where the user left it, and a short pencil stroke in
  graphite (the secondary label colour), 8 pt long and 1.5 pt wide, sits in the margin at the middle of that line,
  between the turn's stroke and the text, clear of the name, the time and its play button. It only helps the eye find
  the line: it is not a mark, answers no click, and does not move. It goes once the user moves on: plays, moves the
  caret, edits, or the transcript changes. Scrolling keeps it; the search's and the command line's places have none.

## The waveform

The recording is drawn as pencil strokes, one every 3.5 pt, each as high as the recording is loud there. While it is
transcribed, the strokes appear faint as far as the transcription has read the recording, and the part the words have
reached is in full ink. Once the speakers are known the strokes take their colours, the same as in the margin, wiping
in from the left. Ticks below give at most seven times, on the clock. Until the recording has been read there is no
waveform: its place stays empty at its full height, and no placeholder shape stands in for it.

## Progress, long-running and error states

- **The progress screen** shows the interview's title, its file with its length at the end of the line, one picture,
  a status line, and beside the picture's page the list of steps. The picture is built in layers, each following its
  step's real progress, one motion at a time: the waveform's strokes appear as the recording is read; the words ink
  them and, at the same time, fill a small page of lines, one for each stretch of the recording, as long as there is
  speech in it, in paragraphs broken where it is quietest; the speakers' colours wipe over both; and the words to
  check appear once, dotted under their lines, when the words and speakers are done. A later step never draws the
  picture again from the start.
- **The steps** are Recognizing words (Parakeet, Apple's recognizer and Cohere), Finding speakers, which runs beside
  the words, and Removing fillers when the cleanup is on. A running step has a small system progress indicator with its
  percent at the row's end, a finished one a `checkmark` that draws itself, a failed one a red `xmark`, and a waiting
  one nothing in the same place. Each step is one line, a skipped step's reason beside its title, so the steps and the
  button stay where they are.
- **Downloads** are not steps. The speech models download first and alone, and the other models one after the other
  while the recording is transcribed; the model downloading and how much of it is done show on one quiet line with a
  thin bar above the picture. The line keeps its place for the whole transcription when a model was missing at its
  start, and takes none otherwise.
- **The status line** says only what the steps and the download line don't: the model a step loads, or the time left
  at the line's end, and nothing before there is an estimate; a percent is rounded down so it never says 100 % before
  the step is done. The time left appears once a fifth of the step is done, as earlier estimates come out up to twice
  too long.
- **The sidebar row** has the interview's name and one line under it: waiting, the step under way with its percent at
  the line's end, a problem, or once transcribed, the recording's length. A transcribed interview's words left to check
  are counted at the row's end, as Mail counts unread messages, and nothing shows when none are left. It is the one
  place that counts them for every interview; Review's menu counts the open interview's as its To Check filter's
  label. How much has played counts for nothing here: most users read and play only what they are unsure of.
- **States stay distinct**: waiting in the queue, running, done, failed, and stopped (resumes when the project opens
  again). Each has its own words and look, in the sidebar row and on the progress screen alike; a waiting interview
  never shows a running step's indicator.
- **No layout shift between states.** Rows, status lines and captions keep their height from one state to the next:
  a line that only some states fill is reserved in all of them, holding its placeholder at opacity 0 or a space.
- **No fake data.** A waveform, a percent or a time left is shown only when it is real.
- **Errors** say what happened and what to do, with the way out as a button where there is one, such as Locate… for a
  recording that moved.
- **Done.** The moment of "done" before the transcript shows only when the user watched the transcription finish; an
  interview that finished while another was shown opens on its transcript.

## Keyboard and menus

Every shortcut has a menu item, so it can be found in the menu bar and in Help's search:

| Keys        | Command                                       | Menu             |
| ----------- | --------------------------------------------- | ---------------- |
| ⌘Z, ⇧⌘Z     | Undo, Redo, with the change's name            | Edit             |
| ⌘F, ⌥⌘F     | Find…, Find and Replace…                      | Edit > Find      |
| ⇧⌘F         | Find in Project…                              | Edit > Find      |
| ⌘G, ⇧⌘G     | Find Next, Find Previous                      | Edit > Find      |
| ⌘E          | Use Selection for Find                        | Edit > Find      |
| ⌘U, ⇧⌘U     | Next Word to Check, Previous Word to Check    | Edit             |
| ⌘D          | Add to Dictionary                             | Edit             |
| ⇧⌘I         | Add Recording…                                | File             |
| ⇧⌘E         | Export…                                       | File             |
| ⌘K          | Play, Pause (Esc too, in the transcript)      | Playback         |
| ⌘↩          | Play from Caret                               | Playback         |
| ⌘J, ⌘L      | Back 3 Seconds, Forward 3 Seconds             | Playback         |
| ⇧⌘J, ⇧⌘L    | Slower, Faster                                | Playback         |
| ⌃⌘S, ⌃⌘I    | the sidebar and the inspector, from the system's `SidebarCommands` and `InspectorCommands` | View |

- A new shortcut adds its row here and to the Editing list in `app/README.md`. Keys that act on what has the focus, such
  as Return and Tab in a popover or the arrows in a list, are not shortcuts and need no menu item.
- A word's popover keeps one contract: Return leaves the words as they are (Looks Right, Dismiss, Keep), Tab puts in
  the words offered (Accept, Replace), ⌘↩ plays them, Escape closes the popover, and every other key, Delete included,
  edits the text. The button for Return is the prominent one.
- Standard macOS shortcuts keep their meaning: ⌘E is Use Selection for Find, ⌘F and ⌘G find, ⌘Z undoes. Rigo gives none
  of them another command.
- A menu item or button that asks for more before it acts (opens a dialog, sheet, panel or popover that asks something)
  ends in "…". One that acts at once has none, even when it is destructive, and so has one that only asks for
  confirmation, such as Remove.
- An action has one name everywhere it appears: menu bar, context menu, popover, button, Review and its undo name.
  Accepting a suggestion is Accept in the popover, Accept “x” in the context menu and Accept Suggestion as undo.

## Copy

Beyond labels and data, the windows carry only:

- tooltips (`.help`) on icon-only buttons, naming the action and its shortcut ("Back 3 Seconds (⌘J)");
- one line before a destructive or irreversible action, saying its consequence ("Deletes its transcript and
  corrections; the recording file stays.");
- one-line empty states that lead to an action;
- errors that say what happened and what to do;
- one line under a setting for its cost or its risk, such as the download size or that it can change the meaning.

Everything else is left out: sublines that explain a screen, helper text under fields, tooltips on text buttons that
repeat the label, and reassurance. A placeholder is a name or a real example ("Wieczorek"), never an instruction.

One label says one thing. Don't join two facts with "·", or with a comma or slash standing in for it. Give the second
fact its own place (a value at the end of a row, a line or a tooltip line of its own, a glyph), connect the parts with
real words ("from", "in", "on"), or drop it when the window already shows it. Restructuring a label must not add words
that weren't there.

- **Case.** Title Case, as the macOS guidelines set it, for buttons, menu items (a toggle in a menu is one), pop-up
  button items, window and toolbar titles, and an empty state's title ("No Transcript Open", as the system's own empty
  states write it); a tooltip that names an action writes it as its menu item does, without the "…". Sentence case for section headers,
  toggle and checkbox labels in forms, captions and body text. An alert's
  title that is a full sentence takes sentence case and a period ("Rigo can’t read “x”."); one that is a fragment takes
  Title Case and no period.
- **German.** German has no Title Case: buttons and menu items keep normal German capitals („Aufnahme hinzufügen …“).
  The user is „du“. "…" follows a no-break space (U+00A0), as macOS writes it: „Exportieren …“, „Wird gesucht …“.
  Quotes are „…“. Undo names are nouns, as macOS composes „%@ widerrufen“: „Umbenennung widerrufen“, „Rücknahme der
  Korrektur widerrufen“. Step names are what the step does, as an infinitive: „Wörter erkennen“, „Personen
  unterscheiden“.
- **Punctuation.** Curly quotes and apostrophes (“x”, can’t), the ellipsis character "…" (U+2026), an en dash in ranges
  ("0:04–0:20"). No "·" between facts (above).
- **Both languages.** Every string the windows show has its German in `Localizable.xcstrings` in the same change.

## Glossary

Each thing has one name in each language in the windows. `Guide.md` and the command line's text use the same names
where they quote the windows.

| English                            | German                                | Never use                       | Meaning |
| ---------------------------------- | ------------------------------------- | ------------------------------- | ------- |
| Project                            | Projekt                               |                                 | a window and its `.rigo` document, with its interviews |
| Interview                          | Interview                             |                                 | one recording with its transcript and dictionary |
| Recording                          | Aufnahme                              |                                 | the audio or video file; Rigo keeps a bookmark to it |
| Transcript                         | Transkript                            |                                 | the text of one interview |
| Speaker                            | Person                                | Sprecher                        | someone who speaks: a name, or Interviewer and Participant („Befragte Person“) |
| Turn                               | Redebeitrag                           |                                 | a speaker's words until someone else speaks |
| Paragraph                          | Absatz                                |                                 | a block of a turn, with its own time |
| mark                               | Markierung                            |                                 | what Review lists: a word to check, a correction or a smoothing change; only words to check are underlined |
| word to check; check               | Wort zu prüfen; prüfen                | to review, click to review      | a mark that waits for a decision: uncertain, suggestion, heard differently |
| Review                             | Prüfen                                | Review as a verb                | the inspector's tab: the words to check, and in its menu each kind of mark, corrections and smoothing changes included |
| Uncertain                          | Unsicher                              | a confidence number             | words the recognizer may have wrong |
| Looks Right                        | Stimmt                                | Confirm                         | says a word to check is right |
| Suggestion: Accept, Dismiss        | Vorschlag: übernehmen, verwerfen      | Replace with “x”                | a dictionary term or a name from the interview offered for the words |
| Heard differently: Replace, Keep   | Anders gehört: Ersetzen, Behalten     | second opinion (in the windows) | Apple's recognizer heard other words; Replace takes them |
| clear match, likely match          | eindeutiger, wahrscheinlicher Treffer | likely (alone)                  | how sure a dictionary match is |
| Correction: Revert                 | Korrektur: zurücknehmen               | wiederherstellen, Zurück zu, Revert to Original | the user's change of words; its undo name is Revert Correction |
| Cleanup                            | Bereinigen; Bereinigung               |                                 | removing fillers and repetitions, never rewording; the setting is "Remove fillers and repetitions" („Füllwörter und Wiederholungen entfernen“), the step "Removing fillers" („Füllwörter entfernen“) |
| Smoothing; smoothing change        | Glätten; Glättung                     |                                 | the language model's rewording; the setting is "Smooth the wording with a language model" („Formulierungen mit einem Sprachmodell glätten“) |
| Laughter                           | Lachen                                |                                 | a laughter tag in the text |
| Dictionary; term                   | Wörterbuch; Begriff                   |                                 | an interview's names and words the recognizer gets wrong |
| Stop                               | Stoppen                               |                                 | ends transcribing for now; the rest resumes when the project opens |
| Update and Relaunch                | Aktualisieren und neu starten         | Restart, Install                | replaces Rigo with the new version and opens it again; the setting is "Download updates automatically" („Updates automatisch laden“) |
| What’s New                         | Neuerungen                            | Release Notes                   | the release's page on GitHub, with its changes |
| Cancel                             | Abbrechen                             |                                 | discards what was started |
| Remove                             | Entfernen                             |                                 | takes an interview out of the project |
| Recognizing words                  | Wörter erkennen                       | Checking words                  | the step that recognizes the words, with Apple's recognizer listening too and Cohere transcribing again |
| Looking for dictionary terms       | Suche nach Wörterbuchbegriffen        | Checking the dictionary         | the step that matches the dictionary; a term's row says "Looking for it…" („Wird gesucht …“) meanwhile |
| Finding speakers, Finding laughter | Personen unterscheiden, Lacherkennung | Telling speakers apart          | the steps that tell the speakers apart and find laughter |

Pipeline steps never say "check": that word belongs to the words waiting for the user.

## Number forms

Numbers are written by Foundation in the user's locale. Never type a number into the string catalog where Foundation can
write it: a typed number follows the app's language while Foundation follows the region, and the two then disagree.

| Form                     | Where                                         | English                        | German                          | API |
| ------------------------ | --------------------------------------------- | ------------------------------ | ------------------------------- | --- |
| Clock                    | anything about one recording: times, lengths, played, ranges | 3:31, 1:01:12, 0:20 of 3:31 played, Play 0:04–0:20 | 3:31, 1:01:12, 0:20 von 3:31 angehört | `Style.clock`: `Duration` `.time`, hours from 1 h, seconds cut off |
| Sum                      | totals over interviews                        | 3 min 32 sec, 1 hr 1 min       | 3 Min. 32 Sek., 1 Std. 1 Min.   | `Duration.UnitsFormatStyle`, `.condensedAbbreviated`, cut off; minutes and seconds below 10 min |
| Time left                | progress                                      | about 45 sec left, about 1 hr 5 min left | noch etwa 45 Sek., noch etwa 1 Std. 5 Min. | `Duration.UnitsFormatStyle`, at most 2 units |
| Percent                  | progress                                      | 43%                            | 43 %                            | `.percent`, no decimals, rounded down |
| Rate                     | playback speed                                | 1×, 1.5×, 0.75×                | 1×, 1,5×, 0,75×                 | `.number.precision(.fractionLength(0...2))` and "×" touching |
| Size                     | downloads, in Settings and progress           | 2.4 GB, 580 MB                 | 2,4 GB, 580 MB                  | `ByteCountFormatter` (`.file`) from one constant per model |

The clock cuts seconds off, as players and exported timestamps do, and is never rounded. Confidence is not shown. The
sidebar's line about an interview is also what `rigo status` and `rigo wait` report, with the step's percent and the
words to check as fields of their own: a change to the row updates `app/Transcribe/Guide.md`.

## Motion and transitions

- Motion shows where something came from or that a state changed: a popover from its word, the speakers' colours
  wiping into a finished waveform, a tick drawing itself. Nothing moves for decoration.
- Keyboard actions do not animate: stepping with ⌘U, skipping, undo and find jump straight to their result, and the
  popover they open appears without animation. Continuous updates, such as progress, the playhead and the time left,
  change without animation too.
- With Reduce Motion on, nothing moves that is not needed to follow: the wipe, the drawn ticks and the words to check
  appearing stand still.
- No layout shift between states: reserve the space a state needs, keep a placeholder at opacity 0, use monospaced
  digits, and give readouts that change, such as the player's time and speed, a fixed width.

## Accessibility

- Every window reads in light and dark. Text and speaker names reach 4.5:1 against their background. Secondary text,
  such as the margin's times, uses the system's secondary label colour, never a fainter one. The marks (the amber wave
  and dots, the graphite dots) reach 3:1.
- Icon-only buttons have `.help` and an accessibility label naming the action.
- Colour is never the only signal: the kinds of mark differ by their line as well as their ink, a popover names its
  kind, and a step's state shows by its checkmark, cross or progress indicator.

## Screenshots

Before calling UI work done, look at every window it changed, in light and dark and in English and German, and at
each state it touches. Keep the screenshots outside the repository.

1. Copy a fixture from `app/TranscribeKit/Tests/TranscribeKitTests/Fixtures` to a scratch folder and open the copy,
   never the original, since fixtures stay as they are: `open -a <Rigo.app> <copy>`.
2. For progress states, make a synthetic German interview as `TranscribeUITests.speak()` does: alternating turns
   from `say -v Anna -o 0.wav --file-format=WAVE --data-format=LEI16@16000 "…"` and the same with
   `-v "Reed (German (Germany))"`, joined into one file (`ffmpeg -i 0.wav -i 1.wav -filter_complex
   concat=n=2:v=0:a=1 interview.wav`) and long enough for each step to stay on screen. Add it with Add Recording…
   (⇧⌘I).
3. Find the window's ID:

   ```bash
   swift -e 'import CoreGraphics
   for w in CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String: Any]]
   where w["kCGWindowOwnerName"] as? String == "Rigo" { print(w["kCGWindowNumber"]!, w["kCGWindowName"] ?? "") }'
   ```

4. Switch the appearance with
   `osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'` (`false`
   for light), wait a second, and capture the window with `screencapture -o -l <id> <name>.png`.
5. For German, quit Rigo and open it with `open -a <Rigo.app> <copy> --args -AppleLanguages '(de)'`.
6. For a transition, take stills at about 5 per second while it runs, in a loop of
   `screencapture -o -x -t jpg -l <id> <n>.jpg`, and look at them in order for jumps, flashes and text that moves.

## Review checklist

For a change to the windows, check each affected window in light and dark, English and German:

1. Words follow the Glossary, in both languages and in `Guide.md`.
2. Numbers follow the Number forms and come from Foundation.
3. Title Case and sentence case are where Copy puts them; German has no Title Case and a no-break space before "…".
4. No text beyond what Copy allows: no explainer sublines, no repeated labels, no reassurance.
5. One label says one thing: no "·" between facts, and no comma or slash standing in for it.
6. Colours come from `Palette` or the system, spacing from `Space`, type from the text styles.
7. Text and marks meet the contrast targets in Accessibility, in light and dark.
8. Nothing shifts between states: rows, lines and readouts keep their size.
9. No fake data: no placeholder waveform, no percent or time left before there is one.
10. Icon-only buttons have `.help` and an accessibility label.
11. Every shortcut has a menu item, and an action has one name everywhere.
12. English and German are in sync in `Localizable.xcstrings`.
13. `./check` passes, ast-grep included, and the Screenshots were looked at.

## Enforcement

`./check` runs `ast-grep scan --error` over `rules/`, so a design rule's hit fails the check like any other. The design
rules are `title-case` (Title Case on buttons, menus, menu items, pop-up items and toolbar labels), `spacing-scale`
(padding and stack spacing from `Space`), `palette-colors` (literal colours and shadows only in `Palette`),
`fixed-font-size` (fixed sizes only in `Style` and written files), `icon-only-button-help` (`.help` on icon-only
buttons) and `no-dot-separator` (no "·" in a string). Each rule's message says what to do instead, and `rule-tests/` holds its examples. An exception says why in a
comment and has `// ast-grep-ignore: <rule>` on the line above it. What the rules cannot see, such as the Glossary, the
Number forms and layout shift, is up to the reviewer, with the checklist above.
