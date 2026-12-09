"""Parity of the encoder models in a folder `convert` wrote with the transformers reference in fp32, on the Neural
Engine as the app runs them, over the checkpoint's own German and English test clips: each clip as a padded window,
and each language's clips joined into one full 35 s window. Fails when an output's cosine similarity with the
reference, over a window's valid frames, falls below its threshold, or its norm strays from the reference's.

  uv run check nano|2b DIR
"""

import argparse
import gc
import re
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import soundfile as sf
import torch
from transformers import AutoFeatureExtractor, AutoModelForSpeechSeq2Seq

from cohere_coreml import model as M

SR = 16000
LANGUAGES = ["de_de", "en_us"]
# Lowest cosine similarity per window. The fp16 encoder diverges from the reference on frames where the reference
# builds massive activations, here mostly in the clips' leading and trailing silence: on these windows the lowest were
# 0.955 (encoder_out, 2B), 0.985 (ctc_logits, Nano) and 0.945 (boundary_logits, 2B), on an M3's Neural Engine.
THRESHOLDS = {"encoder_out": 0.94, "ctc_logits": 0.97, "boundary_logits": 0.92}
# Cosine ignores scale, which a wrong ctc scale changes (16 for the 2B): the outputs' norm stays within 20 % of the
# reference's (measured: 6 %).
MAX_SCALE_ERROR = 0.2


def windows(tag):
    """(name, features (3500, 128), mel mask (3500,)) per window."""
    folder = M.snapshot(tag)
    extractor = AutoFeatureExtractor.from_pretrained(M.REPOS[tag], revision=M.REVISIONS[tag])
    pieces = []
    for language in LANGUAGES:
        clips = sorted((folder / "tests/audio").glob(f"{language}-*.wav"))
        audio = [sf.read(clip, dtype="float32")[0] for clip in clips]
        pieces += [(clip.stem, x) for clip, x in zip(clips, audio)]
        joined = np.concatenate(audio)
        assert len(joined) >= 35 * SR, f"the {language} clips are shorter than a window"
        pieces.append((f"{language} joined", joined[: 35 * SR]))
    out = []
    for name, x in pieces:
        o = extractor([x], sampling_rate=SR, return_tensors="np")
        f, m = o["input_features"][0][: M.FRAMES], o["attention_mask"][0][: M.FRAMES].astype(np.int32)
        pad = M.FRAMES - len(f)
        out.append((name, np.pad(f, ((0, pad), (0, 0))), np.pad(m, (0, pad))))
    return out


@torch.inference_mode()
def reference(tag, wins):
    # The 2B in fp32 doesn't fit in 16 GB: the blocks are held in bf16, the checkpoint's own dtype, so nothing is lost,
    # and each runs in fp32.
    model = AutoModelForSpeechSeq2Seq.from_pretrained(M.REPOS[tag], revision=M.REVISIONS[tag], dtype=torch.bfloat16)
    model.eval()
    model.model.decoder = None
    enc = model.model.encoder
    for m in (enc.subsampler, enc.rotary_emb, enc.out_norm, model.model.multi_modal_projector, model.alignment_head):
        m.float()
    for layer in enc.layers:
        layer.register_forward_pre_hook(lambda mod, args: mod.float() and None)
        layer.register_forward_hook(lambda mod, args, out: mod.to(torch.bfloat16) and None)
    enc.rotary_emb.inv_freq = enc.rotary_emb.compute_default_rope_parameters(enc.config)[0]  # not rounded to bf16
    hc = model.config.alignment_head_config
    layers = [hc.word_timestamp_layer + 1, hc.word_boundary_layer + 1]
    out = {n: [] for n in THRESHOLDS}
    for _, f, m in wins:
        f, m = torch.from_numpy(f)[None], torch.from_numpy(m)[None]
        e = enc(f, attention_mask=m, output_hidden_states=layers)
        logits = model.get_alignment_logits(e, f, m)
        out["encoder_out"].append(model.model.multi_modal_projector(e.last_hidden_state)[0].numpy())
        out["ctc_logits"].append(logits.word_timestamp_logits[0].numpy())
        out["boundary_logits"].append(logits.word_boundary_logits[0].numpy())
    return out


def coreml(tag, folder, wins):
    """The chunks run in order of their first block, each on every window, one chunk loaded at a time."""
    chunks = sorted(
        folder.glob(f"{tag}_*.mlmodelc"), key=lambda p: int((re.search(r"_(\d+)-\d+$", p.stem) or [0, 0])[1])
    )
    assert chunks, f"no {tag} models in {folder}"
    xs = [None] * len(wins)
    out = {}
    for path in chunks:
        ml = ct.models.CompiledMLModel(str(path), compute_units=ct.ComputeUnit.CPU_AND_NE)
        for i, (_, f, m) in enumerate(wins):
            inputs = {"features": f[None].astype(np.float16), "mel_mask": m[None].astype(np.float16)}
            if xs[i] is not None:
                inputs["x"] = xs[i]
            result = ml.predict(inputs)
            xs[i] = result.pop("x_out", None)
            for n, v in result.items():
                out.setdefault(n, []).append(v[0].astype(np.float32))
        del ml
    out["ctc_logits"] = [v * M.CTC_SCALE[tag] for v in out["ctc_logits"]]
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("model", choices=sorted(M.REPOS))
    p.add_argument("folder", type=Path)
    a = p.parse_args()
    wins = windows(a.model)
    ref = reference(a.model, wins)
    gc.collect()
    got = coreml(a.model, a.folder, wins)
    failures = []
    print(
        f"{'window':28s} {'frames':>6s}" + "".join(f"{n:>24s}" for n in THRESHOLDS) + "    (cosine, norm / reference's)"
    )
    for i, (name, _, mask) in enumerate(wins):
        valid = mask.astype(bool)
        cells = []
        for n, threshold in THRESHOLDS.items():
            v = valid if len(ref[n][i]) == M.FRAMES else valid[::8]
            x, y = got[n][i][v].ravel().astype(np.float64), ref[n][i][v].ravel().astype(np.float64)
            cos = x @ y / (np.linalg.norm(x) * np.linalg.norm(y))
            ratio = np.linalg.norm(x) / np.linalg.norm(y)
            cells.append(f"{cos:15.6f} {ratio:8.4f}")
            if not (cos >= threshold and abs(ratio - 1) <= MAX_SCALE_ERROR):
                failures.append(f"{name}: {n} cosine {cos:.6f} (threshold {threshold}), norm ratio {ratio:.4f}")
        print(f"{name:28s} {int(valid.sum()):6d}" + "".join(cells))
    print("\n".join(failures + ["FAIL" if failures else "PASS"]))
    sys.exit(1 if failures else 0)
