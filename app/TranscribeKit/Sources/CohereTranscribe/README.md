# Cohere Transcribe in MLX

The model code of [soniqo/speech-swift](https://github.com/soniqo/speech-swift)'s `CohereTranscribeASR`
(Apache License 2.0, `LICENSE`), at commit 7f382bb (v0.0.29). Parts of it are adapted from
[mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) (MIT License, `LICENSE-mlx-audio-swift`).

`Encoder.swift`, `Decoder.swift` and `WeightLoading.swift` are unchanged. `AudioFrontend.swift` and
`Configuration.swift` lose what needed speech-swift's other modules or was not used. `Model.swift` transcribes one
clip at a time and returns the words with their probabilities, queues each decoding step on the GPU before reading
the token before it, and loads from a directory only. `Tokenizer.swift`
reads `tokenizer.model` itself and decodes into words.
