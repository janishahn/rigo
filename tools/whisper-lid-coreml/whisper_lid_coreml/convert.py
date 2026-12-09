"""Writes Whisper base's language detection as two compiled Core ML models: `DIR/whisper-base-features.mlmodelc`
(fp32, for the CPU) and `DIR/whisper-base-language.mlmodelc` (fp16, for the Neural Engine).

  uv run convert --out DIR [--compress]
"""

import argparse
import shutil
import tempfile
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto
import numpy as np
import torch

from whisper_lid_coreml import model as M

FEATURES = "whisper-base-features.mlmodelc"
LANGUAGE = "whisper-base-language.mlmodelc"
# --compress: each weight as 8-bit indices into its own 256-value table (k-means), as in cohere-coreml.
PALETTE = cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode="kmeans", nbits=8, weight_threshold=10_000))


def convert(net, example, input_name, input_dtype, output_name, precision):
    with torch.inference_mode():
        traced = torch.jit.trace(net, example)
    return ct.convert(
        traced,
        inputs=[ct.TensorType(input_name, shape=example.shape, dtype=input_dtype)],
        outputs=[ct.TensorType(output_name, dtype=np.float16)],
        compute_precision=precision,
        minimum_deployment_target=ct.target.macOS15,
        convert_to="mlprogram",
        skip_model_load=True,
    )


def write(ml, destination):
    shutil.rmtree(destination, ignore_errors=True)
    with tempfile.TemporaryDirectory() as scratch:
        package = Path(scratch) / "model.mlpackage"
        ml.save(str(package))
        # coremltools writes the specification's maps in no fixed order; sorted, the files are the same on every run.
        spec_file = package / "Data/com.apple.CoreML/model.mlmodel"
        spec = ct.proto.Model_pb2.Model.FromString(spec_file.read_bytes())
        spec_file.write_bytes(spec.SerializeToString(deterministic=True))
        ct.utils.compile_model(str(package), str(destination))
    print(destination)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--compress", action="store_true", help="the language model's weights as 8-bit palettes")
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    features, detector = M.build()
    ml = convert(features, torch.zeros(1, M.SAMPLES), "audio", np.float32, "features", ct.precision.FLOAT32)
    ml.user_defined_metadata.clear()  # holds the conversion date
    write(ml, a.out / FEATURES)
    ml = convert(
        detector, torch.zeros(1, 80, M.FRAMES), "features", np.float16, "language_logprobs", ct.precision.FLOAT16
    )
    if a.compress:
        ml = cto.palettize_weights(ml, PALETTE)
    ml.user_defined_metadata.clear()
    ml.user_defined_metadata["languages"] = " ".join(M.CODES)  # the output's order
    write(ml, a.out / LANGUAGE)
