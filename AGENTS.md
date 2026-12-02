# Agents

For coding agents working in this repository. (`app/Transcribe/Guide.md` is the app's guide for agents that use its
command line, not for working on the code.)

- `app/README.md` describes the app and how to build it; `bench/README.md` the benchmark.
- `TESTING.md` says what a change must keep and how it is tested. Run `./check` before committing; a bug fix comes
  with a test that fails without it.
- `main` changes only through squash-merged pull requests: work on a branch, and write the PR title the way commits
  here read, as it becomes the commit on `main`. CI runs `./check` on each pull request.
- Add an entry under `CHANGELOG.md` `[Unreleased]` for changes people using Rigo notice: behaviour, the interface's
  wording, the command line, requirements and downloads. Skip internal chores, tests and docs-only changes.
- Use `releasing.md` only when the user asks to prepare or publish a release.
