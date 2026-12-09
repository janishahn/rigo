"""Cohere Transcribe 2's encoder, decoder projection and word timestamp heads in plain torch, for a static 35 s window
in fp16 Core ML: fixed shapes, masks from one mel mask by strided slicing, constant RoPE tables, and RMSNorm and
GroupNorm in scale-invariant form (the residual stream reaches |x| ~ 1e3, past fp16 when squared).

Parameter names are transformers' (`cohere_asr_v2`); the checkpoint's are renamed as transformers renames them.
"""

import json
import re
from pathlib import Path

import torch
import torch.nn as nn
import torch.nn.functional as F
from huggingface_hub import snapshot_download
from safetensors import safe_open

FRAMES = 3500
ENC_FRAMES = 438  # ceil(3500 / 8)
MASK_NEG = -1e4

REPOS = {"nano": "CohereLabs/cohere-transcribe-2.0-nano", "2b": "CohereLabs/cohere-transcribe-2.0"}
REVISIONS = {"nano": "5c711e69110b7a9759876fe2e1ad4d831ab7bdc8", "2b": "48365bd792a8542f8a833ee468c261106a9dc80d"}

# The 2B's word timestamp logits reach 6.5e4 on some frames, at fp16's limit: its head is built scaled by 1/16 and
# whoever reads ctc_logits multiplies by CTC_SCALE (in fp32) before the log-softmax.
CTC_SCALE = {"nano": 1.0, "2b": 16.0}


def tmean(x):
    """Mean over the last axis (3500 frames) in two steps, so no fp16 partial sum grows past ~100."""
    return x.unflatten(-1, (35, -1)).mean(-1).mean(-1, keepdim=True)


def safe_rms(x, w):
    """RMSNorm over the last axis, scaled by max|x| first so nothing squares past fp16."""
    m = x.abs().amax(-1, keepdim=True) + 1e-4
    y = x / m
    # mean(y^2) >= ~1/n for any nonzero row (its max is ~1); the clamp only keeps all-zero rows finite
    return y * torch.rsqrt(torch.clamp((y * y).mean(-1, keepdim=True), min=1e-5)) * w


class RMSNorm(nn.Module):
    def __init__(self, n):
        super().__init__()
        self.weight = nn.Parameter(torch.ones(n))

    def forward(self, x):
        return safe_rms(x, self.weight)


class FeedForward(nn.Module):
    def __init__(self, c, i):
        super().__init__()
        self.gate_proj, self.up_proj, self.down_proj = nn.Linear(c, i), nn.Linear(c, i), nn.Linear(i, c)

    def forward(self, x):
        g, u = self.gate_proj(x), self.up_proj(x)
        h = F.silu(g) * u
        return self.down_proj(h)


class Attention(nn.Module):
    def __init__(self, c, heads):
        super().__init__()
        self.h, self.d = heads, c // heads
        self.q_proj, self.k_proj, self.v_proj = (nn.Linear(c, c, bias=False) for _ in range(3))
        self.o_proj = nn.Linear(c, c)
        self.q_norm, self.k_norm = RMSNorm(self.d), RMSNorm(self.d)

    def forward(self, x, cos, sin, attn_bias):
        hd = (self.h, self.d)
        q = self.q_norm(self.q_proj(x).unflatten(-1, hd)).transpose(1, 2)
        k = self.k_norm(self.k_proj(x).unflatten(-1, hd)).transpose(1, 2)
        v = self.v_proj(x).unflatten(-1, hd).transpose(1, 2)
        half = self.d // 2
        q = q * cos + torch.cat([-q[..., half:], q[..., :half]], -1) * sin
        k = k * cos + torch.cat([-k[..., half:], k[..., :half]], -1) * sin
        s = torch.matmul(q * (self.d**-0.5), k.transpose(2, 3))
        p = torch.softmax(s + attn_bias, -1)
        o = torch.matmul(p, v)
        return self.o_proj(o.transpose(1, 2).flatten(2))


