# Design

How Rigo's windows look and read: colour, type, spacing, the transcript's page, progress, keyboard, words and numbers.
When a window and a rule here disagree, the window is wrong and changes. What the app does is defined by the code and
its tests (`TESTING.md`); this file defines how it shows it and what it calls it. The Design section of `app/README.md`
gives the idea in a paragraph; this file holds the rules.

## Principles

1. **A typed page with pencil marks.** The transcript is the main thing on screen, set like a typed page on warm paper.
   What the app finds in it is drawn under the words as pencil marks, and the recording is a pencil waveform.
2. **Quiet chrome.** Toolbars, lists and controls use the system's colours, so colour on screen always means something
   in the content: a speaker, or amber for words the recognizer may have wrong.
3. **The interface does not narrate itself.** A label, a value or a mark says what it is. Text that repeats it,
   explains the layout or reassures is left out (Copy).
4. **Decide for the user.** Where a measured decision is right often enough, the app makes it and the user can take it
   back. Every mark, toggle and review step costs attention, so one is added only where the app cannot decide.
5. **Native macOS first.** Standard controls, menus, shortcuts, sheets and popovers come before custom ones. What Rigo
   draws itself (the page, the margin, the marks, the waveform) behaves like the native controls around it: in light
   and dark, by keyboard and with VoiceOver.

## Surfaces and colour

- **Paper.** `Palette.paper`, a warm off-white and a warm near-black in Dark Mode, is behind the transcript and the
  progress screen. The sidebar, sheets, popovers and Settings keep the system's backgrounds.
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
  draws suggestions and words heard differently dotted, uncertain words dashed (SwiftUI draws no wave) and changes
  solid. The coding margin's brackets are graphite (`Palette.bracket`, the secondary label colour), the one under the
  pointer in label ink (`Palette.pointedBracket`), with its words shaded in label ink at 0.08 (`Palette.passageShade`).
  Codes have no colour: colour stays for the speakers and amber.
- **No shadows.** Surfaces are told apart by their background and by separators.
- **The update notice** is the one surface that floats over a window: a 320 pt panel of the regular material with a
  separator border, 16 pt from the bottom trailing corner of the active project window (above the player bar), and
  only there, so it never takes the window's place or the keyboard. The start window, whose bottom holds the recent
  projects, shows it as one line beside Open Project… instead. It names the update, links What’s New and offers Update and
  Relaunch, or shows the download's progress while that runs for it; Close hides it for that version, and Settings ›
  Updates still offers it.
- **Settings** lists its panes in a sidebar, as macOS's own settings do: Transcription, AI Agents and Updates. Each pane
  is a grouped form; a new setting goes into the pane it belongs to, under a section header when the pane has more
  than one group.

## Type

- Interface text uses the macOS text styles. Their sizes are fixed on macOS: `.body` 13 pt, `.headline` 13 bold,
  `.callout` 12, `.subheadline` 11, `.caption` 10, `.title3` 15, `.title2` 17. Choose the style of the size you mean;
  `.system(size:)` is not used for interface text.
