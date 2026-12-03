# Agents

For coding agents working in this repository. (`app/Transcribe/Guide.md` is the app's guide for agents that use its
command line, not for working on the code.)

- `app/README.md` describes the app and how to build it; `bench/README.md` the benchmark.
- `app/DESIGN.md` decides how the windows look and read: work on the UI follows it and its review checklist.
- `TESTING.md` says what a change must keep and how it is tested. Run `./check` before committing.
- `main` changes only through squash-merged pull requests: work on a branch, and write the PR title the way commits
  here read, as it becomes the commit on `main`. CI runs `./check` on each pull request, and a pull request merges only
  once it passes: `gh pr merge --auto --squash` merges it then.
- Pull requests don't edit `CHANGELOG.md`; a release writes it from the PR titles (`releasing.md`).
- Use `releasing.md` only when the user asks to prepare or publish a release.
