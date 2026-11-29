# Agents

For coding agents working in this repository. (`app/Transcribe/Guide.md` is the app's guide for agents that use its
command line, not for working on the code.)

- `app/README.md` describes the app and how to build it; `bench/README.md` the benchmark.
- `TESTING.md` says what a change must keep and how it is tested. Run `./check` before committing; a bug fix comes
  with a test that fails without it.
- Run device builds with `-allowProvisioningUpdates` only while the Mac is unlocked. On a locked Mac, Xcode drops the
  signed-in Apple ID, so build from a cached profile instead.