- Fixed sizes appear in two places only: the reading page's `Style` in `TranscriptView.swift` (text 16 pt, speaker
  names 13 semibold, paragraph times 11 with monospaced digits, the coding margin's names 11, semibold under the
  pointer, and notes 11 italic, 14 pt apart) and files Rigo writes (the Word export's Arial).
- Weights: regular; semibold for window and section titles, section labels and speaker names; bold only for a word
  inside a sentence that has to stand out. No other weights.
- Every number that changes in place, such as a clock, a percent, the time left or a count, uses `.monospacedDigit()`,
  so the text around it does not move.
- **Word files** are in Arial 11, bold for a speaker's line and a passage's source, italic for a passage's note. The
  coding exports (Passages by Code, Codebook, Table) set their title at 16 pt bold and headings at 14 (a main code, an
  interview) and 12 (a subcode, a main code under an interview) bold. Their words are in the transcripts' language, as
  laughter tags are, not the app's: German where at least half of the project's transcripts are. A passage is cited
  after its interview's title and paragraph, "Zeitzeugin, Abs. 4" ("para. 4" in English, "4–5" over two), numbered as
  Codes numbers them: the turn's number in the transcript's export with Dresing & Pehl's numbers.
  Codes carry their place in the outline ("1.2 Belastung"). A missing value leaves out its line, never a separator or
  label without it.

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

- **Column.** The text is a column 600 pt wide with the speakers' margin to its left and, in a transcript with
  passages, the coding margin to its right, centred in the window, 40 pt below the top and at least 20 pt from the
  sides. The margin widens for a long speaker name.
- **Text.** 16 pt system font in the label colour, lines 26 pt apart; the space under each line is where the marks go.
  A paragraph in the same turn starts 6 pt further down, a new turn 22 pt (`Style.body`).
- **Margin.** At a turn's start, the speaker's name in their colour, right-aligned to the text and cut off when long;
  clicking it renames the speaker and picks their colour. Each paragraph's time, in the secondary label colour with
  monospaced digits, under the name on a turn's first paragraph. Under the pointer a play button appears before the
  time. A pencil stroke 2 pt wide runs down each turn in the speaker's colour at 0.6; the turn playing is at full ink.
- **Marks.** A mark that asks for a check is wavy or dotted and a change is a solid line, so the two differ without
  colour; within each, ink tells the kinds apart, and the popover names the kind:

  | Mark               | Line                        | Ink                          | Means                                        |
  | ------------------ | --------------------------- | ---------------------------- | -------------------------------------------- |
  | Uncertain          | wavy                        | attention amber              | the recognizer may have it wrong             |
  | Heard differently  | dotted                      | attention amber              | Apple's recognizer heard other words         |
  | Suggestion         | dotted                      | graphite (secondary label)   | a dictionary term or a name from the interview fits here |
  | Correction         | pencil line                 | label ink at alpha 0.8       | the user changed these words                 |
  | Smoothing change   | light pencil line           | label ink at alpha 0.16      | the language model reworded these words      |

  A smoothing change of case or punctuation alone has no line. Each word carries at most one mark, in the order
  smoothing change, correction, suggestion, heard differently, uncertain (`Marks.swift`), so underlines never stack. A
  new kind of mark gets a place in that order, and a line or an ink no other kind has. Marks sit 3.5 pt below the baseline.
- **Playhead.** The word being played has a pill behind it in the accent colour at 0.18, 2 pt wider than the word on
  each side, with a 4 pt radius.
- **Place.** When the text rewraps or is rebuilt (the inspector opens, the window resizes, the original transcript is
  shown, smoothing finishes, a speaker is renamed, the coding margin appears or loses its names), the paragraph at the
  top of the view stays there, and the caret and selection stay on their words.

### The coding margin and its popover

- **Brackets.** Each passage is a pencil bracket in the coding margin, 1.5 pt in graphite, from the top of its first
  line to the bottom of its last, with ends 4 pt long towards the names; its upright wobbles a little, as the speakers'
  strokes do. The first lane is 16 pt after the end of the lines, the next 7 pt further out. A passage that shares a
  line with another takes the next free lane; there are four, and the passages of a group beyond them show as
  "+N more". Lanes are worked out per group of passages that share paragraphs, so they stay as they are while the page
  scrolls. Pointing at "+N more" lists its passages as a tooltip, one per line; clicking it opens a popover listing
  them by their codes' names and note, and choosing one selects it and opens its popover.
- **Names.** 6 pt right of the lanes a group uses, the names of a bracket's codes in 11 pt and the secondary label
  colour, on one line cut at the end, the first on the bracket's first baseline: the code's name, and its parent's
  after " · " only where two codes share a name (`Project.label(of:)`); several codes follow one another with ", ".
  Under them the note's first two lines in italic. Names that would cover each other stack downwards, 3 pt apart. A
  passage with a note and no code is a bracket with its note. The margin is up to 200 pt wide with the names, which
  take the room the window has beside both margins and the 600 pt column, from 150 pt down to 100, so a German
  transcript's wider speakers' margin keeps them in a window of common size; with less, the names go and the brackets
  stay, in 44 pt.
- **Pointing and clicking.** Pointing at a bracket or its name shades its words lightly, draws both in full ink, the
  name semibold, and shows each code's path ("Atmosphäre › Isolation") as a tooltip, or a margin note's text. Clicking
  selects the passage and opens its popover there, growing from the click: its codes, each with its path and a button
  that removes it, its note, Add Code…, which opens Code Selection… for the passage, and Remove. The keyboard stays in
  the text, so Code Selection… adds codes to the passage too, and Escape closes the popover. In the original
  transcript, which is read-only, a click shows nothing, and Code Selection… and Note… are off.
- **Code Selection…** opens a popover under the selection's last line, or under the word at the caret, without
  animation; the keyboard goes to its search field. Below the field: Recent, the codes this window gave last (up to
  three), then Codes, every code whose path has the typed text in the order Codes lists them, each with its parents on
  a second line and its number of passages, then New Code “typed text”, a new main code, which is left out while the
  text is empty or a main code has that name. ↑ and ↓ choose, Return codes the selected words, or with nothing selected
  the turn of the caret; a click codes too. Escape empties the search, then closes. A new code is a step of its own in
  the Edit menu, before the coding.
- **Note…** opens the popover of the passage on the selected words, or of the shortest passage at the caret, with the
  note field taking the keyboard; elsewhere it writes a note on the selected words or the caret's turn, a passage
  without a code. Return keeps the note and closes; closing the popover keeps what was typed; an empty note removes it.
- **Questions.** With a guide, a pull-down button at the right of the interview's header lists the guide's questions:
  the number, the question on one line cut at a word, and at the right the time it is asked. A question not asked is
  disabled; while no speaker is the interviewer, a disabled first item says "Set a speaker as Interviewer to match
  questions". Choosing one puts the caret at the start of the paragraph that asks it and scrolls there.

## The table

The Table compares interviews by main code (`CodingTable.swift`).

- **Layout.** One row per interview in the sidebar's order, under its column headings: Interview, the facts, Case
  Summary, then each main code in the codebook's order. Interview and facts stay in place while Case Summary and the
  codes scroll sideways with their headings; a line marks where the pinned columns end. Facts that would take more
  than half the table's width scroll with the codes, so Case Summary and the codes keep at least half. Columns have fixed widths
  (interview 170 pt, fact 110, case summary 200, code 160) and every row is 80 pt, room for a count and three lines of
  summary, so rows keep their height whatever they hold. A heading takes two lines; an interview's name one, cut in
  the middle, as names often differ at their end; both show the whole name as a tooltip.
- **Surface.** The table is on the paper, as its cells are the user's writing; the pane under it keeps the window's
  background. Lines between rows only, in the separator colour.
- **Cells.** A code's cell: how many of the interview's passages have the code or one of its subcodes, in `.subheadline`
  with monospaced digits in the secondary colour, "–" for none; under it the summary's first three lines in
  `.callout`. The case summary shows its first four lines, a fact its value in the secondary colour.
- **Selection.** One cell, chosen by a click or the arrow keys, has a 2 pt border: the accent colour while the table
  has the keyboard, the secondary colour while the summary under it has. Return writes in the cell: a fact's value in
  place (Return saves it, Esc leaves it as it was; clicking a selected fact's cell does the same), a summary in the
  pane; Esc in the summary goes back to the table. A double click on an interview's name opens its transcript.
- **Pane.** Selecting a code's cell or a case summary opens a 240 pt pane under the table, so the table keeps its
  width. For a code: on the left, 380 pt wide, the interview and the code, the number of passages, and each passage
  with "para. 4 · " (or "para. 4–5" over two turns), as Codes cites it, its play button and time on the clock (Pause
  while it plays), its subcodes after " · ", its first three lines with Show All where it has more, and its note in
  italics; a double click or Show in Transcript in its context menu shows it with its words selected. ⌘K pauses the
  passage playing, and plays the one played last again. For a case summary: on the left the interview, its facts on
  one line, and each main code's summary under the code's name, what a case summary is written from. On the right
  the Summary, or the Case Summary, to write. What is typed
  is stored as it is typed; typing in one summary adds to one step of the interview's history until the keyboard
  leaves it or another cell is selected, as typing in a paragraph does.
- **Facts.** New Fact… is in the bar above the table; a fact's heading has Rename Fact… and Delete Fact in its context
  menu. Both name the fact in a popover with Return to confirm, which is off while the name is empty. Deleting is a step Undo takes back, so it asks nothing.
- **Groups.** Group By, in the bar, groups the rows by a fact: a line with the value and the number of interviews,
  values in order and "No Group" last.
- **Empty.** Without codes the Table shows "No Codes" and Show Codes.

## The waveform

The recording is drawn as pencil strokes, one every 3.5 pt, each as high as the recording is loud there. While it is
transcribed, the part done is in full ink and the rest faint. When it is done the strokes take the speakers' colours,
the same as in the margin, wiping in from the left. Ticks below give at most seven times, on the clock. Until the recording has
been read there is no waveform: its place stays empty at its full height, and no placeholder shape stands in for it.

## Codes and the guide

- **Layout.** The codebook is an outline 250 pt wide on the control background, with New Code and the guide's button at
  its foot, New Code as its icon alone (with its name as help) where both names do not fit, as the German ones do not;
  beside it, on paper, the selected code, as its passages are the transcript's words. New Code is a pull-down with a
  primary action: a click makes a main code, whatever is selected, and its menu offers New Code and New Subcode, a
  subcode of the selected code, unavailable while none is, so subcodes are found without the context menu.
- **The outline** is AppKit's, in the source list style, as Finder lists folders: SwiftUI's cannot drop between rows of
  different levels. Each code has its name and, at the trailing edge, its number of passages with monospaced digits:
  passages with the code or one of its subcodes, each once, the number the code's list shows with All Subcodes, Code
  Selection… shows and `rigo code list` gives. A zero is in the tertiary label colour, the one number fainter than
  secondary: it is the absence of passages, so codes in use stand out, as an unavailable menu item is dimmed. On the
  focused selection's accent both are the selected text's colour, the zero fainter, so they keep their contrast.
- **Changing codes.** New Code adds a main code, and New Subcode a subcode of the selected code, as an empty row being
  named; it becomes a code once it has a name, in one undo step, and Esc or an empty name leaves none. While a name is
  typed, Undo undoes the typing. Return, a double-click or Rename renames in place; a name another code under the same
  code has keeps the field open, with a beep. Dragging puts a code between two others, or onto one as its last subcode;
  a drop the project refuses (under itself, beside a code of the same name) is not offered. Delete, the key or the
  context menu, deletes a code without passages, subcodes and summaries in the table at once and otherwise asks, with
  the one line "12 passages lose this code.", "Its subcodes are deleted too, and 12 passages lose them." or "Its
  summaries in the table are deleted too.", or with summaries "12 passages lose this code, and its summaries in the
  table are deleted."; one Undo takes back all of it.
- **The selected code.** Its path in `.callout` secondary ("Atmosphäre ›") over its name in `.title2` semibold; its
  definition as a plain field with the placeholder "Definition", stored when it loses the keyboard or on Return, which
  ends defining; its example on up to two lines, “its text” · interview, para. 42, which opens it in its transcript.
  Then the filters, All Interviews (the interviews with its passages, cut in the middle, and unavailable while there are
  none) and, only when it has subcodes, All Subcodes, No Subcode and each subcode by its path below the code, with "23
  passages in 6 interviews" at the trailing edge.
- **Passages** are grouped under their interview's name, `.callout` semibold and cut in the middle. Each has a margin 72
  pt wide, as the transcript's, with "para. 42", its turn's number in the export numbered for citation (so a quote cites
  what that export shows), "para. 42–43" over two, as the coding export cites it, and a play button with its start on
  the clock, which plays the passage, stops at its end and pauses it while it plays. The text is `.title3`, five lines
  with Show All where there are more; the note under it in italic `.callout` secondary. Only a code with subcodes gives
  each passage a subcode pop-up, 170 pt wide: No Subcode is the code itself, and a subcode chosen replaces the code and
  its other subcodes (Change Codes). A passage with several of the code's subcodes shows all their names, joined and cut
  at the end, with the whole list as help, until the user picks one or No Subcode.
- **Opening.** A double-click, Return or Show in Transcript (context menu) shows the passage in its transcript with its
  words selected, as the Table's Show in Transcript does. Use as Example makes it the code's example, offered for every
  passage listed, one of a subcode's too, so sorting passages into subcodes keeps the example; the example's row offers
  Remove Example. Its undo names are the same. ⌘K plays the selected passage and pauses it, as its play button does.
- **Empty.** "No Codes", with Add Guide… (Edit Guide… once there is one) and New Code as the default button.
- **The guide sheet** (Add Guide… or Edit Guide…) has the pasted text on the left and the questions as Rigo reads them
  on the right: the number in secondary with monospaced digits, a question indented one step (16 pt) for each point in
  its number, and an unnumbered one among numbered ones one step. The empty text shows a short guide in that form as its
  placeholder; tabs and runs of spaces in a line, as a table pasted from Word has, read as one space. Editing keeps the
  questions that stay the same, so Save, as `rigo guide set`, records Change Guide only when one changed. "Make 4 main
  codes from the questions" makes a main code of each top-level question that no main code has as its name or definition
  yet, named and defined by its question for the user to rename; it is on by default in a project without codes, and
  each code is an undo step of its own after Change Guide.
- **Words.** "para. 42" is „Abs. 42“ ("para. 42–43" „Abs. 42–43“); Show in Transcript „Im Transkript zeigen“; Use as
  Example „Als Ankerbeispiel verwenden“ (undo „Verwendung als Ankerbeispiel“); New Subcode „Neuer Subcode“; No Subcode
  „Kein Subcode“.

## Progress, long-running and error states

- **The progress screen** shows the interview's title, its length and file, the waveform, a status line and the list of
  steps. A step that reports how far it is has a pencil ring inked that far; one that cannot tell has a turning circle;
  a finished step a drawn tick; a failed one a red cross. Each step is one line: what the running step reports goes in
  the status line, and a skipped step's reason beside its title, so the steps and the button stay where they are.
- **The status line** joins its parts with " · ": the percent, rounded down so it never says 100 % before the step is
  done, then the time left. The time left appears once a fifth of the step is done, as earlier estimates come out up
  to twice too long.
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
| ⌘R          | Code Selection…                               | Edit             |
| ⇧⌘I         | Add Recording…                                | File             |
| ⇧⌘E         | Export…                                       | File             |
| ⌘K          | Play, Pause (Esc too, in the transcript)      | Playback         |
| ⌘↩          | Play from Caret                               | Playback         |
| ⌘J, ⌘L      | Back 3 Seconds, Forward 3 Seconds             | Playback         |
| ⇧⌘J, ⇧⌘L    | Slower, Faster                                | Playback         |
| ⌃⌘S, ⌃⌘I    | the sidebar and the inspector, from the system's `SidebarCommands` and `InspectorCommands` | View |

- A new shortcut adds its row here and to the Editing list in `app/README.md`. Keys that act on what has the focus, such
  as Return and Tab in a popover or the arrows in a list, are not shortcuts and need no menu item.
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
- one line under a setting for its consequence, such as the download size.

Everything else is left out: sublines that explain a screen, helper text under fields, tooltips on text buttons that
repeat the label, and reassurance. A placeholder is a name or a real example ("Wieczorek"), never an instruction.

- **Case.** Title Case, as the macOS guidelines set it, for buttons, menu items (a toggle in a menu is one), pop-up
  button items, window and toolbar titles, and an empty state's title ("No Transcript Open", as the system's own empty
  states write it); a tooltip that names an action writes it as its menu item does, without the "…". Sentence case for section headers,
  toggle and checkbox labels in forms, captions and body text. An alert's
  title that is a full sentence takes sentence case and a period ("Rigo can’t read “x”."); one that is a fragment takes
  Title Case and no period.
- **German.** German has no Title Case: buttons and menu items keep normal German capitals („Aufnahme hinzufügen …“).
  The user is „du“. "…" follows a no-break space (U+00A0), as macOS writes it: „Exportieren …“, „Wird gesucht …“.
  Quotes are „…“. Undo names are nouns, as macOS composes „%@ widerrufen“: „Umbenennung widerrufen“, „Rücknahme der
  Korrektur widerrufen“. Step names are nouns too: „Transkription“, „Abgleich mit Apples Erkennung“.
- **Punctuation.** Curly quotes and apostrophes (“x”, can’t), the ellipsis character "…" (U+2026), an en dash in ranges
  ("0:04–0:20"), and " · " between the parts of a status line.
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
| mark                               | Markierung                            |                                 | any underline in the transcript |
| word to check; check               | Wort zu prüfen; prüfen                | to review, click to review      | a mark that waits for a decision: uncertain, suggestion, heard differently |
| Review                             | Prüfen                                | Review as a verb                | the inspector's tab that lists marks and smoothing changes |
| Uncertain                          | Unsicher                              | a confidence number             | words the recognizer may have wrong |
| Looks Right                        | Stimmt                                | Confirm                         | says a word to check is right |
| Suggestion: Accept, Dismiss        | Vorschlag: übernehmen, verwerfen      | Replace with “x”                | a dictionary term or a name from the interview offered for the words |
| Heard differently: Replace, Keep   | Anders gehört: Ersetzen, Behalten     | second opinion (in the windows) | Apple's recognizer heard other words; Replace takes them |
| clear match, likely match          | eindeutiger, wahrscheinlicher Treffer | likely (alone)                  | how sure a dictionary match is |
| Correction: Revert                 | Korrektur: zurücknehmen               | wiederherstellen, Zurück zu, Revert to Original | the user's change of words; its undo name is Revert Correction |
| Cleanup                            | Bereinigen; Bereinigung (the step)    |                                 | removing fillers and repetitions, never rewording; the setting is "Remove fillers and repetitions" („Füllwörter und Wiederholungen entfernen“) |
| Smoothing; smoothing change        | Glätten; Glättung                     |                                 | the language model's rewording; the setting is "Smooth the wording with a language model" („Formulierungen mit einem Sprachmodell glätten“) |
| Laughter                           | Lachen                                |                                 | a laughter tag in the text |
| Dictionary; term                   | Wörterbuch; Begriff                   |                                 | an interview's names and words the recognizer gets wrong |
| Stop                               | Stoppen                               |                                 | ends transcribing for now; the rest resumes when the project opens |
| Update and Relaunch                | Aktualisieren und neu starten         | Restart, Install                | replaces Rigo with the new version and opens it again; the setting is "Download updates automatically" („Updates automatisch laden“) |
| What’s New                         | Neuerungen                            | Release Notes                   | the release's page on GitHub, with its changes |
| Cancel                             | Abbrechen                             |                                 | discards what was started |
| Remove                             | Entfernen                             |                                 | takes an interview out of the project |
| Comparing with Apple’s recognizer  | Abgleich mit Apples Erkennung         | Checking words                  | the step where Apple's recognizer listens too |
| Looking for dictionary terms       | Suche nach Wörterbuchbegriffen        | Checking the dictionary         | the step that matches the dictionary; a term's row says "Looking for it…" („Wird gesucht …“) or "Not looked for yet" („Noch nicht gesucht“) |
| Finding speakers, Finding laughter | Personenerkennung, Lacherkennung      | Telling speakers apart          | the steps that tell the speakers apart and find laughter |
| Code                               | Code                                  |                                 | a label for passages; may have subcodes |
| Subcode                            | Subcode                               |                                 | a code under another code; a code under none is a main code |
| Codes                              | Codes                                 |                                 | the project's view of its codes and their passages (sidebar) |
| Passage                            | Textstelle                            |                                 | a stretch of words in one transcript, with zero or more codes and an optional note |
| Note                               | Notiz                                 |                                 | a passage's few words; a passage with a note and no code is a margin note |
| Definition                         | Definition                            |                                 | what a code means |
| Example                            | Ankerbeispiel                         |                                 | a passage chosen to show a code |
| Table                              | Tabelle                               |                                 | the project's view of interviews × main codes |
| Summary                            | Zusammenfassung                       |                                 | the text the user writes in one table cell (one interview, one main code) |
| Case Summary                       | Fallzusammenfassung                   |                                 | the user's text about a whole interview (a column of the table) |
| Fact                               | Merkmal                               |                                 | a per-interview value such as Group or Age; the project defines which facts exist |
| Passages by Code, Codebook         | Textstellen nach Codes, Codebuch      |                                 | the Word exports of every code's passages and of the codes with their definitions and examples; the table's is Table |
| Guide                              | Leitfaden                             |                                 | the interview guide's questions, pasted once per project |
| Questions                          | Fragen                                |                                 | the pop-up listing the guide's questions in an interview |
| Code Selection…                    | Auswahl codieren …                    |                                 | the command that opens the coding popover |
| New Code “x”                       | Neuer Code „x“                        |                                 | the popover's last row |

Pipeline steps never say "check": that word belongs to the words waiting for the user, nor "code", which belongs
to the user's coding.

## Number forms

Numbers are written by Foundation in the user's locale. Never type a number into the string catalog where Foundation can
write it: a typed number follows the app's language while Foundation follows the region, and the two then disagree.

| Form                     | Where                                         | English                        | German                          | API |
| ------------------------ | --------------------------------------------- | ------------------------------ | ------------------------------- | --- |
| Clock                    | anything about one recording: times, lengths, played, ranges | 3:31, 1:01:12, 0:20 played, Play 0:04–0:20 | 3:31, 1:01:12, 0:20 angehört | `Style.clock`: `Duration` `.time`, hours from 1 h, seconds cut off |
| Sum                      | totals over interviews                        | 3 min 32 sec, 1 hr 1 min       | 3 Min. 32 Sek., 1 Std. 1 Min.   | `Duration.UnitsFormatStyle`, `.condensedAbbreviated`, cut off; minutes and seconds below 10 min |
| Time left                | progress                                      | about 45 sec left, about 1 hr 5 min left | noch etwa 45 Sek., noch etwa 1 Std. 5 Min. | `Duration.UnitsFormatStyle`, at most 2 units |
| Percent                  | progress                                      | 43%                            | 43 %                            | `.percent`, no decimals, rounded down |
| Rate                     | playback speed                                | 1×, 1.5×, 0.75×                | 1×, 1,5×, 0,75×                 | `.number.precision(.fractionLength(0...2))` and "×" touching |
| Size                     | downloads, in Settings and progress           | 2.4 GB, 580 MB                 | 2,4 GB, 580 MB                  | `ByteCountFormatter` (`.file`) from one constant per model |

The clock cuts seconds off, as players and exported timestamps do, and is never rounded. Confidence is not shown. The
sidebar's line about an interview is also what `rigo status` prints, and `rigo wait` splits it on " · ": a change to
that line keeps the separator and updates `app/Transcribe/Guide.md`.

## Motion and transitions

- Motion shows where something came from or that a state changed: a popover from its word, the speakers' colours
  wiping into a finished waveform, a tick drawing itself. Nothing moves for decoration.
- Keyboard actions do not animate: stepping with ⌘U, skipping, undo and find jump straight to their result, and the
  popover they open appears without animation. Continuous updates, such as progress, the playhead and the time left,
  change without animation too.
- With Reduce Motion on, nothing moves that is not needed to follow: the wipe, the drawn ticks and the turning circle
  stand still.
- No layout shift between states: reserve the space a state needs, keep a placeholder at opacity 0, use monospaced
  digits, and give readouts that change, such as the player's time and speed, a fixed width.

## Accessibility

- Every window reads in light and dark. Text and speaker names reach 4.5:1 against their background. Secondary text,
  such as the margin's times, uses the system's secondary label colour, never a fainter one. The marks of words to
  check (the amber wave and dots, the graphite dots) reach 3:1; the lines of corrections and smoothing changes are
  lighter, as they record a change and ask for nothing.
- Icon-only buttons have `.help` and an accessibility label naming the action.
- Colour is never the only signal: a mark that asks for a check differs from a change by its line, its popover names
  its kind, and a step's state shows by its tick, cross, ring or circle.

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
5. Colours come from `Palette` or the system, spacing from `Space`, type from the text styles.
6. Text and marks meet the contrast targets in Accessibility, in light and dark.
7. Nothing shifts between states: rows, lines and readouts keep their size.
8. No fake data: no placeholder waveform, no percent or time left before there is one.
9. Icon-only buttons have `.help` and an accessibility label.
10. Every shortcut has a menu item, and an action has one name everywhere.
11. English and German are in sync in `Localizable.xcstrings`.
12. `./check` passes, ast-grep included, and the Screenshots were looked at.

## Enforcement

`./check` runs `ast-grep scan --error` over `rules/`, so a design rule's hit fails the check like any other. The design
rules are `title-case` (Title Case on buttons, menus, menu items, pop-up items and toolbar labels), `spacing-scale`
(padding and stack spacing from `Space`), `palette-colors` (literal colours and shadows only in `Palette`),
`fixed-font-size` (fixed sizes only in `Style` and written files) and `icon-only-button-help` (`.help` on icon-only
buttons). Each rule's message says what to do instead, and `rule-tests/` holds its examples. An exception says why in a
comment and has `// ast-grep-ignore: <rule>` on the line above it. What the rules cannot see, such as the Glossary, the
Number forms and layout shift, is up to the reviewer, with the checklist above.
