import json
import sys

import mlx_whisper
from mlx_qwen3_asr import transcribe


def whisper_turbo(audio, lang):
    result = mlx_whisper.transcribe(
        audio,
        path_or_hf_repo="mlx-community/whisper-large-v3-turbo",
        language=lang,
        word_timestamps=True,
        condition_on_previous_text=False,
        hallucination_silence_threshold=2.0,
    )
    return [
        {"text": w["word"].strip(), "start": w["start"], "end": w["end"], "conf": w["probability"]}
        for s in result["segments"]
        for w in s["words"]
    ]


def qwen3_asr(audio, lang):
    result = transcribe(
        audio,
        model="Qwen/Qwen3-ASR-1.7B",
        language={"de": "German", "en": "English"}[lang],
        return_timestamps=True,
    )
    return [{"text": s["text"], "start": s["start"], "end": s["end"], "conf": None} for s in result.segments]


WORKERS = {"whisper-turbo": whisper_turbo, "qwen3-asr-1.7b": qwen3_asr}

if __name__ == "__main__":
    system, audio, lang, out = sys.argv[1:]
    with open(out, "w") as f:
        json.dump({"words": WORKERS[system](audio, lang)}, f, ensure_ascii=False)
