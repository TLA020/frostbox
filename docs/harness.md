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

`--parallel 1` is set, so one request at a time gets the whole window. A harness that fires several
requests at once will queue them.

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
