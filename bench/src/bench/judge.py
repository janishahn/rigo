import json
import re
import subprocess
import time
from pathlib import Path

from mlx_lm import generate, load

from bench.run import SWIFT_BIN, build_swift

CASES = Path(__file__).resolve().parents[2] / "judge-cases.json"
MODELS = [
    "mlx-community/Qwen3.5-2B-MLX-4bit",
    "mlx-community/Qwen3.5-4B-MLX-4bit",
    "mlx-community/gemma-4-e2b-it-4bit",
    "mlx-community/gemma-4-e4b-it-4bit",
    "mlx-community/LFM2.5-1.2B-Instruct-4bit",
]


def main():
    spec = json.loads(CASES.read_text())
    for repo in MODELS:
        model, tokenizer = load(repo)
        correct, start = 0, time.perf_counter()
        for c in spec["cases"]:
            options = [f'0: keep "{c["span"]}"'] + [f"{i}: {x}" for i, x in enumerate(c["candidates"], 1)]
            messages = [
                {"role": "system", "content": spec["instructions"] + " Answer with the option number only."},
                {
                    "role": "user",
                    "content": f"Sentence: {c['sentence']}\nSuspect span: {c['span']}\nOptions:\n" + "\n".join(options),
                },
            ]
            prompt = tokenizer.apply_chat_template(
                messages, add_generation_prompt=True, tokenize=False, enable_thinking=False
            )
            reply = generate(model, tokenizer, prompt=prompt, max_tokens=8)
            correct += (m := re.search(r"\d", reply)) is not None and int(m[0]) == c["expected"]
        ms = 1000 * (time.perf_counter() - start) / len(spec["cases"])
        print(f"{repo}: {correct}/{len(spec['cases'])} correct, {ms:.0f} ms/case", flush=True)
    build_swift()
    subprocess.run([SWIFT_BIN, "judge", CASES], check=True)
