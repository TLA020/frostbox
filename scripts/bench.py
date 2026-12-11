#!/usr/bin/env python3
"""Measure decode and prefill throughput against a running llama-server.

Usage:
  python3 bench.py [--url http://127.0.0.1:8080] [--model Dark-Frost-35B] [--api-key K] [--samples 400]

Prints prompt processing and generation speed for a short and a long prompt.
The long prompt is roughly 8K tokens, which is the realistic case for an agent.
"""

import argparse
import json
import os
import urllib.request


def run(url, key, model, prompt, n_predict):
    body = json.dumps(
        {
            "model": model,
            "prompt": prompt,
            "n_predict": n_predict,
            "temperature": 0.0,
            "cache_prompt": False,
        }
    ).encode()
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    request = urllib.request.Request(f"{url}/completion", body, headers)
    with urllib.request.urlopen(request, timeout=1800) as response:
        return json.load(response)["timings"]


def chat(text):
    return f"<|im_start|>user\n{text}<|im_end|>\n<|im_start|>assistant\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", default="http://127.0.0.1:8080")
    parser.add_argument("--model", default="Dark-Frost-35B")
    parser.add_argument("--api-key", default=os.environ.get("API_KEY", ""))
    parser.add_argument("--samples", type=int, default=400)
    args = parser.parse_args()

    short = chat("Write a Python function that merges two sorted linked lists, with tests.")
    records = "\n".join(
        f"Line {i}: sensor {i % 97} recorded {i * 31 % 1000} units at minute {i % 1440}."
        for i in range(400)
    )
    long = chat(f"{records}\n\nSummarise the pattern above in five bullet points.")

    run(args.url, args.api_key, args.model, "Hi", 8)  # warm up and force a load

    for label, prompt, n in (("short", short, args.samples), ("long", long, args.samples)):
        t = run(args.url, args.api_key, args.model, prompt, n)
        draft = ""
        if "draft_n" in t and t["draft_n"]:
            accepted = t.get("draft_n_accepted", 0)
            draft = f" | draft {accepted}/{t['draft_n']}"
        print(
            f"{label:5} prompt {t['prompt_n']:6} tok @ {t['prompt_per_second']:8.1f} t/s"
            f" | gen {t['predicted_n']:4} tok @ {t['predicted_per_second']:6.1f} t/s{draft}",
            flush=True,
        )


if __name__ == "__main__":
    main()
