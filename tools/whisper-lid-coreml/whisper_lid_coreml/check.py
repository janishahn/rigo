"""Agreement of the converted models, the features on the CPU and the rest on the Neural Engine as the app runs them, with transformers' Whisper base in fp32,
over 10 s windows of the given recordings (each padded to 30 s, as the app does). Fails when the probability of the reference's most likely language differs by
more than 0.05. (The most likely language may change between near-ties, such as Slovak and Czech at 0.48 each.)

  uv run check DIR RECORDING [RECORDING ...]
"""

import argparse
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import soundfile as sf
import torch
import torchaudio

from whisper_lid_coreml import model as M
from whisper_lid_coreml.convert import FEATURES, LANGUAGE

SR = 16000
WINDOW = 10 * SR
PER_RECORDING = 8
MAX_PROBABILITY_ERROR = 0.05


def windows(path):
    x, sr = sf.read(path, dtype="float32", always_2d=True)
    x = torch.from_numpy(x.mean(1))
    if sr != SR:
        x = torchaudio.functional.resample(x, sr, SR)
    x = x.numpy()
    count = min(PER_RECORDING, max(1, len(x) // WINDOW))
    for i in range(count):
        start = max(0, (len(x) - WINDOW) * (2 * i + 1) // (2 * count))
        out = np.zeros(M.SAMPLES, np.float32)
        piece = x[start : start + WINDOW]
        out[: len(piece)] = piece
        yield f"{Path(path).stem} {start / SR:.0f}s", out


@torch.inference_mode()
def reference(extractor, tokenizer, whisper, audio):
    features = extractor(audio, sampling_rate=SR, return_tensors="pt").input_features
    memory = whisper.model.encoder(features).last_hidden_state
    sot = tokenizer.convert_tokens_to_ids("<|startoftranscript|>")
    h = whisper.model.decoder(input_ids=torch.tensor([[sot]]), encoder_hidden_states=memory).last_hidden_state
    ids = tokenizer.convert_tokens_to_ids([f"<|{c}|>" for c in M.CODES])
    return whisper.proj_out(h)[0, -1, ids].log_softmax(-1).numpy()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("folder", type=Path)
    p.add_argument("recordings", type=Path, nargs="+")
    a = p.parse_args()
    extractor, tokenizer, whisper = M.load()
    features = ct.models.CompiledMLModel(str(a.folder / FEATURES), compute_units=ct.ComputeUnit.CPU_ONLY)
    language = ct.models.CompiledMLModel(str(a.folder / LANGUAGE), compute_units=ct.ComputeUnit.CPU_AND_NE)
    failed, worst = 0, 0.0
    for recording in a.recordings:
        for name, audio in windows(recording):
            want = reference(extractor, tokenizer, whisper, audio)
            f = features.predict({"audio": audio[None]})["features"]
            got = language.predict({"features": f})["language_logprobs"][0].astype(np.float32)
            top = int(want.argmax())
            error = abs(np.exp(got[top]) - np.exp(want[top]))
            worst = max(worst, error)
            bad = error > MAX_PROBABILITY_ERROR
            failed += bad
            print(
                f"{'FAIL ' if bad else ''}{name}: {M.CODES[top]} {np.exp(want[top]):.3f}, "
                f"converted {M.CODES[int(got.argmax())]} {np.exp(got[top]):.3f}"
            )
    print(f"largest probability error {worst:.4f}; {failed} windows failed")
    sys.exit(1 if failed else 0)
