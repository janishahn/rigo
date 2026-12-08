# Agents

For coding agents working in this repository. (`app/Transcribe/Guide.md` is the app's guide for agents that use its
command line, not for working on the code.)

- `app/README.md` describes the app and how to build it; `bench/README.md` the benchmark.
- `app/DESIGN.md` decides how the windows look and read: work on the UI follows it and its review checklist.
- `TESTING.md` says what a change must keep and how it is tested. Run `./check` before committing.
- `main` changes only through squash-merged pull requests: work on a branch, and write the PR title the way commits
  here read, as it becomes the commit on `main`. CI runs `./check` on each pull request, and a pull request merges only
  once it passes: `gh pr merge --auto --squash` merges it then.
- A worktree's Swift builds (`.build` folders: `app/.build` from `./check`, `app/TranscribeKit/.build`,
  `bench/swift/.build`) take gigabytes and rebuild in minutes, so they don't outlive the work. Once a worktree's pull
  request is merged or set to auto-merge, delete them there: `find . -type d -name .build -prune -exec rm -rf {} +`.
  Before the first build in a worktree, do the same in the other worktrees whose branch is gone from GitHub (merged);
  this leaves out the main checkout, whose release `transcribe` the bench scripts use:
  ```sh
  git fetch --prune
  git worktree list --porcelain | awk '/^worktree /{w=$2} /^branch /{print w, $2}' | while read -r w ref; do
      [ "$(git for-each-ref --format='%(upstream:track)' "$ref")" = "[gone]" ] && find "$w" -type d -name .build -prune -exec rm -rf {} +
  done
  ```
  Delete only `.build` folders and never the worktrees: `bench/data/`, `bench/results/` and `vendor/FluidAudio/` are
  ignored by Git too, but nothing rebuilds them.
- Pull requests don't edit `CHANGELOG.md`; a release writes it from the PR titles (`releasing.md`).
- Use `releasing.md` only when the user asks to prepare or publish a release.
