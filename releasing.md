# Releasing Rigo

Releases are manual. Only start this process when the user asks for a release. Publishing a release tells everyone
using Rigo, as the app asks GitHub for the latest release when it starts. Changes are measured and tested while they
are made (`TESTING.md`) and checked by CI before they merge, so a release benchmarks nothing again: it checks the
build it ships.

## Prepare

1. Write `CHANGELOG.md` `[Unreleased]` from the PR titles since the previous tag
   (`git log --format=%s <previous-tag>..origin/main`): what people using Rigo notice, such as behaviour, the
   interface's wording, the command line, requirements and downloads, one line per entry; skip internal chores, tests
   and docs. Do not edit past release sections.
2. Choose the next version: raise the second number for a release with new features (0.1 → 0.2), add or raise a third
   for one with fixes only (0.2 → 0.2.1).
3. If the requirements or the model downloads changed, update `.github/install.md`, which goes above the changelog
   notes of every release.

## Release

1. Run `./release X.Y`. From the latest `main` it creates `release/X.Y` with the uncommitted changelog and install
   notes, sets `MARKETING_VERSION`, moves `[Unreleased]` into a dated `## [X.Y]` section and updates the links at the
   end of the file, commits `Release X.Y`, and opens the PR, which merges once CI passes.
2. The merge's push to `main` runs the release workflow: it builds the Release app, packs and unpacks `Rigo.zip`
   (the app with `LICENSE`, `NOTICE` and `THIRD-PARTY-NOTICES.md`), checks its signature and runs a headless CLI smoke
   check (`version`, `help`, and `project show` on a fixture) and, as `vX.Y` has no release yet, publishes `vX.Y` as
   the latest release on the merge commit with `.github/install.md` and the changelog's section. If the run fails, fix
   the cause in its own PR or run the workflow again from the Actions tab (`gh workflow run release.yml`); either
   publishes the release from the latest `main`.

Do not edit published release notes. Record corrections in the next release.
