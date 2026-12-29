#!/usr/bin/env python3
"""Call Hermes' inference endpoint (nous) with an image + prompt. Prints response text."""
import base64, json, os, sys, urllib.request

def _env():
    env = {}
    for line in open(os.path.expanduser("~/.hermes/.env")):
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k] = v
    return env

def call(image_path, prompt, model="deepseek-flash", max_tokens=4000, timeout=300, reasoning="none"):
    b = base64.b64encode(open(image_path, "rb").read()).decode()
    body = {
        "model": model,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": prompt},
            {"type": "image_url", "image_url": {"url": "data:image/png;base64," + b}},
        ]}],
        "max_tokens": max_tokens,
        "temperature": 0,
    }
    if reasoning is not None:
        body["reasoning_effort"] = reasoning
    env = _env()
    req = urllib.request.Request(
        env.get("DEEPSEEK_BASE_URL", "https://api.deepseek.com").rstrip("/") + "/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + env["DEEPSEEK_API_KEY"], "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        d = json.load(r)
    return d["choices"][0]["message"]["content"]

if __name__ == "__main__":
    print(call(sys.argv[1], sys.argv[2]))


def call_openai(image_path, prompt, model="gpt-6.1-terra", max_tokens=2000, timeout=300):
    """OpenAI-compatible endpoint with the OPENAI_API_KEY from ~/.hermes/.env."""
    import base64 as _b64
    env = _env()
    b = _b64.b64encode(open(image_path, "rb").read()).decode()
    body = {"model": model, "messages": [{"role": "user", "content": [
        {"type": "text", "text": prompt},
        {"type": "image_url", "image_url": {"url": "data:image/png;base64," + b}},
    ]}], "max_completion_tokens": max_tokens}
    req = urllib.request.Request(
        env.get("OPENAI_BASE_URL", "https://api.openai.com/v1").rstrip("/") + "/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + env["OPENAI_API_KEY"], "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        d = json.load(r)
    return d["choices"][0]["message"]["content"] or ""
