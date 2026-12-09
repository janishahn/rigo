"""Writes what the app loads for one model into a folder: the encoder as compiled fp16 Core ML models (one, or one per
chunk of blocks), the decoder's weights as `decoder.safetensors`, and the checkpoint's `config.json` and
`tokenizer.json`.

  uv run convert nano|2b --out DIR [--boundaries B ...] [--compress]
"""

import argparse
import json
import shutil
import tempfile
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto
import numpy as np
import torch
from safetensors import safe_open
from safetensors.torch import save_file

from cohere_coreml import model as M

# Blocks at which a new chunk starts. A 2B chunk of 24 blocks (~2 GB) runs on the CPU instead of the Neural Engine,
# without an error; 12 blocks (~1 GB) run on it.
BOUNDARIES = {"nano": [], "2b": [12, 24, 36]}
DECODER = "transf_decoder._decoder."
# --compress: each weight as 8-bit indices into its own 256-value table (k-means). The Neural Engine keeps them so,
# halving its memory. Tensors of at most 10,000 values (the 2B's subsampler convolutions) stay fp16: coremltools'
# k-means for those needs scikit-learn, and they are a few kB.
PALETTE = cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode="kmeans", nbits=8, weight_threshold=10_000))


def chunk_names(tag, ranges):
    if len(ranges) == 1:
        return [f"{tag}_fp16"]
    return [f"{tag}_c{k}_{s}-{e}" for k, (s, e) in enumerate(ranges)]


def convert_chunk(tag, start, end, destination, compress):
    net = M.build(tag, start, end)
    shapes = {"features": (1, M.FRAMES, 128), "mel_mask": (1, M.FRAMES), "x": (1, M.ENC_FRAMES, net.cfg_hidden)}
    # Tracing records shapes only, so the example's values don't matter.
    example = tuple(torch.ones(shapes[n]) for n in net.input_names)
    with torch.inference_mode():
        traced = torch.jit.trace(net, example)
    ml = ct.convert(
        traced,
        inputs=[ct.TensorType(n, shape=shapes[n], dtype=np.float16) for n in net.input_names],
        outputs=[ct.TensorType(n, dtype=np.float16) for n in net.output_names],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS15,
        convert_to="mlprogram",
        skip_model_load=True,
    )
    if compress:
        ml = cto.palettize_weights(ml, PALETTE)
    ml.user_defined_metadata.clear()  # holds the conversion date
    with tempfile.TemporaryDirectory() as scratch:
        package = Path(scratch) / "model.mlpackage"
        ml.save(str(package))
        del ml, traced, net
        # coremltools writes the specification's maps in no fixed order; sorted, the files are the same on every run.
        spec_file = package / "Data/com.apple.CoreML/model.mlmodel"
        spec = ct.proto.Model_pb2.Model.FromString(spec_file.read_bytes())
        spec_file.write_bytes(spec.SerializeToString(deterministic=True))
        ct.utils.compile_model(str(package), str(destination))
    print(f"{destination.name}: blocks [{start}, {end})", flush=True)


def write_decoder(folder, destination):
    """The decoder's tensors as the checkpoint stores them (bfloat16, its names), without the encoder's projection,
    which the Core ML encoder holds."""
    with safe_open(folder / "model.safetensors", "pt") as f:
        names = [k for k in f.keys() if k.startswith(DECODER) and not k.startswith(DECODER + "encoder_bridge.")]  # noqa: SIM118
        tensors = {k: f.get_tensor(k) for k in names}
        save_file(tensors, destination, metadata=f.metadata())


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("model", choices=sorted(M.REPOS))
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--boundaries", type=int, nargs="*", help="blocks at which a new encoder chunk starts")
    p.add_argument("--compress", action="store_true", help="weights as 8-bit palettes, for half the memory")
    a = p.parse_args()
    folder = M.snapshot(a.model)
    blocks = json.loads((folder / "config.json").read_text())["encoder_config"]["num_hidden_layers"]
    cuts = [0] + (BOUNDARIES[a.model] if a.boundaries is None else a.boundaries) + [blocks]
    assert cuts == sorted(set(cuts)), f"boundaries must rise between 0 and {blocks}"
    ranges = list(zip(cuts, cuts[1:]))
    a.out.mkdir(parents=True, exist_ok=True)
    for old in a.out.glob(f"{a.model}_*.mlmodelc"):  # chunks of other boundaries would be loaded with the new ones
        shutil.rmtree(old)
    for name, (s, e) in zip(chunk_names(a.model, ranges), ranges):
        convert_chunk(a.model, s, e, a.out / f"{name}.mlmodelc", a.compress)
    write_decoder(folder, a.out / "decoder.safetensors")
    for name in ["config.json", "tokenizer.json"]:
        shutil.copyfile(folder / name, a.out / name)
