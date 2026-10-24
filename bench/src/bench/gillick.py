"""Gillick et al.'s laughter detector (Interspeech 2021, github.com/jrgillick/laughter-detection, MIT), the model
`checkpoints/in_use/resnet_with_augmentation`: a ResNet that gives the probability of laughter in 44 frames (1 s) of
the mel spectrogram of 8 kHz audio, trained on Switchboard phone calls with augmentation. This reimplements the
repository's `segment_laughter.py` up to its low-pass filter."""

import urllib.request

import coremltools as ct
import librosa
import numpy as np
import torch
from scipy.signal import butter, filtfilt
from torch import nn

from bench.run import BENCH

CHECKPOINT = (
    "https://raw.githubusercontent.com/jrgillick/laughter-detection/5d5e0327916959d832d95ffbef5f484efc93d799/"
    "checkpoints/in_use/resnet_with_augmentation/best.pth.tar"
)
MODEL = BENCH / "data" / "models" / "gillick-resnet-with-augmentation.pth.tar"
COREML = MODEL.with_suffix(".mlpackage")
SR, N_FFT, HOP, FRAMES, BATCH = 8000, 2048, 186, 44, 256
# Every 4th window: a window costs 6.6 GFLOP, so every one is 8 times real time on the M3's GPU. After the
# detector's 0.2 Hz low-pass filter, a test interview had 0.3 % more or fewer windows above 0.3 and 0.5.
STRIDE = 4


class Block(nn.Module):
    def __init__(self, inputs, outputs, stride):
        super().__init__()
        self.conv1 = nn.Conv2d(inputs, outputs, 3, stride, 1)
        self.bn1 = nn.BatchNorm2d(outputs)
        self.conv2 = nn.Conv2d(outputs, outputs, 3, 1, 1)
        self.bn2 = nn.BatchNorm2d(outputs)
        self.shortcut = nn.Sequential()
        if stride != 1 or inputs != outputs:
            self.shortcut = nn.Sequential(nn.Conv2d(inputs, outputs, 1, stride, bias=False), nn.BatchNorm2d(outputs))

    def forward(self, x):
        return torch.relu(self.bn2(self.conv2(torch.relu(self.bn1(self.conv1(x))))) + self.shortcut(x))


class ResNet(nn.Module):
    """The repository's ResNetBigger with filter sizes 128, 64, 32, 32."""

    def __init__(self):
        super().__init__()
        self.conv1 = nn.Conv2d(1, 64, 3, 1, 1, bias=False)
        self.bn1 = nn.BatchNorm2d(64)
        self.block1 = nn.Sequential(Block(64, 128, 1), Block(128, 128, 1))
        self.block2 = nn.Sequential(Block(128, 64, 2), Block(64, 64, 1))
        self.block3 = nn.Sequential(Block(64, 32, 2), Block(32, 32, 1))
        self.block4 = nn.Sequential(Block(32, 32, 2), Block(32, 32, 1))
        self.bn2 = nn.BatchNorm1d(128)
        self.linear1 = nn.Linear(128, 32)
        self.bn3 = nn.BatchNorm1d(32)
        self.linear2 = nn.Linear(32, 1)

    def forward(self, x):
        x = self.block4(self.block3(self.block2(self.block1(torch.relu(self.bn1(self.conv1(x)))))))
        x = nn.functional.avg_pool2d(x, 4).flatten(1)
        return torch.sigmoid(self.linear2(torch.relu(self.bn3(self.linear1(self.bn2(x))))))[:, 0]


def features(audio):
    """The detector's input: the mel spectrogram in dB below its loudest frame, (frames, 128). It is computed in
    pieces, which gives the same frames as librosa's centred spectrogram of the whole file without its memory."""
    y, _ = librosa.load(audio, sr=SR)
    y = np.pad(y, N_FFT // 2, mode="reflect")
    frames = 1 + (len(y) - N_FFT) // HOP
    mel = np.concatenate(
        [
            librosa.feature.melspectrogram(
                y=y[f * HOP : min(f + 20000, frames) * HOP - HOP + N_FFT],
                sr=SR,
                n_fft=N_FFT,
                hop_length=HOP,
                center=False,
            )
            for f in range(0, frames, 20000)
        ],
        axis=1,
    )
    return librosa.amplitude_to_db(mel, ref=np.max).T.astype(np.float32)


def coreml_model():
    """The detector in Core ML, converted once: on the GPU it is twice as fast as PyTorch's, on the Neural Engine
    no faster than on the CPU."""
    if not COREML.exists():
        if not MODEL.exists():
            MODEL.parent.mkdir(parents=True, exist_ok=True)
            urllib.request.urlretrieve(CHECKPOINT, MODEL)
        model = ResNet()
        # The checkpoint also holds the training state, with numpy numbers.
        numpy_scalar = (np._core.multiarray.scalar, "numpy.core.multiarray.scalar")
        with torch.serialization.safe_globals([numpy_scalar, np.dtype, type(np.dtype(np.float64))]):
            model.load_state_dict(torch.load(MODEL, map_location="cpu", weights_only=True)["state_dict"])
        shape = (BATCH, 1, FRAMES, 128)
        traced = torch.jit.trace(model.eval(), torch.zeros(shape))
        ct.convert(
            traced,
            inputs=[ct.TensorType(name="x", shape=shape)],
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS15,
        ).save(str(COREML))
    return ct.models.MLModel(str(COREML), compute_units=ct.ComputeUnit.CPU_AND_GPU)


def laughter(audio, stride=STRIDE):
    """[start, end, probability] per window, every `stride` frames: the low-pass filtered probability of laughter in
    the 1 s window, around the window's centre."""
    model = coreml_model()
    windows = np.lib.stride_tricks.sliding_window_view(features(audio), FRAMES, axis=0)[::stride]  # (n, 128, FRAMES)
    probs = []
    for i in range(0, len(windows), BATCH):
        batch = windows[i : i + BATCH].transpose(0, 2, 1)[:, None]
        n = len(batch)
        out = model.predict({"x": np.pad(batch, ((0, BATCH - n), (0, 0), (0, 0), (0, 0)))})
        probs.append(next(iter(out.values())).reshape(-1)[:n])
    probs = filtfilt(*butter(2, 0.01 * stride), np.concatenate(probs))
    step = stride * HOP / SR
    centres = (np.arange(len(probs)) * stride + (FRAMES - 1) / 2) * HOP / SR
    return [[round(c - step / 2, 3), round(c + step / 2, 3), round(float(p), 4)] for c, p in zip(centres, probs)]
