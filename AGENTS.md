# Agents

For coding agents working in this repository. (`app/Transcribe/Guide.md` is the app's guide for agents that use its
command line, not for working on the code.)

- `app/README.md` describes the app, how to build it and its macOS pitfalls; `bench/README.md` the benchmark and what
  was tried and dropped.
- `app/DESIGN.md` decides how the windows look and read: work on the UI follows it and its review checklist.
- `TESTING.md` says what a change must keep and how it is tested. Run `./check` before committing.
- `main` changes only through squash-merged pull requests: work on a branch, and write the PR title the way commits
  here read, as it becomes the commit on `main`. CI runs `./check` on each pull request, and a pull request merges only
  once it passes: `gh pr merge --auto --squash` merges it then. Merge only when the user asks.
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

## Product

- Rigo is mainly for German one-on-one interviews with some English terms and names. Weigh those above English and
  many-speaker recordings when choosing models and designs.
- Decide for the user where measurements support it, with few settings (`app/DESIGN.md`, Principles).
- Out of scope: integrations with other apps, automatic themes, summaries, quotes or anonymization, search by meaning,
  and live transcripts. Qualitative coding is in scope, done by the user or their own agent, not by a model in Rigo.
- A model change must improve accuracy, speed or memory without making another worse, or the user decides. Keep the
  transcription's peak memory below 5 GB, including what the Neural Engine holds. Prefer our own conversions and
  inference code, checked against the reference model, to community ports.

## This repository is public

- Private recordings, their transcripts and dictionaries, and names or quotes from them stay out of commits, pull
  requests and issues. So do research notes, scratch results and the code of failed experiments.
- Commits and pull requests carry no AI attribution or co-author lines.
- Ask before uploading models or other files anywhere public.
- Gemini 4 Neon writes the copy: docs, model cards, and the text of the windows and the command line. Other models give
  it the facts and have it change only the wording.

## Heavy work on the user's Mac

- Before a long run, estimate its time (audio hours × systems ÷ speed) and tell the user. Start with one or two files per
  condition and add more only where results are close.
- Run timed benchmarks one at a time, with no build, other model or data job beside them. Check the load, swap and
  Low Power Mode first. MLX scripts set `mx.set_cache_limit`.
- Keep at least 20 GB of disk free (`df -h ~`): with little space left, macOS deletes compiled Neural Engine models and
  every launch compiles them again. Keep one experimental model variant at a time. When done with it, delete it, its
  intermediate files and its compiled copies in `~/Library/Caches/<process>/com.apple.e5rt.e5bundlecache`.
- Ask before running the UI tests: they take over the keyboard, and macOS may want the user's password.
