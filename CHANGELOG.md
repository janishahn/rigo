# Changelog

The changes in each release of Rigo that people using it notice, one line per entry, as release notes are
taken from it. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.3.3] - 2026-12-11

### Fixed
- Malformed or corrupt `.rigo` and `.transcript` files now report a read error instead of crashing when opened.
- Warming up the system spell checker for automatic follow-up corrections no longer blocks the window, and `rigo` waits directly for a project window to open instead of polling.

## [0.3.2] - 2026-12-09

### Changed
- Speech is recognized by Cohere Transcribe 2 (2B on Macs with more than 8 GB of memory, Nano on 8 GB or less) in the 14 languages it knows, with Whisper base detecting the language so Parakeet downloads only for other languages; the dictionary judge scores with whichever model recognized the words, stops candidates at sentence ends and marks clear matches.
- Windows hold their layout under long names and narrow widths and keep their size, Remove asks before deleting and no longer takes Escape, each label carries one fact (no "·" separators), the sidebar shows only a finished recording's length, and the progress screen builds one picture while the speech models download first and alone and the other models download in the background.

### Fixed
- `rigo` help and error messages now use `s24` instead of the removed `u24` as a mark example, and the German Smoothing step reads "Glätten".

## [0.3.1] - 2026-12-07

### Changed
- The transcript underlines only the words that wait for a check: uncertain words, words heard differently and suggestions. Corrections and smoothing changes are no longer underlined; Review lists them under their filters, and they can be reverted there, in the context menu or with undo.
- Review opens on To Check, and a click on a marked word opens its popover. Show Original Transcript, Revert All Corrections and Revert All Smoothing Changes move into Review's ⋯ menu, the count on the toolbar's Review button is gone, and the project overview shows no inspector.
- Each key means one thing in every popover: Return leaves the words as they are (Looks Right, Dismiss, Keep), Tab takes the words offered (Accept, Replace), ⌘↩ plays them and Escape closes the popover. Other keys, Delete included, edit the text.
- Settings is one pane: Transcription, Updates and the command for AI agents.

### Fixed
- Opening the inspector no longer scrambles the transcript for half a second, and opening or closing it or resizing the window ends on the reader's place, also far into a long interview.
- A popover closed by a click elsewhere no longer takes Return, Tab or ⌘↩, and a click on the second line of a marked passage opens its popover when the first line is scrolled away.

## [0.3] - 2026-12-05

### Added
- Rigo updates itself: it downloads a newer release in the background, checks it, and offers Update and Relaunch in a notice in the active window, which replaces the app and opens it again with the projects that were open. "Download updates automatically" in Settings switches the background download off; Update and Relaunch then downloads first.

### Changed
- Settings lists Transcription, AI Agents and Updates in a sidebar.
- Rigo deletes the models it no longer uses: older versions of each model at launch, and Cohere's or the cleanup's when its setting is switched off, in Settings or with `rigo settings set`.

## [0.2] - 2026-12-04

### Changed
- One recording's times read on the clock everywhere, so the sidebar and the player agree ("3:31", "1:01:12", "0:20 played"), and the minute ticks under the waveform too; sums over interviews read "3 min 32 sec" or "1 hr 1 min". `rigo status` reports the sidebar's line in the same form.
- Each thing in the windows has one name in English and German: steps read "Comparing with Apple’s recognizer" and "Looking for dictionary terms", the suggestion's menu item "Accept", buttons and menus use Title Case, German puts a no-break space before "…" and names undo actions and steps with nouns, and lines that only repeated the layout are gone. Words heard differently have their own filter in Review.
- The transcript reads in a narrower column (600 pt), speaker names and times in the margin are darker in light mode, and each kind of mark has its own ink in the transcript and in Review: an amber wave for uncertain words, a dotted grey line for suggestions, a dotted amber line for words heard differently, and a light line for smoothing changes.
- The transcript keeps your place when it rewraps or is rebuilt: on opening the inspector, resizing the window, showing the original transcript, smoothing or renaming a speaker.
- While an interview transcribes, nothing jumps: the waveform and steps stay where they are, the running step's percent and time left sit in the line under the waveform, the sidebar's bar keeps pace with its percent, and no percent says 100 % before its step is done. The Done screen shows only when you watched the transcription finish.

## [0.1.1] - 2026-12-03

### Added
- German transcripts can be smoothed for reading by Gemma 4, a language model on the Mac (5.2 GB, downloaded once): after each transcription with "Smooth the wording with a language model" in Settings, off by default, or with Smooth above the transcript. Each change can be taken back on its own, a change that may alter what was said is held back with the rest of its sentence, and the recognized words, your corrections and "Show original transcript" stay as they are. `rigo smooth` and `rigo review list --kind smoothing` do the same from the command line.

### Changed
- While an interview transcribes, every step shows its progress the same way: the step under way fills a ring with its percent and the time left, downloads add their size, and the sidebar names the step with its percent, which stays in view when the step's name is long.
- 18 interface strings in English and German read plainer, among them the Settings descriptions, the agent command's row, the messages on quitting and stopping, and the errors.
- Each switch in Settings has a title that says what it does and at most one short line on what it costs or risks; the start window and an empty project no longer carry a line about transcribing on the Mac, and About credits Gemma 4.
- While the speech models download, the line under Downloading speech models that said each model downloads only once is gone.
- The cleanup no longer moves a left-out tag's "?" onto the sentence before it, or a sentence's end onto a word such as "und" or "weil"; it keeps the words that carry the end instead.
- With Cohere on, a passage transcribed again no longer starts with a capital or ends a sentence in the middle of one.
- Fewer words land with the wrong speaker: the first or last word of a sentence no longer splits off into the other speaker's paragraph, and a short reply keeps its own speaker.
- A sentence no longer ends where Parakeet's 15-second window of the recording ends while the speaker goes on in lowercase.

## [0.1] - 2026-12-01

The first public release.

[Unreleased]: https://github.com/janishahn/rigo/compare/v0.3.3...HEAD
[0.3.3]: https://github.com/janishahn/rigo/compare/v0.3.2...v0.3.3
[0.3.2]: https://github.com/janishahn/rigo/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/janishahn/rigo/compare/v0.3...v0.3.1
[0.3]: https://github.com/janishahn/rigo/compare/v0.2...v0.3
[0.2]: https://github.com/janishahn/rigo/compare/v0.1.1...v0.2
[0.1.1]: https://github.com/janishahn/rigo/compare/v0.1...v0.1.1
[0.1]: https://github.com/janishahn/rigo/releases/tag/v0.1
