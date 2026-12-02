# Releasing Rigo

Releases are manual. Only start this process when the user asks for a release. Publishing a release tells everyone
using Rigo, as the app asks GitHub for the latest release when it starts.

`main` changes only through squash-merged pull requests, so every release goes through its own release PR, and the
tag goes on that PR's merge commit. Do not push release commits to `main` directly.

## Prepare

1. Create the branch `release/X.Y` from the latest `main`. Find the previous tag and review everything since it:
   `git log <previous-tag>..HEAD`.
2. Reconcile those changes with `CHANGELOG.md` `[Unreleased]`: everything people using Rigo notice, such as
   behaviour, the interface's wording, the command line, requirements and downloads; skip internal chores.
3. Choose the next version: raise the second number for a release with new features (0.1 → 0.2), add or raise a third
   for one with fixes only (0.2 → 0.2.1). Set `MARKETING_VERSION` to it in all four places in
   `app/Transcribe.xcodeproj/project.pbxproj`. The tag is `v` followed by exactly this version, and the release
   workflow refuses a tag that differs from the built app's version.
4. Move the Unreleased entries into a dated `## [X.Y] - YYYY-MM-DD` section and leave a new empty `## [Unreleased]`
   section above it. Do not edit past release sections. Update the links at the end of the file so `[Unreleased]`
   compares `vX.Y...HEAD` and `[X.Y]` compares `<previous-tag>...vX.Y`.
5. Run the release gate in `TESTING.md` on a Mac: the UI tests and the benchmark's `app` system. It needs the speech
   models and takes over the keyboard, so CI does not run it. Resolve any failure before tagging.

## Release PR

1. Commit the version and the changelog together as `Release X.Y`. The release PR contains nothing else; fixes and
   features merge in their own PRs first.
2. Push the branch and open a PR against `main` titled `Release X.Y`, and say in its description that the release gate
   passed.
3. Squash-merge the PR once CI passes.

## Publish

1. Create the annotated tag `vX.Y` on the merge commit on `main` (`git tag -a vX.Y -m vX.Y <merge-commit>`) and push
   the tag.
2. The release workflow, which also builds `Rigo.zip` on each push to `main`, builds the app, packs `Rigo.zip` (the app
   with `LICENSE`, `NOTICE` and `THIRD-PARTY-NOTICES.md`) and creates a draft release `vX.Y` with it, its notes taken
   from the changelog's section. If the workflow fails after a fix on `main`, run it again from the Actions tab with the
   tag as input (`gh workflow run release.yml -f tag=vX.Y`), as a tag push runs the workflow as it was at the tagged
   commit.
3. Download `Rigo.zip` from the draft, open the app and check it starts and shows the new version in About Rigo.
4. Above the changelog notes in the draft, add how to install, as in the previous release, updated if the
   requirements or the model downloads changed. Then publish the draft, and confirm that it is marked as the latest
   release.

Do not edit published release notes. Record corrections in the next release.
