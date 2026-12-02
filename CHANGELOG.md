# Changelog

The changes in each release of Rigo that people using it notice, one line per entry, as release notes are
taken from it. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- German transcripts can be smoothed for reading by Gemma 4, a language model on the Mac (5.2 GB, downloaded once): after each transcription with "Smooth transcripts for reading" in Settings, off by default, or with Smooth above the transcript. Each change can be taken back on its own, a change that may alter what was said is held back, and the recognized words, your corrections and "Show original transcript" stay as they are. `rigo smooth` and `rigo review list --kind smoothing` do the same from the command line.

### Changed
- 18 interface strings in English and German read plainer, among them the Settings descriptions, the agent command's row, the messages on quitting and stopping, and the errors.
- While the speech models download, the line under Downloading speech models that said each model downloads only once is gone.
- The cleanup no longer moves a left-out tag's "?" onto the sentence before it, or a sentence's end onto a word such as "und" or "weil"; it keeps the words that carry the end instead.
- With Cohere on, a passage transcribed again no longer starts with a capital or ends a sentence in the middle of one.
- Fewer words land with the wrong speaker: the first or last word of a sentence no longer splits off into the other speaker's paragraph, and a short reply keeps its own speaker.
- A sentence no longer ends where Parakeet's 15-second window of the recording ends while the speaker goes on in lowercase.

## [0.1] - 2026-12-01

The first public release.

[Unreleased]: https://github.com/janishahn/rigo/compare/v0.1...HEAD
[0.1]: https://github.com/janishahn/rigo/releases/tag/v0.1
