# Rigo

Rigo is a macOS app that transcribes interviews on the Mac. Whisper base, cut down to its language detection in our
Core ML conversion (`../tools/whisper-lid-coreml`), detects which language a recording is in. In the 14 languages
[Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) knows, it recognizes the words: the 2B
on Macs with more than 8 GB of memory, Nano on 8 GB or less. Its encoder runs on the Neural Engine in our Core ML conversion
(`../tools/cohere-coreml`) and its decoder runs in MLX on the GPU. In other languages, Parakeet Ultra
([Moondream](https://huggingface.co/moondream/parakeet-ultra)'s further training of NVIDIA Parakeet TDT 0.6B v3 in
FluidInference's Core ML conversion) recognizes the words. NVIDIA Nemotron 3 tells the speakers apart through
[FluidAudio](https://github.com/FluidInference/FluidAudio). Nothing is uploaded. Rigo downloads Whisper and Nemotron once,
then only the recognizer for the detected language. The first transcription needs about 2.6 GB with Cohere 2B,
1.2 GB with Nano, or 910 MB with Parakeet and its word-checking model. German cleanup adds 580 MB. Smoothing
downloads another 5.2 GB the first time you request it. Each comes under its own
licence: Cohere Transcribe 2 under Apache 2.0, Whisper under MIT, Parakeet Ultra under CC BY 4.0, Nemotron 3 under the
OpenMDW License 1.1, mmBERT-small under MIT, and Gemma 4 under Apache 2.0 (`../THIRD-PARTY-NOTICES.md`). The word-checking
model downloads while Parakeet runs. German cleanup can download once recognition finishes. The app keeps its data in
`~/Library/Application Support/Rigo` (except the Nemotron speaker model, which FluidAudio keeps in
`~/Library/Application Support/FluidAudio/Models`); at its first start it takes over the folder and settings of Transcribe, the app's
earlier name. Apart from that, the app only asks GitHub for its latest release when it starts and once a day, and
downloads a newer version to offer it. The channels of a stereo recording are mixed, so that an interview recorded with a
microphone per person, each on its own channel, keeps both voices.

## Projects

A window is a project: a document (`.rigo`, a package; `.transcribe` from before the rename opens too) that the user
saves wherever they keep their research files. `Project.json` holds the interviews with their dictionaries and the
stretches of their recordings that have played, and `Transcripts/<id>.transcript` (JSON) holds each interview's
transcript. Because each interview has its own dictionary, adding a term checks that interview only. A transcript keeps
a bookmark to its recording but does not contain it. It also keeps the recognized words unchanged and stores everything
else on top of them: corrections, speaker names and colours, words given to another speaker, dictionary matches and
laughter.

Recordings added to a project are transcribed one after another, and only one at a time across all projects; a
notification says when one is done while the app is in the background. Closing the window does not stop them. The
window hides until the last recording is done and then closes, or comes back if a recording failed; meanwhile the
start window lists the project with its progress and Stop. A project that was never saved is saved first, since
closing asks whether to keep it. Quitting asks first, and the recordings left wait in the project until it opens
again. A `.transcript` from an earlier version opens as a project with one interview; File > Save As… saves it as a
new project and leaves the `.transcript` as it was.

## Design

The design is a typed page with pencil marks, drawn only where a word waits for a decision: suggestions get a dotted
underline. Corrections and smoothing changes leave the page clean; Review lists them. A stroke down the margin marks
each speaker's turn, and the recording is a pencil waveform coloured by speaker.

## Names used elsewhere

Names that appear more than once in the transcript (tagged by Apple's NaturalLanguage) are judged like dictionary
terms. Where the speech model finds one of them likelier than other words, Rigo suggests the name ("Name used
elsewhere in this interview") without applying it unasked. On the benchmark's 40 hours of conversations and interviews,
it suggests 14 names with Cohere Transcribe 2: 7 improve the text, 3 make it worse and 4 change nothing the benchmark
scores (`bench-thresholds --system app+names`); 9 are in 26 hours of oral history full of place names. Cohere gets
more names right in the first place: with Parakeet Ultra's words and judge it suggested 35 (26 improved the text and 1
made it worse).

## Corrections carried to later words

A word corrected once is corrected further on. When the user replaces a recognized word with one other word and moves
on to another paragraph, the same recognized word later in the interview is replaced too, wherever nobody has changed
it. A note says how many were replaced, and the first ⌘Z takes those back but keeps the
correction. This is meant for words the recognizer made up: words of at least 4 letters that the system spell checker
knows neither in the transcript's language nor in English, corrected to a name or another word it does not know.
Words are compared with their case, apart from the first letter, and each keeps its punctuation. On the benchmark's
oral history (26 hours) this replaces 11 words an hour, 85 % of them rightly and none that was right; the others get
the name in another form ("Zwickau" where "Zwickauer" was said). On the Forschergeist podcasts it replaces 10 an hour,
98 % rightly; on the interview test set 4 an hour, and on the Zenodo interviews and the phone conversations fewer
than 1. Earlier words, the project's other interviews and words the speech model finds likely to be the corrected one (judged
as dictionary terms are) are left alone: replacing those too also changed right words, on the Zenodo interviews more
often than wrong ones.

## Laughter

Laughter is marked as well, so that the mood of an interview can be read and coded later. Apple's sound classifier
(SoundAnalysis) listens for it while the recording is transcribed, a few seconds' work; for transcripts from before,
it listens when their project opens. Each laugh is a tag in the text, in the transcript's language: "(Lachen)"
or "(laughter)" until someone says who laughed, then "(lacht)", "(Anna lacht)", "(beide lachen)". The classifier
hears laughter but cannot tell whose it is, so saying who laughed is left to the user. On the interview test set it
found 5 of the 6 laughs the reference transcripts note, and 3 they do not.

## Cleanup of German transcripts

German transcripts are cleaned up for reading ("Removing fillers", the last step; Settings has a switch for it, on by
default). Fillers, repetitions and sentences started again lose their extra words. Where words went, the next word
starts its sentence with a capital, and a sentence's end moves to the word before, as does a comma before a subordinate
clause ("ist einfach, dass" becomes "ist, dass"). Where the end would move as a "?" or onto a word a sentence rarely
ends on, such as "und", "weil" or "die", the words that carry it stay ("geklappt, weil halt." does not become
"geklappt, weil."). A word tagger does this: mmBERT-small (580 MB, downloaded once) with an adapter fine-tuned for the
task, run on MLX by the app's own code. The adapter (`Cleanup.safetensors`, CC BY-SA 4.0)
was trained on transcripts of the benchmark's public German interviews: Wismut-Erbe, the Zenodo interviews and
Forschergeist. The tagger reads each paragraph once and gives every word the probability that it goes. It adds nothing
and rewords nothing, and it never leaves out a negation, a number in digits, a capitalized word within a sentence (a
noun or name), a modal verb unless a "sagen" near it goes too ("muss ich sagen"), a subject pronoun unless the word
after it goes too ("ich meine") or it ends in punctuation or is said twice ("ich ich"), half of a set phrase ("das
heißt", "wie gesagt"), or words that wait for a check. The recognized words stay under the cleaned text, so playback
still follows it, corrections are made to it, and Compare with Original Transcript in Review shows the recognized words.
On a 28-minute
interview with a transcript cleaned by hand, the tagger leaves out 168 of 3,112 words and brings the WER against that
transcript from 55.4 to 51.2 %; the hand-cleaned transcript also rewords a lot, which the cleanup never does. On an M3
that takes about five seconds. The model downloads with the first German transcript, once its words show the language; other languages are not
cleaned up yet.

## Smoothing of German transcripts

Choose Smooth above a finished German transcript or run `rigo smooth` to reword it for reading. Stopping this
step leaves the existing transcript in place. Gemma 4 E4B, instruction-tuned, in
mlx-community's 4-bit MLX conversion (5.2 GB, downloaded with the first smoothing), runs on the GPU through MLX Swift
LM. Each paragraph without a correction goes to it in pieces of about 120 words, cut after a sentence's end, with the
last 80 words of the paragraph before, and it writes the piece as a clean transcript close to what was said: recognition
errors, punctuation and case fixed, fillers, repetitions and restarts left out, and sentences smoothed where they are
hard to read. The app does not take that text as it is. A piece whose answer is empty, repeats the prompt, runs to its
token limit or has less than half or more than 1.3 times its words keeps its words; quotation marks, dashes and
semicolons the piece did not have are dropped, and the paragraph's first letter keeps its case. The rest is compared
with the cleaned text word by word, and each change is kept on its own, with the recognized words it replaces. A guard
holds back a change that may alter what was said: one that brings in a content word from the paragraph before or one
that is no form of the piece's words, unless it fixes a misrecognized word ("Erskkontakt" as "Erstkontakt": a word not
in wordfreq's German list replaced by a similar one that is), that changes the count of negations, numbers, degree words
or hedges, that changes a word with a capital inside ("KollegInnen", "TikTok"), or that cuts a word to its start
("nachfragen" as "nach"). Changes of words waiting for a check are held back too, and with each change held back the others in its sentence: the model rewrites a sentence as a whole, and half of a rewrite
can say something else.

The smoothed text reads in place of the cleaned one; the recognized words stay under it, corrections are made to it,
and Compare with Original Transcript shows the recognized words. The context menu reverts a rewording.
Review lists applied smoothing under Changes with the text it replaced. You can revert
one or all of them; the command line lists the changes held back too, and applies one. On a 28-minute interview with a
transcript smoothed by hand, the WER against it goes from 51.9 % (cleaned) to 48.3 %. Blind readers found 2.6 to 5
changes of meaning per 1,000 words that the guard let through, so the changes are worth a look where the words
matter. On an M3 it takes about 20 minutes per hour of recording, one piece at a time, and up to 4.9 GB of memory.

## Editing

- Correct the text in place; the breaks between paragraphs stay as they are.
- ⌘U and ⇧⌘U step through the words to check: each is selected, played in context, and offered in a popover; a click
  on a marked word opens it too. In every popover Return leaves the words as they are (Dismiss), Tab puts in the
  words offered (Accept), and any other key, Delete included, edits the text. Review lists pending Suggestions and
  applied Changes. Select a change to play its recording or restore the previous words, even after deleting them.
  The ⋯ menu lets you compare the transcript with the recognized words, revert all corrections or revert all smoothing.
  Each bulk revert can be undone in one step.
- Dictionary shows which terms are waiting, being checked or finished. If a search fails, choose Try Again.
  Locate a missing recording to resume the search. Select a term with results to see them in Review.
- Click a speaker's name in the margin or the header to rename them and pick their colour.
- In an interview of one person, the speaker who asks is called Interviewer and the other Participant ("Befragte
  Person" in German) until they have names. The app assigns these roles only when exactly two speakers have 5 % of the
  words or more and one of them asks 5 questions or more, at least twice as many per word as the other. On the
  benchmark's interviews whose references say who interviews, that gave the right roles in 27 of 30 and none in 3: two
  with three speakers, and a podcast where the guest asks too. Of 31 excerpts of 10 minutes, 14 got roles, all right;
  the rest had too few questions. No conversation got roles, but a talk show with two hosts does,
  with the one who asks more as Interviewer. The Interviewer box in the speaker's popover swaps the roles, or takes
  them away.
- To give words to another speaker, or to a new one, select them and pick the speaker under Speaker of Selection in
  their context menu; with only the caret, Speaker of Paragraph gives the whole paragraph. The paragraphs split and
  join to match, and keep their corrections. The app gives about 0.2 to 0.4 % of the words of the benchmark's
  interviews to the wrong speaker: it follows the speaker model, but within a sentence it changes speaker only where
  the model is clearly sure, so the first or last word of a sentence stays with it, and a short reply that ends its
  sentence ("Ja.") keeps its own speaker.
- A laughter tag moves and deletes as one piece. Its context menu plays it, says who laughed, or removes it; a word's
  context menu adds one after the word.
- Escape or ⌘K plays and pauses (resuming 2 s early, set in the speed menu); ⌘↩ plays from the caret; ⌘J and ⌘L skip
  3 s; ⇧⌘J and ⇧⌘L change the speed; the keyboard's play/pause key works too. ⌥-click a word to play from there. The
  play button by a paragraph's time, shown under the pointer, plays that paragraph.
- The sidebar counts each interview's words left to check. A project opens on the interview shown last, with the
  caret and the playhead where they were and a pencil tick in the margin there; that place is kept in the app's
  settings rather than in the project.
- Find in Project… (⇧⌘F), the field above the sidebar, finds text in all of the project's transcripts as they read,
  ignoring case, and the sidebar lists the places by interview. Choosing one shows it in its transcript while the
  keyboard stays in the list, so ↓ goes on to the next and ⌘↩ plays from it. `rigo search` finds the same.
- If the recording has moved, File > Locate Recording… (or Locate… in the bar) finds it again.

## Export

File > Export… (⇧⌘E) or Export in the toolbar writes the edited transcript with its laughter tags, even while you
compare it with the original.

- Word, plain text: each speaker's name (with the time) above their words.
- Subtitles (.srt): lines of up to about 70 characters and 5.5 seconds.

Timestamps go on every paragraph, on each speaker's turn, or nowhere. Word and plain text can follow the layout of
Dresing & Pehl's (2023) or Kuckartz & Rädiker's (2024) transcription rules. Both put each turn in one paragraph, opened
by I: for the interviewer and B: for the person interviewed; Dresing & Pehl's layout numbers the turns to cite them by,
and Kuckartz & Rädiker's puts the time at the end of each turn. Pauses, stress and unclear words are left for the user
to mark: measured against human transcripts, up to 3 in 4 gaps of 3 s or more between words held speech the recognizer
had missed. With several transcribed interviews, all of them can be exported into a folder at once; existing files are
not overwritten.

## Requirements

- An Apple Silicon Mac with macOS 26 or later
- Xcode 26.4 or later, as mlx-swift needs Swift 6.3, with its Metal Toolchain for MLX:
  `xcodebuild -downloadComponent MetalToolchain`

## Build and run

```bash
open Transcribe.xcodeproj   # Xcode asks once to trust mlx-swift's package plug-in
```

- `TranscribeKit/` is the pipeline, a Swift package. Its `transcribe` command writes a transcript document for a
  recording: `swift run -c release --package-path TranscribeKit transcribe <audio> <out.transcript>`;
  `--cleanup` and `--smooth` add those steps as the app runs them, and `--terms <terms.json>` a
  dictionary.
- FluidAudio comes from the `rigo` branch of [our fork](https://github.com/janishahn/FluidAudio): release 0.17.2 with
  our changes, pinned by commit in `TranscribeKit/Package.swift` and `../bench/swift/Package.swift`. To change it,
  commit on that branch, or rebase the branch onto a newer release, and pin the new commit in both. Tag each pinned
  commit (`v0.17.2-rigo.1`, …): SwiftPM fetches only what a branch or tag reaches, so a rebase would otherwise leave
  older versions of Rigo without theirs.
- `Transcribe/` is the SwiftUI app; the folders, the Xcode project and the package keep the app's old name. Its icon,
  `AppIcon.icon`, is an Icon Composer document drawn by `make-icon.mjs`.
- The Notices build phase (`notices.sh`, its inputs listed in `notices.xcfilelist`) writes the app's
  `THIRD-PARTY-NOTICES.md`: the repository's, followed by the full licence texts of FluidAudio, MLX Swift, MLX Swift
  LM and Swift Numerics, taken from the package checkouts. It expects Xcode's default package
  folder, so build with `xcodebuild build`, not `archive`.
- At its start, the app deletes the models earlier versions downloaded into its folder that it no longer uses.
  Parakeet v3, which versions before Parakeet Ultra had FluidAudio download, stays in FluidAudio's folder, which other
  apps share: if no other app uses it, `~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3` can be
  deleted by hand.
- `Updater.swift` updates the app. A newer release's `Rigo.zip` downloads in the background into
  `~/Library/Caches/io.github.janishahn.Rigo/Update`, unless Settings › Updates turns that off, and is installed only
  once its size, SHA-256 (from GitHub's release), signature, bundle identifier and version check out. A notice in the
  corner of the active window offers it; Update and Relaunch replaces the app in its folder as it quits and opens the
  new version with the projects that were open. As the app downloads the update itself, macOS does not quarantine it.
  The app falls back to the release page when it runs from where macOS translocated it or from a folder it cannot
  write to.

## Pitfalls

What the code works around, and a change can break again:

- Undo and redo change an `NSTextView`'s text without calling `shouldChangeText` or `textDidChange`, so edits are stored
  from `didProcessEditing`.
- TextKit 2 estimates the positions of text it has not laid out and moves the scroll view itself. Lay out up to a place
  before scrolling or anchoring a popover to it, and let only the user's own scrolling stop playback from being
  followed. Test this far into a long transcript, as a short one hides it.
- TextKit 2 does not draw underlines set as rendering attributes. Overriding `writablePasteboardTypes` empties Copy.
- An `NSHostingController` popover needs its `contentSize` before it is shown.
- A change from outside the window marks the document with `updateChangeCount(.changeDone)`. An undo entry added and
  removed for that can leave it unsaved.
- `NSApp.activate()` does nothing while another app is active; `NSWorkspace.openApplication` with `activates` works.
- `FileWrapper(url:)` fails in some agents' sandboxes, so the command line reads projects with plain file calls.
- `AVAudioConverter` keeps only the left channel unless `downmix` is on, and cheaper resampling than mastering quality
  gives more words to the wrong speaker.
- The spell checker rejects names and colloquial words until its word list has loaded, so wait for its completions.
- Menu titles read through accessibility are stale until the menu opens.

## Tests

`TESTING.md` in the repository's root says what the tests protect and the rules for changes. `../check` builds with
warnings as errors and runs SwiftLint, ast-grep, the `TranscribeKitTests` and Ruff, in about 20 seconds. The
`TranscribeKitTests` run without models on checked-in fixtures and cover the edit model, the stored formats, and the
command line's places and subtitles.

After changes to the pipeline or the windows, while developing, two tests run the real pipeline end to end:

- `TranscribeUITests` drives the app's windows with a short synthetic interview, which it records with macOS's German
  voices Anna and Reed when it starts (both must be installed; their licence does not allow publishing a recording). It
  adds the interview to a new project and transcribes it, plays it, renames a speaker,
  corrects and undoes, saves the project, reopens it after quitting the app, plays from an Option-clicked word, copies
  and pastes, locates a missing recording, checks that the dictionary search resumes, and removes a 10-minute version while it transcribes and
  transcribes it again. It also closes a new project's window while it transcribes a 30-minute version: if the project
  is deleted when asked whether to keep it, it stops; if it is saved, the start window shows it until it is done and
  closed; Stop and Quit stop it. On transcripts it writes itself, it corrects a made-up word once and sees it corrected
  further on, gives a word and a paragraph to another speaker, finds a word in the project and goes through its places
  with ↓, and swaps the roles of interviewer and participant. Run it with `xcodebuild -project Transcribe.xcodeproj
  -scheme Transcribe -skipPackagePluginValidation test`; macOS asks once for permission to let the test control the app,
  and the tests take over the keyboard for about two minutes.
- The benchmark's `app` system runs `transcribe` on the conversation and interview sets. Its words must match
  `cohere2-2b` and its DER `nemotron3-offline` on every set where they have results. To check, from `../bench`, remove
  `results/*/app`, generate `cohere2-2b` with `cohere2-bench` (`../bench/README.md`), and run `uv run bench-run
  nemotron3-offline app`; then compare the WER with `uv run bench-compare SET app cohere2-2b` and the DER with `uv run
  bench-score`.
