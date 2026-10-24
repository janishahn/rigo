import json
import sys
from itertools import pairwise

import mlx.core as mx
import mlx_whisper
import soundfile as sf
from mlx_audio.stt import load
from mlx_qwen3_asr import transcribe
from mlx_qwen3_asr.forced_aligner import ForcedAligner, ForcedAlignTextProcessor

from bench import gillick
from bench.interviews import quietest

LANGUAGES = {"de": "German", "en": "English"}
PIECE_S = 30  # Canary and Cohere Transcribe take clips of up to about 40 s


def timed(text, times):
    """Pairs the words of text with aligner times. The aligner skips words without letters or digits."""
    words = [w for w in text.split() if ForcedAlignTextProcessor.clean_token(w)]
    assert len(words) == len(times), (len(words), len(times))
    return [{"text": w, "start": s, "end": e, "conf": None} for w, (s, e) in zip(words, times)]


def whisper(repo, audio, lang):
    result = mlx_whisper.transcribe(
        audio,
        path_or_hf_repo=repo,
        language=lang,
        word_timestamps=True,
        condition_on_previous_text=False,
        hallucination_silence_threshold=2.0,
    )
    words = []
    for w in (w for s in result["segments"] for w in s["words"]):
        # Whisper splits "20.000" into " 20" and ".000"; a word without a leading space continues the last one.
        if words and not w["word"].startswith(" "):
            words[-1] |= {"text": words[-1]["text"] + w["word"].strip(), "end": w["end"]}
        else:
            words.append({"text": w["word"].strip(), "start": w["start"], "end": w["end"], "conf": w["probability"]})
    return words


def qwen3_asr(audio, lang):
    result = transcribe(audio, model="Qwen/Qwen3-ASR-1.7B", language=LANGUAGES[lang], return_timestamps=True)
    # The aligner's words have no hyphens or punctuation, so the words come from the text.
    return timed(result.text, [(s["start"], s["end"]) for s in result.segments])


def in_pieces(repo, generate, audio, lang):
    """Transcribes pieces cut at the quietest point before PIECE_S, then aligns each piece for word times.
    The model is freed before the aligner loads, so the two never take memory at the same time."""
    x, sr = sf.read(audio, dtype="float32")
    cuts, total = [0.0], len(x) / sr
    while total - cuts[-1] > PIECE_S:
        cuts.append(quietest(x, sr, cuts[-1] + PIECE_S - 10, cuts[-1] + PIECE_S))
    pieces = [(t0, x[int(t0 * sr) : int(t1 * sr)]) for t0, t1 in pairwise(cuts + [total])]
    model = load(repo)
    texts = [generate(model, piece) for _, piece in pieces]
    del model
    mx.clear_cache()
    aligner = ForcedAligner()
    words = []
    for (t0, piece), text in zip(pieces, texts):
        aligned = aligner.align(piece, text, LANGUAGES[lang])
        words += timed(text, [(w.start_time + t0, w.end_time + t0) for w in aligned])
    return words


def canary(audio, lang):
    return in_pieces(
        "qfuxa/canary-mlx", lambda m, piece: m.generate(piece, language=lang, max_tokens=512).text, audio, lang
    )


def cohere_transcribe(audio, lang):
    return in_pieces(
        "CohereLabs/cohere-transcribe-03-2026", lambda m, piece: m.generate(piece, language=lang).text, audio, lang
    )


WORKERS = {
    "whisper-turbo": lambda audio, lang: whisper("mlx-community/whisper-large-v3-turbo", audio, lang),
    "qwen3-asr-1.7b": qwen3_asr,
    "canary-1b-v2": canary,
    "cohere-transcribe": cohere_transcribe,
    "whisper-turbo-german": lambda audio, lang: whisper("mlx-community/whisper-large-v3-turbo-german-f16", audio, lang),
}

if __name__ == "__main__":
    # MLX keeps freed GPU buffers for reuse without limit, which swaps on a 16 GB Mac.
    mx.set_cache_limit(2**30)
    system, audio, lang, out = sys.argv[1:]
    result = {"laughter": gillick.laughter(audio)} if system == "gillick" else {"words": WORKERS[system](audio, lang)}
    with open(out, "w") as f:
        json.dump(result, f, ensure_ascii=False)
