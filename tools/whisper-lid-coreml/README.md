# whisper-lid-coreml

Converts Whisper base's language detection (`openai/whisper-base`, MIT) to Core ML. The app's `SpokenLanguage` uses it
to check whether Cohere Transcribe 2 knows a recording's language, so Parakeet downloads only for other languages. The
app downloads the converted files from Hugging Face; this tool builds them from the upstream checkpoint at a pinned
commit.

```
uv run convert --out DIR --compress        # DIR/whisper-base-features.mlmodelc, DIR/whisper-base-language.mlmodelc
uv run check DIR RECORDING [RECORDING ...]  # agreement with the transformers reference; exits 1 on failure
```

`whisper-base-features` (0.7 MB) runs in fp32 on the CPU: it takes `audio` (1, 480000), 30 s of 16 kHz samples in
fp32, and outputs `features` (1, 80, 3000), `WhisperFeatureExtractor`'s log-mel spectrogram. `whisper-base-language`
runs in fp16 on the Neural Engine: it takes those features through the encoder and one decoder step after
`<|startoftranscript|>` and outputs `language_logprobs` (1, 99), the log-probabilities of Whisper's 99 language tokens.
Its `languages` metadata lists the 99 codes in output order. With `--compress`, its weights use 8-bit k-means palettes
(as in `cohere-coreml`), shrinking the model from 80 MB to 42 MB. The output files are byte-for-byte identical across
runs.

Feature extraction stays in a separate model because running it in fp16 on the Neural Engine introduces drift (mean
error 0.06, max 0.84) large enough to drop a German window from 0.89 German to 0.39. In fp32 on the CPU, the features
match the extractor to 2e-5.

## Why Whisper base

On 2,422 windows, by each model's most likely language (PyTorch on the CPU, and this conversion on the Neural Engine):

| | FLEURS, 14 Cohere languages | FLEURS German | 79 bench recordings wrong (8 windows of 10 s) | ms per window |
|---|---|---|---|---|
| VoxLingua107 ECAPA | 93.7 % | 164 / 200 | 2 (Luxembourgish) | 62 |
| Whisper tiny | 98.5 % | 199 / 200 | 0 | 76 |
| Whisper base | 99.3 % | 200 / 200 | 0 | 185 |
| this conversion, `--compress` | 99.3 % | 200 / 200 | 0 | 33 (Neural Engine) |

FLEURS covers 1,370 clips across 40 languages. The 79 bench recordings are the benchmark's German and English sets
(Parakeet's earlier transcript-based detection got 0 wrong on them). Mixing two of ten non-speech windows (music,
noise, silence) into three speech windows changed no recording's language for either Whisper model. Silero's language
detector is no longer downloadable.

## The check

`check` runs transformers' Whisper base in fp32 alongside the folder's models as the app runs them (features on the
CPU, the language model on the Neural Engine) over up to eight 10 s windows per recording, padded to 30 s. It fails if
the probability of the reference's most likely language differs by more than 0.05. Across the benchmark's `de-wismut`
set, two other German recordings and 15 synthesized clips in 15 languages, the largest difference was 0.029; one Slovak
clip, which scored 0.48 Slovak and 0.48 Czech in the reference, flipped to Czech.

`./check` runs Ruff on this folder using the settings in `pyproject.toml` (shared with `bench`).
