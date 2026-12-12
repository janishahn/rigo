# Testing

How this repository is tested, and what a change must keep. This file decides; `app/README.md` only lists the
commands.

## What must not break

- **Stored data.** The recognized words of a transcript never change after transcription: corrections, speakers,
  laughter and dictionary matches are stored on top of them. They survive editing, undo and redo,
  saving and reopening. Projects, also `.transcribe` ones from before the app was called Rigo, and `.transcript` files
  that earlier versions wrote keep opening as projects.
- **Agents' edits through the command line.** A change at a place that is no longer there (a paragraph that lost or
  gained words, a laugh or mark that went) is refused, never applied somewhere else; a saved change is never lost.
  Addresses name places, not versions: a mark on the same words, or a laugh that moved up in a numbered group, has
  the address of the one before.
- **Export.** Subtitles stay within about 70 characters and 5.5 seconds, apart from the word that crosses the limit;
  a sentence's end ends a subtitle; times run forward.
- **Accuracy.** A change to the recognition, the speakers, the cleanup or the smoothing is measured on the recordings
  it affects while it is made (the benchmark scores the recognition and the speakers), and its pull request says what
  it changed.
- **Privacy.** Nothing goes over the network except the release check and the update's download (`Updater.swift`), and
  the model downloads (FluidAudio, `JudgeFiles.swift`, `ModelFiles.swift`).

## Layers

1. **Static checks**, on every change. The app and the package build with warnings as errors; `./check` also fails
   on a warning in our own files, as Swift keeps concurrency errors that `@preconcurrency` turned into warnings as
   warnings. SwiftLint (`.swiftlint.yml`) keeps force unwraps and `try!` out of loading, saving and exporting, bounds
   complexity and refuses skipped tests. ast-grep (`sgconfig.yml`, `rules/`, with examples in `rule-tests/`) keeps
   the network to the files above, writes of the recognized words out of the edit model and `sleep` out of the UI
   tests, and keeps the windows to `app/DESIGN.md`: Title Case, the spacing scale, colours in `Palette`, text styles,
   help on icon-only buttons, no "·" between facts and no code comments in Swift or Python (`no-comments-swift`,
   `no-comments-py`; only tool directives stay); outside TranscribeKit the compiler refuses to write the recognized words.
   `tools/check_localization.py` checks that every translatable `.xcstrings` entry has a German translation with matching
   placeholders and no stale keys. Ruff checks `bench` and `tools`.
2. **`TranscribeKitTests`** (`swift test` in `app/TranscribeKit`), on every change: the edit model, the stored
   formats, the places agents give and the export, on checked-in fixtures, without models or the app. Seconds.
   - `EditProperties` makes seeded random sequences of corrections, marks, speaker changes, laughs, dictionary terms,
     undo, redo, saving and reopening, and matches added outside the history, the kind of change the dictionary check
     makes. After every step the recognized words are unchanged, each word has one speaker, paragraphs neither overlap
     nor leave gaps, every correction belongs to a paragraph and changes something, no two speakers share a colour as
     long as no more than six were ever made (the palette has six), and every paragraph, mark and laugh address the
     command line reports names what it was read from. Reversing all correction marks, including deletions, restores
     the uncorrected words. Each change does what it says: a speaker change, for one, gives
     the words to the speaker and moves each word only with the recognized word it was written at. Without changes
     outside the history, undo and redo give back the state before and after each step, and undoing everything gives
     back the fixture; with them, undoing everything keeps a term the dictionary check accepted after the last change
     and the laughter heard since. A failure names the seed and the step.
   - `FixedBugs` holds examples of bugs fixed before December 2026, under the commit that fixed each. It takes no
     new ones, and an example goes when the code it guarded does.
   - `Formats` opens every fixture and saves and reopens it unchanged, and Rigo takes over the folder
     Transcribe, its earlier name, kept, and deletes the models it does not use only in its own folder.
   - `CommandLinePlaces` reads paragraph, word, speaker and laugh addresses as `rigo` does, in process.
   - `ExportProperties` checks the subtitles of randomly edited transcripts.
3. **While developing**, by whoever changes the pipeline or the windows: the benchmark's sets the change affects, and
   the UI tests (`TranscribeUITests`, the real pipeline on a synthetic interview). They need the speech models, and
   the UI tests take over the keyboard, so neither CI nor a release runs them again.

## Rules

- **A bug fix adds no test for its one case.** First make the kind of bug impossible where a type, SwiftLint or an
  ast-grep rule can. If the bug breaks something in What must not break, extend the property test that checks it so it
  would have failed, and check that it fails with the fix taken out; add a test only when none checks that yet.
  Otherwise rely on review.
- **Formats.** A change to what is stored adds a file in the format before it to `Tests/TranscribeKitTests/Fixtures`
  and a test that it opens. Fixtures are not changed once checked in, so they stay the files users have.
- **What tests test.** Tests go through what the app and the command line use: `InterviewState.apply` and `undoing`,
  `Project` for reading and saving, `Export`, the `Transcript` places. No mocks; the stand-ins are the spell checker, a
  word list, and in one saving example a file that records being renamed. Code the app needs to test that way moves into
  TranscribeKit, behind a closure where it needs AppKit, as `laterCorrections` takes the spell checker's verdict.
- **UI tests stay few**: about six, for what only the windows do. A new flow extends one of them where it can.
  They wait for what they expect to appear, never for a time.
- **No skipped or focused tests.** No `.disabled`, `withKnownIssue`, `XCTSkip` or filters in the check. A test that
  fails is fixed, or the behaviour it describes is changed on purpose and the test with it.
- **Seeds are fixed.** The property tests run the same seeds every time. To look further, raise
  `EditProperties.seeds` for a run, not in a commit.

## Commands

CI runs `./check` on every pull request and every push to `main`, on GitHub's Xcode 27 runner
(`.github/workflows/ci.yml`); a pull request merges only once it passes. Each push to `main` also builds `Rigo.zip` as
a release would (`.github/workflows/release.yml`).

From the repository's root:

```bash
./check
```

builds the app, the package and the UI tests with warnings as errors and runs SwiftLint, ast-grep, `swift test` and
Ruff, at once: about 20 seconds after a first build, which takes a few minutes. It needs Xcode 26.4 or later (mlx-swift
needs Swift 6.3) with its Metal Toolchain, `brew install swiftlint ast-grep` and `uv`.

The UI tests, from `app/`, take over the keyboard for about two minutes:

```bash
xcodebuild -project Transcribe.xcodeproj -scheme Transcribe -skipPackagePluginValidation test
```

Run the benchmark from `bench/`. Because it keeps existing results, remove `results/*/app` first. `bench-score` then
prints the tables, where the `app` rows must match `nemotron3-offline` in DER on every set that has rows for both, over
the same recordings. `bench-compare` checks the words: `app` must have the same WER as `cohere2-2b`, Cohere Transcribe 2
alone (produced by `cohere2-bench`; see `bench/README.md`). A failed recording leaves a `.log` without a `.json` and is
omitted from the scores, so every `.log` in the `app` and `nemotron3-offline` folders must have a matching `.json`.

```bash
bash -c 'rm -rf results/*/app' && uv run bench-run nemotron3-offline app && uv run bench-score
uv run bench-compare de-interviews app cohere2-2b
```
