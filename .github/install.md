Rigo needs a Mac with Apple Silicon and macOS 26 or later. Unzip `Rigo.zip`, move the Rigo app from the folder it unpacks to into the Applications folder, and open it. macOS refuses the first time, because Rigo is not signed by a registered Apple developer: open System Settings › Privacy & Security and choose Open Anyway next to the message about Rigo.

The first transcription downloads the speech models, about 2.6 GB (1.2 GB on a Mac with 8 GB of memory). A recording in a language Cohere Transcribe 2 does not know also downloads Parakeet and its word-checking model, about 670 MB. German transcripts add 580 MB for the cleanup; Settings can switch it off, which deletes its model. The smoothing of German transcripts, off by default in Settings, downloads 5.2 GB the first time it runs.

If you used Transcribe, Rigo's earlier name, Rigo moves its models and settings over when it first starts, and opens your `.transcribe` projects. Delete Transcribe afterwards.

`LICENSE`, `NOTICE` and `THIRD-PARTY-NOTICES.md` in the zip are the licences of Rigo and of the work it builds on.

