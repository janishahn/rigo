"""Exports the output layer of Parakeet TDT v3's joint for the Swift judge's Neural Engine head:
logits = x · Wᵀ + b for batches of 1024 rows, fp16 in and out, compiled for Core ML. `bench-run` calls it when
the compiled model is missing."""

from pathlib import Path

import coremltools as ct
import mlx.core as mx
import numpy as np
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types
from huggingface_hub import snapshot_download

from bench.run import HEAD_MODEL


def main():
    weights = mx.load(str(Path(snapshot_download("mlx-community/parakeet-tdt-0.6b-v3")) / "model.safetensors"))
    w, b = (np.array(weights[f"joint.joint_net.2.{k}"], dtype=np.float16) for k in ("weight", "bias"))

    @mb.program(
        input_specs=[mb.TensorSpec(shape=(1024, w.shape[1]), dtype=types.fp16)], opset_version=ct.target.macOS15
    )
    def head(x):
        return mb.linear(x=x, weight=w, bias=b, name="logits")

    model = ct.convert(
        head,
        compute_precision=ct.precision.FLOAT16,
        compute_units=ct.ComputeUnit.CPU_AND_NE,
        minimum_deployment_target=ct.target.macOS15,
    )
    package = HEAD_MODEL.with_suffix(".mlpackage")
    package.parent.mkdir(parents=True, exist_ok=True)
    model.save(str(package))
    ct.utils.compile_model(str(package), str(HEAD_MODEL))
    print(f"saved {HEAD_MODEL}")


if __name__ == "__main__":
    main()
