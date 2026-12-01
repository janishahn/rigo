# Third-party notices

Rigo is licensed under the Apache License 2.0 (LICENSE). It includes or builds on the works below, each under its own
licence.

## Code compiled into the app

- FluidAudio (commit 1f2ad03) by the FluidInference Team, Apache License 2.0. Modified by vendor/fluidaudio.patch: it
  hands each window's encoder output to a callback, gives each parallel window its own decoder and joint, lets
  Nemotron 3 stop when cancelled and report progress, averages the channels of stereo audio, retries Core ML
  predictions that fail with a generic error, and leaves out the LuxTTS lexicon. FluidAudio includes:
  - fastcluster, © 2011 Daniel Müllner, © Google Inc., BSD 2-Clause License
  - VBx, Apache License 2.0
  - text frontends ported from Misaki, cutlet, num2kana, ipa-dict and CharsiuG2P (Apache License 2.0, MIT License),
    with UniDic (BSD License)
- MLX Swift 0.31.6, © 2023 ml-explore, MIT License, with MLX (© 2023 Apple Inc., MIT License), MLX C (© 2023
  ml-explore, MIT License), metal-cpp (© Apple Inc., Apache License 2.0), PocketFFT (© 2010–2018 Max-Planck-Society,
  BSD 3-Clause License), JSON for Modern C++ (© 2013–2022 Niels Lohmann, MIT License) and {fmt} (© Victor Zverovich
  and contributors, MIT License).
- Swift Numerics 1.1.1, © Apple Inc. and the Swift Numerics project authors, Apache License 2.0 with Runtime Library
  Exception.
- Cohere Transcribe model code (app/TranscribeKit/Sources/CohereTranscribe), adapted from soniqo/speech-swift (commit
  7f382bb, © 2025 Ivan Digital, Apache License 2.0) and in parts from mlx-audio-swift (© 2025 Prince Canuma, MIT
  License). The changes are described in that folder's README and in each file's header.

## Bundled model weights

- Cleanup adapter (app/TranscribeKit/Sources/TranscribeKit/Cleanup.safetensors), © 2026 Janis Hahn, CC BY-SA 4.0
  (https://creativecommons.org/licenses/by-sa/4.0/): a LoRA adapter and tagging head for mmBERT-small that marks the
  words a clean transcript leaves out. It was trained on public German interview and conversation transcripts from
  - the Wismut-Erbe oral-history interviews, Sächsische Akademie der Wissenschaften zu Leipzig
    (https://wismut.saw-leipzig.de), CC BY-SA;
  - Christian Günther and Nadine Cremer, appendix to "Virtual Reality in Gedenkstätten", Zenodo
    (https://zenodo.org/records/11081324), CC BY 4.0;
  - the Forschergeist podcast, Metaebene Personal Media (https://forschergeist.de), CC BY-SA 4.0.

## Models the app downloads

The app does not include these. It downloads them from their authors' Hugging Face repositories on first use, under
these licences:

- Parakeet Ultra by Moondream (https://huggingface.co/moondream/parakeet-ultra), trained further from NVIDIA Parakeet
  TDT 0.6B v3 (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), CC BY 4.0
  (https://creativecommons.org/licenses/by/4.0/); Core ML conversion by FluidInference
  (https://huggingface.co/FluidInference/parakeet-ultra-coreml), CC BY 4.0. Tokenizer from
  https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3, CC BY 4.0. For the dictionary judge, the app extracts
  some of Parakeet Ultra's tensors and converts them to fp32 on the Mac.
- NVIDIA Nemotron 3 Diarization (https://huggingface.co/nvidia/Nemotron-3-Diarization), OpenMDW License Agreement
  1.1 (https://openmdw.ai/license/1-1/); Core ML conversion by FluidInference
  (https://huggingface.co/FluidInference/nemotron-3-diarization-coreml).
- Cohere Transcribe (03-2026) by Cohere and Cohere Labs (https://huggingface.co/CohereLabs/cohere-transcribe-03-2026),
  Apache License 2.0; 8-bit MLX conversion by Soniqo (https://huggingface.co/aufklarer/Cohere-Transcribe-2B-MLX-8bit),
  Apache License 2.0.
- mmBERT-small by JHU CLSP (https://huggingface.co/jhu-clsp/mmBERT-small), MIT License.

Apple's speech recognizer, sound classifier and language tagger are part of macOS.

## Licence texts

The copy of this file in the app (Rigo.app/Contents/Resources/THIRD-PARTY-NOTICES.md) goes on with the full licence
texts of the code compiled into the app, which app/notices.sh adds from the package checkouts when the app builds.
