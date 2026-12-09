# cohere-coreml

Converts the Cohere Transcribe 2 encoders (`CohereLabs/cohere-transcribe-2.0`, the 2B, and
`CohereLabs/cohere-transcribe-2.0-nano`) and their word timestamp heads to fp16 Core ML for the Neural Engine, and
writes the remaining files that the app's `CohereTranscribe2` engine loads. The app downloads the converted files from
Hugging Face; this tool builds them from the upstream checkpoints at pinned commits.

```
uv run convert nano --out DIR     # DIR/nano_fp16.mlmodelc
uv run convert 2b --out DIR       # DIR/2b_c0_0-12.mlmodelc … 2b_c3_36-48.mlmodelc
uv run convert 2b --out DIR --compress   # the same with 8-bit palettized weights
uv run check nano|2b DIR          # parity with the transformers reference; exits 1 on failure
```

Each output folder also receives `decoder.safetensors` (the checkpoint's bfloat16 decoder tensors under their original
names, excluding the encoder projection that the Core ML model holds), `config.json` and `tokenizer.json`. The engine
loads this folder as its `checkpoint`.

On an M3 with 16 GB, Nano converts in 25 s using 4 GB of memory and the 2B in 80 s using 4.5 GB, one chunk at a time.
The tool strips coremltools' metadata (which records the conversion date) and writes the specification with sorted
maps, so on macOS 27.0.1 (26A434) the output is byte-for-byte identical across runs. Another macOS version's Core ML
compiler may still write `model.mil` and `coremldata.bin` differently.

`--boundaries 12 24 36` (the default) sets the blocks where each new 2B chunk starts. Because the app's
`Engine.EncoderFiles.twoB` names the chunks it loads, changing the boundaries requires updating it too.

`--compress` stores each weight tensor as 8-bit indices into its own k-means table of 256 fp16 values while keeping
activations in fp16. The Neural Engine keeps the weights in that form: on an M3, the 2B's four chunks hold ~2.2 GB of
wired memory instead of ~4.2 GB and encode a window in ~191 ms instead of ~229 ms, with every operation still on the
Neural Engine. On `de-interviews` and `de-public-sample` it matches fp16 transcripts within noise (WER 5.12 % and
12.13 % against 5.15 % and 12.14 %; 0.4–0.5 % of words differ). Compression converts in 290 s and produces identical
bytes on every run. Smaller formats were measured and rejected: 8-bit linear quantization overflows the word timestamp
logits to inf; 6-bit palettes in groups of 16 channels (1.6 GB) match the transcripts, but `check` fails on one window
at 0.924; and 4-bit palettes (1.1 GB) raise WER by 0.2 points.

## The model

`cohere_coreml/model.py` implements the encoder in plain torch for one static 35 s window. It takes fp16 `features`
(1, 3500, 128) and `mel_mask` (1, 3500) and returns `encoder_out` (1, 438, 1024), already projected for the decoder,
`ctc_logits` (1, 438, labels) from the word timestamp head, and `boundary_logits` (1, 3500, 2) from the word boundary
head. Each 2B chunk after the first takes the previous chunk's `x_out` as `x`; whichever chunk holds a head's block
produces that head's output, and the chunk with the word boundary head also takes `features`.

In fp32 the implementation matches transformers' `cohere_asr_v2` to 1.4e-4 relative error. It departs from the reference
only where fp16 requires it:

- **RMSNorm** (block norms, attention query and key norms, and output norm) divides by max|x| before squaring, because
  the residual stream reaches 860 in Nano and 7052 in the 2B, where x² overflows fp16. The reference epsilon (2.4e-10)
  underflows fp16, so clamping mean(y²) at 1e-5 replaces it; this matters only for all-zero rows.
- **The boundary head's masked GroupNorm** sums over 256 channels × 3500 frames. It scales by max|x| as well, and
  computes its means and valid-frame count in two steps (35 × 100 frames) so no fp16 partial sum grows too large.
- **Masks** all derive from `mel_mask`: the 1750-, 875- and 438-frame masks are strided slices of it (exact, since each
  subsampler stage produces length ceil(L/2)), and attention uses a padding bias of -1e4 instead of -inf.
- **The 2B's word timestamp logits** reach 6.45e4, right at fp16's limit. Its head is therefore scaled by 1/16, and the
  reader multiplies `ctc_logits` by 16 in fp32 before taking the log-softmax. Nano's scale is 1.

The exported models are ML Programs for macOS 15 with fp16 compute, inputs and outputs. A 2B chunk of 24 blocks runs on
the CPU without error, several times slower; 12-block chunks run on the Neural Engine.

## The check

`check` runs the transformers reference in fp32 alongside the folder's models on the Neural Engine
(`cpuAndNeuralEngine`, as the app does) over each checkpoint's German and English test clips (`tests/audio`): each clip
as a padded window, plus each language's clips joined into one full 35 s window. For each output, it prints the cosine
similarity over the window's valid frames and the norm relative to the reference. It fails below 0.94 for
`encoder_out`, 0.97 for `ctc_logits` or 0.92 for `boundary_logits`, or if a norm differs by more than 20 % (catching a
wrong ctc scale). The fp16 encoder diverges from the reference on frames where the reference builds massive activations
(on these clips, mostly in leading and trailing silence), which pulls individual windows down to 0.955, 0.985 and 0.945
on an M3's Neural Engine. Transcribed by the app's engine, the clips produce the words in the checkpoints'
`tests/samples.json`, with word times within 50 ms.

`./check` runs Ruff on this folder using the settings in `pyproject.toml` (shared with `bench`).
