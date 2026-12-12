# Pointing a harness at this box

This repo knows nothing about what you run against it. If you have an agent framework, a pentest
harness or your own loop, this is the whole contract.

## Endpoint

```
Base URL   http://127.0.0.1:18081/v1      (through 'make ui' or 'make tunnel')
Model id   Dark-Frost-35B
Auth       Authorization: Bearer <API_KEY>
API        OpenAI-compatible: /v1/chat/completions, /v1/models, /v1/completions
```

The server listens on the Pod's `127.0.0.1:8080` and is only reachable through the SSH tunnel.
There is no public address by design; see `docs/runpod.md`.

## Tool calling

The server runs with `--jinja`, which is required. Without it the model emits tool calls as plain
text and every harness silently sees zero tool calls. Tool calls come back in `message.tool_calls`
in the standard OpenAI shape.

Before you run anything long, prove it works:

```bash
export BASE=http://127.0.0.1:18081/v1
export KEY=<your API key>

curl -s "$BASE/chat/completions" \
  -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{
    "model": "Dark-Frost-35B",
    "max_tokens": 300,
    "messages": [{"role": "user", "content": "What is the weather in Utrecht?"}],
    "tools": [{"type": "function", "function": {
      "name": "get_weather",
      "description": "Get the weather for a city",
      "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}
    }}]
  }' | jq '.choices[0].message.tool_calls'
```

You want a `tool_calls` array naming `get_weather`. If it is `null`, stop: the template or the
server flags are wrong and no amount of prompting will fix it.

## Thinking

Thinking is on by default and the reasoning is returned in `message.reasoning_content`, with the
answer in `message.content`.

| Goal | How |
|---|---|
| Control depth | `"reasoning_effort": "low"` or `"xhigh"` on the request |
| Turn thinking off | body: `{"chat_template_kwargs": {"enable_thinking": false}}` |
| Cap the thinking | server-side `--reasoning-budget 2048` |

Do **not** pass `reasoning_effort: "off"` inside `chat_template_kwargs`; this template rejects it as
conflicting with `enable_thinking`. Use `enable_thinking: false` instead.

## Sampling

The model authors recommend:

| Mode | temperature | top_p | top_k |
|---|---:|---:|---:|
| Thinking | 1.0 | 0.95 | 20 |
| Non-thinking | 0.7 | 0.80 | 20 |

The server is already launched with the thinking defaults.

## Context

`CTX=32768` by default, deliberately: at 24 GB that is the configuration the model authors verified.
The model itself supports far more, but every extra token of context costs VRAM and prefill time. If
you genuinely need more, raise `CTX` and expect a slower first token.

**Your client's own limit has to match `CTX`.** A client that thinks the window is 32K will compact
or truncate while the server still has 200K free, and it looks like the model forgetting things.

`--parallel 1` is set, so one request at a time gets the whole window. A harness that fires several
requests at once will queue them.

## opencode

In `~/.config/opencode/opencode.jsonc`, under the top-level **`providers`** key (plural). The older
singular `provider` key is marked deprecated in the config schema and takes a different shape
(`options` instead of `settings`), so a block copied from one into the other is the usual way to end
up with a model that does not appear. The field names are the part that costs time, so they are
spelled out:

```jsonc
"providers": {
  "frostbox": {
    "name": "Frostbox (Dark-Frost-35B)",
    "package": "@opencode/ai/providers/openai-compatible",
    "settings": {
      "baseURL": "http://127.0.0.1:18081/v1",
      "apiKey": "<the contents of state/api_key>"
    },
    "models": {
      "dark-frost-35b": {
        "modelID": "Dark-Frost-35B",
        "name": "Dark-Frost-35B (Runpod)",
        "capabilities": { "tools": true, "input": ["text", "image"], "output": ["text"] },
        "compatibility": {
          "reasoningField": "reasoning_content",
          "maxTokensField": "max_tokens"
        },
        "limit": { "context": 262144, "output": 16384 },
        "body": { "reasoning_effort": "high" },
        "variants": [
          { "id": "xhigh", "body": { "reasoning_effort": "xhigh" } },
          { "id": "off",   "body": { "chat_template_kwargs": { "enable_thinking": false } } }
        ]
      }
    }
  }
}
```

- The credentials live in **`settings`**, as `baseURL` and `apiKey`. `options.apiKey` belongs to the
  deprecated singular `provider` shape, and `providers` rejects unknown fields, so a block that uses
  `options` here is a schema violation: the provider does not load at all. It does not reach
  `llama-server`, so it does not show up as a 401 either.
- `apiKey` is the `llama-server` key in `state/api_key`, written by `make up`. It is not your Runpod
  key. Without a key the request is refused; with the wrong one you get 401.
- `modelID` must be `Dark-Frost-35B`, the `--alias` the server runs with. The key above it
  (`dark-frost-35b`) is only the local name, so the model is `frostbox/dark-frost-35b`.
- `compatibility.reasoningField` must be `reasoning_content`, or the thinking is dropped instead of
  shown.
- `limit.context` must equal the Pod's `CTX`. 262144 here matches `CTX=262144`; leave it at 32768
  for a 24 GB card.
- The `off` variant uses `chat_template_kwargs.enable_thinking: false`. Do not put
  `reasoning_effort: "off"` inside `chat_template_kwargs`: this template rejects it as conflicting
  with `enable_thinking`.

The built-in chat UI at `http://127.0.0.1:18081` asks for an API key before it will talk to the
server, because `serve.sh` starts `llama-server` with `--api-key-file`. Use the value in
`state/api_key`. The OpenAI endpoints need the same value in an `Authorization: Bearer` header.

The provider only works while `make tunnel` is running. Without the tunnel it fails to connect,
which is the intended failure: there is no public endpoint.

**The block costs nothing and is safe to leave in place.** It is a few lines of local configuration
that point at a local port; it holds no Runpod credential and creates no resources. With no Pod
running, a request simply fails to connect. To remove it, delete the `frostbox` entry from
`providers` and reload opencode.

## Timeouts

There is no 100-second limit through the tunnel, but a generation can still be long. Set your
client timeout to several minutes, not 30 seconds. An agent doing 30 tool calls at 40 tok/s is
minutes of wall clock, not seconds.

## What not to do

- Do not expose port 8080 publicly, and do not use the Runpod HTTP proxy. It is unauthenticated and
  truncates at 100 seconds.
- Do not run a harness against the box without first proving a single tool call works.
- Do not assume the refusal numbers in `docs/models.md` mean the model will do anything you ask. It
  is still a model, still wrong sometimes, and its authors call it experimental.
