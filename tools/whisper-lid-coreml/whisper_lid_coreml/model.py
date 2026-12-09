"""Whisper base's language detection in plain torch, as two models: `Features`, 30 s of 16 kHz audio to the log-mel
features, and `LanguageDetector`, those features to the log-probabilities of Whisper's 99 language tokens, from the
encoder and the decoder's first step after `<|startoftranscript|>`. The features stay fp32: in fp16 on the Neural
Engine they drift enough to flip a German window to 0.39 German."""

import torch
import torch.nn.functional as F
from torch import nn
from transformers import WhisperFeatureExtractor, WhisperForConditionalGeneration, WhisperTokenizer
from transformers.models.whisper.tokenization_whisper import LANGUAGES

REPO = "openai/whisper-base"
REVISION = "e37978b90ca9030d5170a5c07aadb050351a65bb"
SAMPLES = 480_000
FFT = 400
HOP = 160
FRAMES = 3000
CODES = list(LANGUAGES)[:99]  # the language tokens base was trained with, in token order


def load():
    return (
        WhisperFeatureExtractor.from_pretrained(REPO, revision=REVISION),
        WhisperTokenizer.from_pretrained(REPO, revision=REVISION),
        WhisperForConditionalGeneration.from_pretrained(REPO, revision=REVISION).eval(),
    )


def attend(attention, heads, query, memory):
    """One query token over the encoder's frames; shapes are constants, as Core ML needs."""
    q = attention.q_proj(query).reshape(1, heads, 1, -1) * attention.scaling
    k = attention.k_proj(memory).reshape(1, -1, heads, attention.head_dim).transpose(1, 2)
    v = attention.v_proj(memory).reshape(1, -1, heads, attention.head_dim).transpose(1, 2)
    weights = (q @ k.transpose(-1, -2)).softmax(-1)
    return attention.out_proj((weights @ v).reshape(1, 1, -1))


class Features(nn.Module):
    """WhisperFeatureExtractor's log-mel spectrogram (centered STFT, reflect padding, the last frame dropped)."""

    def __init__(self, extractor):
        super().__init__()
        n = torch.arange(FFT, dtype=torch.float64)
        k = torch.arange(FFT // 2 + 1, dtype=torch.float64)[:, None]
        window = torch.hann_window(FFT, dtype=torch.float64)
        angle = 2 * torch.pi * k * n / FFT
        # The STFT as a strided convolution: rows are window × cos, then window × −sin, per frequency bin.
        self.register_buffer("dft", torch.cat([window * angle.cos(), -window * angle.sin()]).float()[:, None, :])
        self.register_buffer("mel", torch.from_numpy(extractor.mel_filters).float().T.contiguous())

    def forward(self, audio):
        x = F.pad(audio[:, None, :], (FFT // 2, FFT // 2), mode="reflect")
        spectrum = F.conv1d(x, self.dft, stride=HOP)[:, :, :FRAMES]
        bins = FFT // 2 + 1
        power = spectrum[:, :bins] ** 2 + spectrum[:, bins:] ** 2
        log_spec = torch.clamp(self.mel @ power, min=1e-10).log10()
        log_spec = torch.maximum(log_spec, log_spec.amax(dim=(1, 2), keepdim=True) - 8.0)
        return (log_spec + 4.0) / 4.0


class LanguageDetector(nn.Module):
    def __init__(self, tokenizer, whisper):
        super().__init__()
        self.encoder = whisper.model.encoder
        decoder = whisper.model.decoder
        self.layers, self.norm = decoder.layers, decoder.layer_norm
        self.heads = whisper.config.decoder_attention_heads
        sot = tokenizer.convert_tokens_to_ids("<|startoftranscript|>")
        ids = tokenizer.convert_tokens_to_ids([f"<|{c}|>" for c in CODES])
        embedding = decoder.embed_tokens.weight.detach()
        self.register_buffer("start", (embedding[sot] + decoder.embed_positions.weight[0].detach())[None, None])
        self.register_buffer("languages", embedding[ids].clone())

    def forward(self, features):
        memory = self.encoder(features).last_hidden_state
        h = self.start
        for layer in self.layers:
            # One token attends only to itself: self-attention gives its value projection.
            h = h + layer.self_attn.out_proj(layer.self_attn.v_proj(layer.self_attn_layer_norm(h)))
            h = h + attend(layer.encoder_attn, self.heads, layer.encoder_attn_layer_norm(h), memory)
            h = h + layer.fc2(layer.activation_fn(layer.fc1(layer.final_layer_norm(h))))
        logits = self.norm(h)[:, 0] @ self.languages.T
        return logits.log_softmax(-1)


def build():
    extractor, tokenizer, whisper = load()
    return Features(extractor).eval(), LanguageDetector(tokenizer, whisper).eval()