class ConvModule(nn.Module):
    def __init__(self, c, k):
        super().__init__()
        self.pointwise_conv1 = nn.Conv1d(c, 2 * c, 1)
        self.depthwise_conv = nn.Conv1d(c, c, k, padding=(k - 1) // 2, groups=c)
        self.norm = nn.BatchNorm1d(c)
        self.pointwise_conv2 = nn.Conv1d(c, c, 1)

    def forward(self, x, frame_mask_c):
        h = self.pointwise_conv1(x.transpose(1, 2))
        a, g = h.chunk(2, dim=1)
        h = a * torch.sigmoid(g) * frame_mask_c  # (b, c, t) * (b, 1, t)
        h = self.norm(self.depthwise_conv(h))
        h = self.pointwise_conv2(F.silu(h))
        return h.transpose(1, 2)


class Block(nn.Module):
    def __init__(self, cfg):
        super().__init__()
        c = cfg["hidden_size"]
        self.feed_forward1 = FeedForward(c, cfg["intermediate_size"])
        self.self_attn = Attention(c, cfg["num_attention_heads"])
        self.conv = ConvModule(c, cfg["conv_kernel_size"])
        self.feed_forward2 = FeedForward(c, cfg["intermediate_size"])
        self.norm_feed_forward1, self.norm_self_att = RMSNorm(c), RMSNorm(c)
        self.norm_conv, self.norm_feed_forward2 = RMSNorm(c), RMSNorm(c)

    def forward(self, x, cos, sin, attn_bias, frame_mask_c):
        x = x + 0.5 * self.feed_forward1(self.norm_feed_forward1(x))
        x = x + self.self_attn(self.norm_self_att(x), cos, sin, attn_bias)
        x = x + self.conv(self.norm_conv(x), frame_mask_c)
        x = x + 0.5 * self.feed_forward2(self.norm_feed_forward2(x))
        return x


class Subsampler(nn.Module):
    def __init__(self, cfg):
        super().__init__()
        ch, mel = cfg["subsampling_conv_channels"], cfg["num_mel_bins"]
        self.layers = nn.ModuleList([
            nn.Conv2d(1, ch, 3, 2, 1), nn.SiLU(),
            nn.Conv2d(ch, ch, 3, 2, 1, groups=ch), nn.Conv2d(ch, ch, 1), nn.SiLU(),
            nn.Conv2d(ch, ch, 3, 2, 1, groups=ch), nn.Conv2d(ch, ch, 1), nn.SiLU(),
        ])  # fmt: skip
        self.linear = nn.Linear(ch * (mel // 8), cfg["hidden_size"])

    def forward(self, feats, masks):
        # masks: mel-frame masks at 1/2, 1/4, 1/8 time resolution, each (b, t)
        h = feats.unsqueeze(1)
        level = 0
        for layer in self.layers:
            h = layer(h)
            if isinstance(layer, nn.Conv2d):
                if layer.stride != (1, 1):
                    level += 1
                h = h * masks[level - 1][:, None, :, None]
        return self.linear(h.transpose(1, 2).flatten(2))


class Encoder(nn.Module):
    """Blocks [start, end) of the encoder; the subsampler only in the first chunk, the output norm only in the last."""

    def __init__(self, cfg, start, end):
        super().__init__()
        n = cfg["num_hidden_layers"]
        if start == 0:
            self.subsampler = Subsampler(cfg)
        # a ModuleDict keyed by block index keeps the checkpoint's names (encoder.layers.<i>.)
        self.layers = nn.ModuleDict({str(i): Block(cfg) for i in range(start, end)})
        if end == n:
            self.out_norm = RMSNorm(cfg["hidden_size"])
        d = cfg["hidden_size"] // cfg["num_attention_heads"]
        inv = 1.0 / (cfg["rope_parameters"]["rope_theta"] ** (torch.arange(0, d, 2, dtype=torch.float) / d))
        freqs = torch.arange(ENC_FRAMES, dtype=torch.float)[:, None] * inv
        emb = torch.cat([freqs, freqs], -1)
        self.register_buffer("cos", emb.cos(), persistent=False)
        self.register_buffer("sin", emb.sin(), persistent=False)


class Projector(nn.Module):
    def __init__(self, enc_c, dec_c):
        super().__init__()
        self.linear = nn.Linear(enc_c, dec_c, bias=False)


class AlignmentProjector(nn.Module):
    def __init__(self, enc_c, mel, hc, sub):
        super().__init__()
        self.encoder_projection = nn.Linear(enc_c, hc)
        self.subframe_embeddings = nn.Parameter(torch.zeros(sub, hc))
        self.mel_projection = nn.Conv1d(mel, hc, 5, padding=2)


class BoundaryBlock(nn.Module):
    def __init__(self, hc, k, dil):
        super().__init__()
        self.norm = nn.GroupNorm(1, hc)  # weights only; the masked form is computed below
        self.conv = nn.Conv1d(hc, hc, k, dilation=dil, padding=dil * (k // 2))
        self.pointwise_conv = nn.Conv1d(hc, hc, 1)

    def forward(self, x, mask, inv_count):
        # Masked GroupNorm(1 group) over (channels, valid frames), scale-invariant: x / max|x| first.
        xm = x * mask
        s = xm.abs().amax(dim=(1, 2), keepdim=True) + 1e-4
        y = xm / s
        mean = tmean(y.mean(1, keepdim=True)) * inv_count  # inv_count = frames / valid
        dev = (y - mean) * mask
        var = tmean((dev * dev).mean(1, keepdim=True)) * inv_count
        h = dev * torch.rsqrt(var + 1e-5 / (s * s)) * self.norm.weight[None, :, None] + self.norm.bias[None, :, None]
        h = h * mask
        h = self.pointwise_conv(F.gelu(self.conv(h)))
        return x + h


class BoundaryHead(nn.Module):
    def __init__(self, hc, k, dils):
        super().__init__()
        self.blocks = nn.ModuleList([BoundaryBlock(hc, k, d) for d in dils])
        self.classifier = nn.Conv1d(hc, 2, 1)


class AlignmentHead(nn.Module):
    def __init__(self, cfg, ts, wb):
        super().__init__()
        e, a = cfg["encoder_config"], cfg["alignment_head_config"]
        self.ts_layer, self.wb_layer = a["word_timestamp_layer"], a["word_boundary_layer"]
        if ts:
            self.word_timestamp_head = nn.ModuleDict(
                {str(self.ts_layer): nn.Conv1d(e["hidden_size"], a["vocab_size"], 1)}
            )
        if wb:
            self.projector = AlignmentProjector(
                e["hidden_size"], e["num_mel_bins"], a["hidden_size"], e["subsampling_factor"]
            )
            self.word_boundary_head = BoundaryHead(a["hidden_size"], a["kernel_size"], a["word_boundary_dilations"])


class CohereEncoder(nn.Module):
    """The encoder's blocks [start, end) with what belongs to them, for a static 35 s window.

    Inputs: features (1, 3500, 128) in the first chunk, else x (1, 438, enc width) from the chunk before; mel_mask
    (1, 3500) float 0/1; features also in the chunk holding the word boundary layer.
    Outputs: x_out for the next chunk, or encoder_out (1, 438, decoder width) in the last; ctc_logits (1, 438, ctc
    vocab) in the chunk holding the word timestamp layer; boundary_logits (1, 3500, 2) in the one holding the word
    boundary layer. With the whole range, one model with all three outputs.
    """

    def __init__(self, cfg, start, end):
        super().__init__()
        e = cfg["encoder_config"]
        a = cfg["alignment_head_config"]
        self.start, self.end, self.first, self.last = start, end, start == 0, end == e["num_hidden_layers"]
        self.has_ts = start <= a["word_timestamp_layer"] < end
        self.has_wb = start <= a["word_boundary_layer"] < end
        self.encoder = Encoder(e, start, end)
        if self.last:
            self.projector = Projector(e["hidden_size"], cfg["decoder_config"]["hidden_size"])
        self.alignment_head = AlignmentHead(cfg, self.has_ts, self.has_wb)
        self.cfg_hidden = e["hidden_size"]
        self.input_names = (["features"] if self.first else ["x"]) + ["mel_mask"]
        if self.has_wb and not self.first:
            self.input_names.append("features")
        self.output_names = ["encoder_out" if self.last else "x_out"]
        self.output_names += (["ctc_logits"] if self.has_ts else []) + (["boundary_logits"] if self.has_wb else [])

    def forward(self, *args):
        inp = dict(zip(self.input_names, args))
        mel_mask = inp["mel_mask"]
        features = inp.get("features")
        m1 = mel_mask[:, ::2]
        m2 = m1[:, ::2]
        m3 = m2[:, ::2]  # (b, 438): valid encoder frames
        enc = self.encoder
        x = enc.subsampler(features * mel_mask[:, :, None], [m1, m2, m3]) if self.first else inp["x"]
        attn_bias = ((1.0 - m3) * MASK_NEG)[:, None, None, :]
        frame_mask_c = m3[:, None, :]
        ah = self.alignment_head
        h_ts = h_wb = None
        for i in range(self.start, self.end):
            x = enc.layers[str(i)](x, enc.cos, enc.sin, attn_bias, frame_mask_c)
            if i == ah.ts_layer:
                h_ts = x
            if i == ah.wb_layer:
                h_wb = x
        outs = [self.projector.linear(enc.out_norm(x)) if self.last else x]
        if self.has_ts:
            outs.append(ah.word_timestamp_head[str(ah.ts_layer)](h_ts.transpose(1, 2)).transpose(1, 2))
        if self.has_wb:
            p = ah.projector
            hp = p.encoder_projection(h_wb)[:, :, None, :] + p.subframe_embeddings  # (b, 438, 8, hc)
            hp = hp.flatten(1, 2)[:, :FRAMES].transpose(1, 2)  # (b, hc, 3500)
            hp = hp + p.mel_projection(features.transpose(1, 2))
            mask_c = mel_mask[:, None, :]
            inv_count = 1.0 / tmean(mask_c)
            for blk in ah.word_boundary_head.blocks:
                hp = blk(hp, mask_c, inv_count)
            outs.append(ah.word_boundary_head.classifier(hp).transpose(1, 2) * mel_mask[:, :, None])
        return tuple(outs)


# Checkpoint (NeMo) names -> transformers names, as transformers' conversion_mapping.py renames them.
RENAMES = [
    (r"^encoder\.pre_encode\.conv\.", "encoder.subsampler.layers."),
    (r"^encoder\.pre_encode\.out\.", "encoder.subsampler.linear."),
    (r"^encoder\.final_norm\.", "encoder.out_norm."),
    (r"\.self_attn\.linear_q\.", ".self_attn.q_proj."),
    (r"\.self_attn\.linear_k\.", ".self_attn.k_proj."),
    (r"\.self_attn\.linear_v\.", ".self_attn.v_proj."),
    (r"\.self_attn\.linear_out\.", ".self_attn.o_proj."),
    (r"\.conv\.batch_norm\.", ".conv.norm."),
    (r"^transf_decoder\._decoder\.encoder_bridge\.", "projector.linear."),
    (r"^aux_ctc\.heads\.(\d+)\.net\.1\.", r"alignment_head.word_timestamp_head.\1."),
    (r"^aux_ctc\.boundary_head\.enc_proj\.", "alignment_head.projector.encoder_projection."),
    (r"^aux_ctc\.boundary_head\.sub$", "alignment_head.projector.subframe_embeddings"),
    (r"^aux_ctc\.boundary_head\.mel_proj\.", "alignment_head.projector.mel_projection."),
    (r"^aux_ctc\.boundary_head\.blocks\.(\d+)\.pw\.", r"alignment_head.word_boundary_head.blocks.\1.pointwise_conv."),
    (r"^aux_ctc\.boundary_head\.blocks\.", "alignment_head.word_boundary_head.blocks."),
    (r"^aux_ctc\.boundary_head\.out\.", "alignment_head.word_boundary_head.classifier."),
]


def snapshot(tag):
    """The checkpoint's folder at the pinned commit, downloaded into the Hugging Face cache if it isn't there."""
    files = ["*.json", "model.safetensors", "tests/audio/de_de-*", "tests/audio/en_us-*"]
    return Path(snapshot_download(REPOS[tag], revision=REVISIONS[tag], allow_patterns=files))


def build(tag, start, end):
    """Blocks [start, end) with their heads, the checkpoint's weights in fp32, the 2B's word timestamp head scaled
    by 1 / CTC_SCALE."""
    folder = snapshot(tag)
    cfg = json.loads((folder / "config.json").read_text())
    model = CohereEncoder(cfg, start, end)
    wanted = set(model.state_dict().keys())
    weights = {}
    with safe_open(folder / "model.safetensors", "pt") as f:
        for k in f.keys():  # noqa: SIM118 (safe_open is not iterable)
            name = k
            for pat, rep in RENAMES:
                name = re.sub(pat, rep, name)
            if name in wanted:
                weights[name] = f.get_tensor(k).float()
    missing, unexpected = model.load_state_dict(weights, strict=False)
    missing = [k for k in missing if not k.endswith("num_batches_tracked")]
    assert not missing and not unexpected, (missing, unexpected)
    if model.has_ts:
        head = model.alignment_head.word_timestamp_head[str(model.alignment_head.ts_layer)]
        with torch.no_grad():
            head.weight /= CTC_SCALE[tag]
            head.bias /= CTC_SCALE[tag]
    return model.eval()
